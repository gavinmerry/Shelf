import Foundation

/// The parsed facts about a set that have no column of their own, stored in `set_file.parsed_json`.
///
/// The per-placement clip counts are here because DESIGN.md 4.6's "Session idea · N scenes" rule
/// (scenes exist *and* session clips outnumber arrangement clips) is decided in the UI and cannot
/// be decided from `scene_count` and `arrangement_end_beats` alone.
public struct SetParsedDetails: Codable, Sendable, Equatable {
    public var sessionClipCount: Int
    public var arrangementClipCount: Int
    public var grooveClipCount: Int
    public var audioTrackCount: Int
    public var midiTrackCount: Int
    public var groupTrackCount: Int
    public var returnTrackCount: Int
    public var trackNames: [String]
    /// Unique files, i.e. what the project page counts.
    public var uniqueSampleCount: Int
    /// `SampleRef/FileRef` elements before de-duplication.
    public var sampleRefCount: Int
    public var missingSampleCount: Int
    /// `C Major`, or nil whenever DESIGN.md 4.3 says the key must stay blank.
    public var keyName: String?
    public var arrangementLengthSeconds: Double?

    public init(
        sessionClipCount: Int = 0,
        arrangementClipCount: Int = 0,
        grooveClipCount: Int = 0,
        audioTrackCount: Int = 0,
        midiTrackCount: Int = 0,
        groupTrackCount: Int = 0,
        returnTrackCount: Int = 0,
        trackNames: [String] = [],
        uniqueSampleCount: Int = 0,
        sampleRefCount: Int = 0,
        missingSampleCount: Int = 0,
        keyName: String? = nil,
        arrangementLengthSeconds: Double? = nil
    ) {
        self.sessionClipCount = sessionClipCount
        self.arrangementClipCount = arrangementClipCount
        self.grooveClipCount = grooveClipCount
        self.audioTrackCount = audioTrackCount
        self.midiTrackCount = midiTrackCount
        self.groupTrackCount = groupTrackCount
        self.returnTrackCount = returnTrackCount
        self.trackNames = trackNames
        self.uniqueSampleCount = uniqueSampleCount
        self.sampleRefCount = sampleRefCount
        self.missingSampleCount = missingSampleCount
        self.keyName = keyName
        self.arrangementLengthSeconds = arrangementLengthSeconds
    }

    /// DESIGN.md 4.6: show "Session idea · N scenes" instead of a length.
    public func isSessionIdea(sceneCount: Int?) -> Bool {
        guard let sceneCount, sceneCount > 0 else { return false }
        return sessionClipCount > arrangementClipCount
    }

    public var json: String? {
        let encoder = JSONEncoder()
        // Sorted so an unchanged set re-encodes byte-for-byte identically.
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    public static func decode(_ json: String?) -> SetParsedDetails? {
        guard let json, let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(SetParsedDetails.self, from: data)
    }
}

extension SetFileRecord {
    /// The extras in `parsed_json`, or nil when the set has never been parsed.
    public var parsedDetails: SetParsedDetails? { SetParsedDetails.decode(parsedJSON) }

    /// DESIGN.md 4.6, using whatever this row knows.
    public var isSessionIdea: Bool {
        parsedDetails?.isSessionIdea(sceneCount: sceneCount) ?? false
    }
}
