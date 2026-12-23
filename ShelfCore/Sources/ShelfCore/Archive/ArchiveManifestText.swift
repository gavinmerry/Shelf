import Foundation

// MARK: - Dates and names

/// `2026-12-23`, for the zip's name and the "Archived" line of `ARCHIVE.txt`.
///
/// Hand-formatted, never by `DateFormatter`, for the reason `RestoreFolderName` records: a
/// formatter follows the Mac's locale, and this string becomes a file name Shelf has to create,
/// match and explain years later. ISO order is chosen over anything prettier because the zips sort
/// chronologically in Finder.
///
/// The `TimeZone` is injected and the calendar is not, again following `RestoreFolderName`: which
/// day an instant near midnight belongs to genuinely varies and the user means their own day, while
/// a non-Gregorian calendar would hand back a year and month this format cannot honestly claim to
/// be an ISO date.
public enum ArchiveDate {
    public static func day(_ date: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        let year = parts.year ?? 1970
        let month = parts.month ?? 1
        let day = parts.day ?? 1
        return "\(pad(year, 4))-\(pad(month, 2))-\(pad(day, 2))"
    }

    private static func pad(_ value: Int, _ width: Int) -> String {
        let digits = String(abs(value))
        return String(repeating: "0", count: max(0, width - digits.count)) + digits
    }
}

/// `<Project> (archived YYYY-MM-DD).zip` (DESIGN.md §6.3).
public enum ArchiveZipName {
    public static let fileExtension = "zip"

    /// The project's name, sanitised the way a restore folder's is, plus the dated suffix.
    ///
    /// The name is reused verbatim as a path component on the destination, so it goes through
    /// `RestoreFolderName.sanitised`: a project called `AC/DC bootleg` would otherwise name a zip
    /// Shelf cannot create, and the failure would surface as "the copy did not land" rather than as
    /// "that name is impossible". The suffix is measured first so the 255-byte component limit is
    /// spent on the project's name and never on the date, which has to stay intact.
    public static func make(projectName: String, archivedOn date: Date, timeZone: TimeZone) -> String {
        let suffix = " (archived \(ArchiveDate.day(date, timeZone: timeZone))).\(fileExtension)"
        let room = RestoreFolderName.maximumNameBytes - suffix.utf8.count
        return RestoreFolderName.sanitised(projectName, toUTF8Bytes: room) + suffix
    }
}

// MARK: - The manifest, as values

/// Everything `ARCHIVE.txt` says, as values (DESIGN.md §6.3).
///
/// A value rather than a writer so the layout can be pinned by a golden-string test with no disk
/// involved: `ARCHIVE.txt` is the one part of an archive a person reads by hand on a Mac that may
/// not have Shelf on it, so its wording is behaviour, not formatting.
public struct ArchiveManifest: Sendable, Equatable {
    /// One third-party plugin the project uses, with whatever is actually known about it.
    ///
    /// `maker` and `version` are optional because §4.7 means it: the `.als` records no version at
    /// all, so a version is only ever the installed match's, and plenty of VST3 bundles carry no
    /// vendor. "Prefer showing nothing to showing something wrong" — here that is the explicit
    /// phrase `version not recorded`, so a reader can tell "Shelf did not know" from "the plugin
    /// has no version".
    public struct Plugin: Sendable, Equatable {
        public var name: String
        public var format: ALSPluginFormat
        public var maker: String?
        public var version: String?

        public init(name: String, format: ALSPluginFormat, maker: String? = nil, version: String? = nil) {
            self.name = name
            self.format = format
            self.maker = maker
            self.version = version
        }
    }

    /// One `.als` inside the zip and the Live it was last saved in (§4.2).
    public struct SetVersion: Sendable, Equatable {
        /// Project-relative, `/`-separated.
        public var path: String
        public var liveVersion: String?

        public init(path: String, liveVersion: String? = nil) {
            self.path = path
            self.liveVersion = liveVersion
        }
    }

    /// One file in the archive and its SHA-256 (§6.3).
    public struct FileDigest: Sendable, Equatable {
        public var path: String
        public var size: Int64
        public var sha256: String

        public init(path: String, size: Int64, sha256: String) {
            self.path = path
            self.size = size
            self.sha256 = sha256
        }
    }

    /// §6.3's size breakdown: "project, library samples, Core Library".
    public struct Sizes: Sendable, Equatable {
        /// Bytes that were already in the project folder.
        public var projectBytes: Int64
        /// Bytes collected from the user's sample library.
        public var librarySampleBytes: Int64
        /// Bytes collected from Live's Core Library and Packs.
        public var coreLibraryBytes: Int64

        public init(projectBytes: Int64 = 0, librarySampleBytes: Int64 = 0, coreLibraryBytes: Int64 = 0) {
            self.projectBytes = projectBytes
            self.librarySampleBytes = librarySampleBytes
            self.coreLibraryBytes = coreLibraryBytes
        }

        public var total: Int64 { projectBytes + librarySampleBytes + coreLibraryBytes }
    }

    public var projectName: String
    public var archivedOn: Date
    public var timeZone: TimeZone
    /// The headline version, for the one line a reader looks at first. `headlineLiveVersion` picks
    /// it; `sets` keeps every set's own version so the spread is never hidden.
    public var liveVersion: String?
    public var sets: [SetVersion]
    public var plugins: [Plugin]
    public var notes: String
    public var tags: [String]
    public var rating: Int?
    public var sizes: Sizes
    /// Every file in the archive except `ARCHIVE.txt` itself, which cannot contain its own hash.
    /// Rendered sorted by path, so two archives of the same project produce comparable text.
    public var files: [FileDigest]

    public init(
        projectName: String,
        archivedOn: Date,
        timeZone: TimeZone,
        liveVersion: String? = nil,
        sets: [SetVersion] = [],
        plugins: [Plugin] = [],
        notes: String = "",
        tags: [String] = [],
        rating: Int? = nil,
        sizes: Sizes = Sizes(),
        files: [FileDigest] = []
    ) {
        self.projectName = projectName
        self.archivedOn = archivedOn
        self.timeZone = timeZone
        self.liveVersion = liveVersion
        self.sets = sets
        self.plugins = plugins
        self.notes = notes
        self.tags = tags
        self.rating = rating
        self.sizes = sizes
        self.files = files
    }

    public var zipName: String {
        ArchiveZipName.make(projectName: projectName, archivedOn: archivedOn, timeZone: timeZone)
    }

    /// **Which Live version goes on the headline when the sets disagree** (the open question in
    /// GitHub #34; the fixture spans 12.4.6 and 12.4.17).
    ///
    /// The current set's, because that is the set the user will open, and every set's version is
    /// listed underneath anyway — so choosing here costs no information. Falling back to the first
    /// set that names a version keeps the line populated for an archive whose current set could not
    /// be parsed, which is better than a blank where a reader expects "will this open in my Live?".
    public static func headlineLiveVersion(sets: [SetVersion], currentSetPath: String?) -> String? {
        if let currentSetPath,
           let current = sets.first(where: { $0.path == currentSetPath })?.liveVersion {
            return current
        }
        return sets.compactMap(\.liveVersion).first
    }
}

// MARK: - The text

/// Renders `ARCHIVE.txt` (DESIGN.md §6.3).
///
/// Pure: values in, one string out, no file system and no `Date()`. The layout is pinned by a
/// golden-string test because this file is the archive's only self-description — the thing somebody
/// reads in five years, on a Mac without Shelf, to find out what the project needed.
///
/// Two deliberate choices in the text itself:
///
/// - **The file list is in `shasum -a 256` format**, hash then two spaces then path, un-indented.
///   Anyone with an extracted copy and no Shelf can check it with `shasum -a 256 -c` after deleting
///   the surrounding lines, which makes principle 4 something the *user* can exercise too.
/// - **Unknowns are spelled out**, not dashed. `version not recorded` says Shelf did not know;
///   a `—` would read as "this plugin has no version", which is a different and false claim (§4.7:
///   prefer showing nothing to showing something wrong).
public enum ArchiveManifestText {
    /// The name §6.3 gives it, inside the project folder at the top of the zip.
    public static let fileName = "ARCHIVE.txt"

    public static let phraseNone = "(none)"
    public static let unknownMaker = "maker not recorded"
    public static let unknownVersion = "version not recorded"
    public static let unknownLiveVersion = "not recorded"
    /// The separator the rest of the app already uses between facts on one line
    /// (`PluginFormatLabel.list`).
    public static let separator = " · "

    public static func render(_ manifest: ArchiveManifest) -> String {
        var lines: [String] = []

        let title = "\(AppInfo.name) archive"
        lines.append(title)
        lines.append(String(repeating: "=", count: title.count))
        lines.append("")

        let labelWidth = 14
        lines.append(field("Project", manifest.projectName, width: labelWidth))
        lines.append(field(
            "Archived",
            ArchiveDate.day(manifest.archivedOn, timeZone: manifest.timeZone),
            width: labelWidth))
        lines.append(field("Zip", manifest.zipName, width: labelWidth))
        lines.append(field(
            "Live version", manifest.liveVersion ?? unknownLiveVersion, width: labelWidth))
        lines.append(field("Rating", rating(manifest.rating), width: labelWidth))
        lines.append(field(
            "Tags",
            manifest.tags.isEmpty ? phraseNone : manifest.tags.joined(separator: ", "),
            width: labelWidth))

        lines.append("")
        lines.append("Notes")
        lines.append(contentsOf: noteLines(manifest.notes))

        lines.append("")
        lines.append("Size")
        let sizes = manifest.sizes
        let sizeWidth = 17
        lines.append(field("Project", describeBytes(sizes.projectBytes), width: sizeWidth, indent: 2))
        lines.append(field(
            "Library samples", describeBytes(sizes.librarySampleBytes), width: sizeWidth, indent: 2))
        lines.append(field(
            "Core Library", describeBytes(sizes.coreLibraryBytes), width: sizeWidth, indent: 2))
        lines.append(field("Total", describeBytes(sizes.total), width: sizeWidth, indent: 2))

        lines.append("")
        lines.append("Sets (\(manifest.sets.count))")
        lines.append(contentsOf: manifest.sets.isEmpty
            ? ["  \(phraseNone)"]
            : manifest.sets.map { "  \($0.path)\(separator)\($0.liveVersion ?? unknownLiveVersion)" })

        lines.append("")
        lines.append("Plugins (\(manifest.plugins.count))")
        lines.append(contentsOf: manifest.plugins.isEmpty
            ? ["  \(phraseNone)"]
            : manifest.plugins.map { "  \(describe($0))" })

        let files = manifest.files.sorted { $0.path < $1.path }
        lines.append("")
        lines.append("Files (\(files.count)), SHA-256, \(describeBytes(byteTotal(of: files)))")
        lines.append("\(fileName) is not listed: it is this file.")
        lines.append(contentsOf: files.map { "\($0.sha256)  \($0.path)" })

        // One trailing newline, so the file ends the way a text file should and appending to it
        // later cannot run two lines together.
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - Pieces

    /// `Pro-Q 3 · VST3 · FabFilter · 3.2.7`.
    public static func describe(_ plugin: ArchiveManifest.Plugin) -> String {
        [
            plugin.name,
            PluginFormatLabel.short(plugin.format),
            plugin.maker.flatMap(nonEmpty) ?? unknownMaker,
            plugin.version.flatMap(nonEmpty) ?? unknownVersion,
        ].joined(separator: separator)
    }

    /// `1.0 kB (1,024 bytes)`, and plain `512 bytes` below a kilobyte.
    ///
    /// Both halves on purpose: the rounded figure is what a person compares against the space on a
    /// drive, and the exact count is what another tool can check. Decimal units (1 kB = 1,000
    /// bytes) because that is what Finder shows, so the numbers agree with the window the user is
    /// looking at. Formatted by hand — `ByteCountFormatter` is locale-dependent and not available
    /// to a portable target.
    public static func describeBytes(_ bytes: Int64) -> String {
        let units: [(suffix: String, scale: Int64)] = [
            ("kB", 1_000),
            ("MB", 1_000_000),
            ("GB", 1_000_000_000),
            ("TB", 1_000_000_000_000),
        ]
        let exact = "\(grouped(bytes)) byte\(bytes == 1 ? "" : "s")"
        guard bytes >= 1_000 else { return exact }

        var chosen = units[0]
        for unit in units where bytes >= unit.scale { chosen = unit }
        // Integer arithmetic throughout: one rounded tenth, no floating point, so the same byte
        // count always renders the same string on every machine.
        let tenths = (bytes * 10 + chosen.scale / 2) / chosen.scale
        return "\(tenths / 10).\(tenths % 10) \(chosen.suffix) (\(exact))"
    }

    /// `1,024`. Hand-grouped, because a locale-aware formatter would write `1.024` in half of
    /// Europe and this number is read as data, not as prose.
    public static func grouped(_ value: Int64) -> String {
        let digits = Array(String(value.magnitude))
        var out = ""
        for (offset, digit) in digits.enumerated() {
            if offset > 0, (digits.count - offset) % 3 == 0 { out.append(",") }
            out.append(digit)
        }
        return (value < 0 ? "-" : "") + out
    }

    private static func rating(_ rating: Int?) -> String {
        guard let rating, (0...5).contains(rating), rating > 0 else { return "not rated" }
        return "\(rating) of 5"
    }

    private static func noteLines(_ notes: String) -> [String] {
        let trimmed = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ["  \(phraseNone)"] }
        // `\r\n` included: notes are free text the user may have pasted from anywhere, and a stray
        // carriage return inside a line would otherwise split the file in a text editor but not here.
        return trimmed
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { "  " + $0.trimmingCharacters(in: CharacterSet(charactersIn: "\r")) }
    }

    private static func byteTotal(of files: [ArchiveManifest.FileDigest]) -> Int64 {
        files.reduce(0) { $0 + $1.size }
    }

    private static func field(_ label: String, _ value: String, width: Int, indent: Int = 0) -> String {
        let padding = max(1, width - label.count)
        return String(repeating: " ", count: indent) + label + String(repeating: " ", count: padding)
            + value
    }

    private static func nonEmpty(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
