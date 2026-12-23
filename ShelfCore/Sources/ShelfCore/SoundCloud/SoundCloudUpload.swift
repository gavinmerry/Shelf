import Foundation

/// Uploading a bounce to SoundCloud (DESIGN.md §8).
///
/// Facts checked against the published API documentation on 2026-12-23:
/// `POST https://api.soundcloud.com/tracks`, multipart with `track[...]` field names, up to 4 GB
/// and 24 hours per upload, and **`track[sharing]` defaults to `public`**. That default is why
/// Shelf always sends `sharing` explicitly: §8 says uploads are private unless the user chose
/// otherwise, and relying on a remote default to stay what it is today would be a poor way to keep
/// an unreleased mix off the internet.
public enum SoundCloudUpload {
    public static let maximumBytes: Int64 = 4 * 1_024 * 1_024 * 1_024
    public static let maximumDuration: TimeInterval = 24 * 60 * 60

    public enum Sharing: String, Codable, Sendable, CaseIterable {
        case `private`
        case `public`

        public var displayName: String {
            switch self {
            case .private: "Private"
            case .public: "Public"
            }
        }
    }

    /// What the user configured in Settings → Connected accounts (DESIGN.md §3.5).
    public struct Options: Sendable, Equatable {
        public var sharing: Sharing
        /// DESIGN.md §3.5's default.
        public var titleTemplate: String
        public var includesTempoKeyAndTagsInDescription: Bool
        public var tags: [String]

        public static let defaultTitleTemplate = "{project} ({bounce})"

        public init(
            sharing: Sharing = .private,
            titleTemplate: String = Options.defaultTitleTemplate,
            includesTempoKeyAndTagsInDescription: Bool = true,
            tags: [String] = []
        ) {
            self.sharing = sharing
            self.titleTemplate = titleTemplate
            self.includesTempoKeyAndTagsInDescription = includesTempoKeyAndTagsInDescription
            self.tags = tags
        }
    }

    /// What is known about the bounce being uploaded.
    public struct Subject: Sendable, Equatable {
        public var projectName: String
        public var bounceName: String
        public var tempo: Double?
        public var key: String?
        public var tags: [String]
        public var durationSeconds: Double?
        public var sizeBytes: Int64?

        public init(
            projectName: String,
            bounceName: String,
            tempo: Double? = nil,
            key: String? = nil,
            tags: [String] = [],
            durationSeconds: Double? = nil,
            sizeBytes: Int64? = nil
        ) {
            self.projectName = projectName
            self.bounceName = bounceName
            self.tempo = tempo
            self.key = key
            self.tags = tags
            self.durationSeconds = durationSeconds
            self.sizeBytes = sizeBytes
        }
    }

    // MARK: - Title and description

    /// Fills `{project}` and `{bounce}` (DESIGN.md §3.5).
    ///
    /// An unknown placeholder is left alone rather than blanked: a user who typed `{albun}` sees
    /// their typo in the title and can fix it, where a silently empty title looks like Shelf lost
    /// the name.
    public static func title(template: String, subject: Subject) -> String {
        let filled = template
            .replacingOccurrences(of: "{project}", with: subject.projectName)
            .replacingOccurrences(of: "{bounce}", with: subject.bounceName)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // A template of only placeholders for empty values would upload an untitled track.
        return filled.isEmpty ? subject.bounceName : filled
    }

    public static func description(options: Options, subject: Subject) -> String {
        guard options.includesTempoKeyAndTagsInDescription else { return "" }
        var parts: [String] = []
        if let tempo = subject.tempo {
            parts.append("\(Int(tempo.rounded())) BPM")
        }
        if let key = subject.key, !key.isEmpty {
            parts.append(key)
        }
        let tags = (options.tags + subject.tags).uniqued()
        if !tags.isEmpty {
            parts.append(tags.map { "#\($0)" }.joined(separator: " "))
        }
        return parts.joined(separator: " · ")
    }

    /// SoundCloud's `tag_list` is space-separated, with multi-word tags in double quotes.
    public static func tagList(_ tags: [String]) -> String {
        tags.uniqued()
            .map { $0.contains(" ") ? "\"\($0)\"" : $0 }
            .joined(separator: " ")
    }

    // MARK: - The request

    public static func validate(_ subject: Subject) throws {
        if let size = subject.sizeBytes, size > maximumBytes {
            throw SoundCloudUploadError.fileTooLarge(bytes: size, limit: maximumBytes)
        }
        if let duration = subject.durationSeconds, duration > maximumDuration {
            throw SoundCloudUploadError.tooLong(seconds: duration, limit: maximumDuration)
        }
        if let size = subject.sizeBytes, size <= 0 {
            throw SoundCloudUploadError.emptyFile
        }
    }

    /// The multipart body, built in memory apart from the audio itself.
    ///
    /// Returns the header fields and the parts around the file, so the caller can stream the audio
    /// between them: a 2 GB bounce must not be read into memory to be uploaded.
    public struct MultipartBody: Sendable, Equatable {
        public var boundary: String
        /// Everything before the audio bytes.
        public var prologue: Data
        /// Everything after them.
        public var epilogue: Data
        public var contentType: String

        /// Total length including `audioBytes`, for `Content-Length`.
        public func contentLength(audioBytes: Int64) -> Int64 {
            Int64(prologue.count) + audioBytes + Int64(epilogue.count)
        }
    }

    public static func multipartBody(
        options: Options,
        subject: Subject,
        fileName: String,
        boundary: String = "shelf-\(UUID().uuidString)"
    ) -> MultipartBody {
        var prologue = Data()
        func field(_ name: String, _ value: String) {
            guard !value.isEmpty else { return }
            prologue.append(Data("--\(boundary)\r\n".utf8))
            prologue.append(Data(
                "Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8))
            prologue.append(Data("\(value)\r\n".utf8))
        }

        field("track[title]", title(template: options.titleTemplate, subject: subject))
        // Always explicit: the remote default is public.
        field("track[sharing]", options.sharing.rawValue)
        field("track[description]", description(options: options, subject: subject))
        field("track[tag_list]", tagList(options.tags + subject.tags))

        let disposition = "Content-Disposition: form-data; name=\"track[asset_data]\"; "
            + "filename=\"\(escapeFileName(fileName))\"\r\n"
        prologue.append(Data("--\(boundary)\r\n".utf8))
        prologue.append(Data(disposition.utf8))
        prologue.append(Data("Content-Type: application/octet-stream\r\n\r\n".utf8))

        let epilogue = Data("\r\n--\(boundary)--\r\n".utf8)
        return MultipartBody(
            boundary: boundary,
            prologue: prologue,
            epilogue: epilogue,
            contentType: "multipart/form-data; boundary=\(boundary)")
    }

    public static func request(accessToken: String, body: MultipartBody, audioBytes: Int64) -> URLRequest {
        var request = URLRequest(url: SoundCloudAuth.apiBaseURL.appendingPathComponent("tracks"))
        request.httpMethod = "POST"
        request.setValue(
            SoundCloudAuth.authorizationHeader(accessToken: accessToken),
            forHTTPHeaderField: "Authorization")
        request.setValue(body.contentType, forHTTPHeaderField: "Content-Type")
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Accept")
        request.setValue(
            String(body.contentLength(audioBytes: audioBytes)),
            forHTTPHeaderField: "Content-Length")
        return request
    }

    /// A quote or newline in a file name would end the header early.
    static func escapeFileName(_ name: String) -> String {
        name
            .replacingOccurrences(of: "\"", with: "'")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
    }
}

/// The track SoundCloud created.
public struct SoundCloudTrack: Codable, Sendable, Equatable {
    public var id: Int64
    public var permalinkURL: String?
    public var sharing: String?
    /// Present for a private track you own. **Not documented as part of the upload response**, so
    /// the caller must be prepared to fetch the track again to find it — see `secretLink`.
    public var secretToken: String?

    public enum CodingKeys: String, CodingKey {
        case id
        case permalinkURL = "permalink_url"
        case sharing
        case secretToken = "secret_token"
    }

    public init(
        id: Int64,
        permalinkURL: String? = nil,
        sharing: String? = nil,
        secretToken: String? = nil
    ) {
        self.id = id
        self.permalinkURL = permalinkURL
        self.sharing = sharing
        self.secretToken = secretToken
    }

    public var isPrivate: Bool { sharing == SoundCloudUpload.Sharing.private.rawValue }

    /// The link that lets somebody without an account hear a private track (DESIGN.md §8's
    /// "Copy secret link").
    ///
    /// DESIGN.md §11 listed how to obtain this as an open question. The documentation confirms a
    /// `secret_token` exists and is the thing that unlocks a private track, but does **not** say
    /// whether it comes back on the upload response — so this returns nil when it is absent and
    /// the caller does a follow-up `GET /tracks/{id}`. Settling which of the two happens needs one
    /// real upload, which is the last thing here that cannot be answered from the documentation.
    ///
    /// The link form is the permalink with the token appended, which is what SoundCloud's own
    /// share sheet produces (`…/track-name/s-XXXXXXXX`).
    public var secretLink: String? {
        guard let permalinkURL, let secretToken, !secretToken.isEmpty else { return nil }
        let base = permalinkURL.hasSuffix("/") ? String(permalinkURL.dropLast()) : permalinkURL
        return "\(base)/\(secretToken)"
    }
}

public enum SoundCloudUploadError: Error, Equatable, Sendable, CustomStringConvertible {
    case fileTooLarge(bytes: Int64, limit: Int64)
    case tooLong(seconds: Double, limit: Double)
    case emptyFile
    case alreadyUploaded(trackID: Int64)
    case rejected(status: Int, message: String?)

    public var description: String {
        switch self {
        case .fileTooLarge(let bytes, let limit):
            "That bounce is \(bytes) bytes. SoundCloud accepts up to \(limit)."
        case .tooLong(let seconds, let limit):
            "That bounce is \(Int(seconds / 60)) minutes. SoundCloud accepts up to "
                + "\(Int(limit / 3_600)) hours."
        case .emptyFile:
            "That bounce has no audio in it."
        case .alreadyUploaded(let trackID):
            "These exact bytes are already on SoundCloud as track \(trackID)."
        case .rejected(let status, let message):
            "SoundCloud refused the upload (\(status)): \(message ?? "no reason given")"
        }
    }
}

extension Array where Element: Hashable {
    /// Order-preserving dedupe: tags read better in the order the user typed them.
    func uniqued() -> [Element] {
        var seen: Set<Element> = []
        return filter { seen.insert($0).inserted }
    }
}
