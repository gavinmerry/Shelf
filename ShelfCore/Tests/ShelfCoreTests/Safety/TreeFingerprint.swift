import Foundation

/// A complete snapshot of a folder tree: every entry's relative path, kind, size, SHA-256 content
/// hash and modification date, dotfiles and dot-folders included.
///
/// This is the instrument behind DESIGN.md principle 1 ("projects are read-only"): take one before
/// the pipeline runs, one after, and `differences(from:)` names anything that moved.
struct TreeFingerprint: Sendable {
    enum Kind: String, Sendable {
        case file
        case directory
        case symlink
    }

    struct Entry: Sendable, Equatable {
        var kind: Kind
        /// `nil` for a directory, whose size on disk says nothing about its contents.
        var size: Int64?
        /// SHA-256 of a file's bytes, or of a symlink's destination path. `nil` for a directory.
        var contentHash: String?
        var modified: Date
    }

    let root: URL
    let entries: [String: Entry]

    var paths: [String] { entries.keys.sorted() }

    static func read(_ root: URL) throws -> TreeFingerprint {
        var entries: [String: Entry] = [:]
        try appendEntries(in: root, prefix: "", to: &entries)
        return TreeFingerprint(root: root, entries: entries)
    }

    private static func appendEntries(
        in directory: URL,
        prefix: String,
        to entries: inout [String: Entry]
    ) throws {
        let fileManager = FileManager()
        // `contentsOfDirectory(atPath:)` rather than an enumerator: it lists hidden entries, and the
        // fixture's `.MAKID/` is exactly the case this test exists to watch.
        for name in try fileManager.contentsOfDirectory(atPath: directory.path).sorted() {
            let url = directory.appendingPathComponent(name)
            let relativePath = prefix.isEmpty ? name : "\(prefix)/\(name)"
            let values = try url.resourceValues(forKeys: [
                .isSymbolicLinkKey,
                .isDirectoryKey,
                .contentModificationDateKey,
            ])
            let modified = values.contentModificationDate ?? .distantPast

            if values.isSymbolicLink == true {
                let destination = try fileManager.destinationOfSymbolicLink(atPath: url.path)
                let bytes = Data(destination.utf8)
                entries[relativePath] = Entry(
                    kind: .symlink,
                    size: Int64(bytes.count),
                    contentHash: TreeHash.sha256Hex(bytes),
                    modified: modified)
            } else if values.isDirectory == true {
                entries[relativePath] = Entry(
                    kind: .directory,
                    size: nil,
                    contentHash: nil,
                    modified: modified)
                try appendEntries(in: url, prefix: relativePath, to: &entries)
            } else {
                let data = try Data(contentsOf: url, options: .mappedIfSafe)
                entries[relativePath] = Entry(
                    kind: .file,
                    size: Int64(data.count),
                    contentHash: TreeHash.sha256Hex(data),
                    modified: modified)
            }
        }
    }

    /// One line per change, each naming the path and what about it moved. Empty means the tree is
    /// byte-for-byte and timestamp-for-timestamp identical.
    func differences(from previous: TreeFingerprint) -> [String] {
        var report: [String] = []

        for path in previous.paths where entries[path] == nil {
            report.append("removed \(previous.entries[path]!.kindAndSize): \(path)")
        }

        for path in paths {
            let after = entries[path]!
            guard let before = previous.entries[path] else {
                report.append("added \(after.kindAndSize): \(path)")
                continue
            }
            guard before.kind == after.kind else {
                report.append("\(path): became a \(after.kind.rawValue), was a \(before.kind.rawValue)")
                continue
            }
            if before.contentHash != after.contentHash || before.size != after.size {
                report.append("""
                    \(path): contents changed \
                    (sha256 \(Entry.shortened(before.contentHash)) → \(Entry.shortened(after.contentHash)), \
                    \(Entry.described(before.size)) → \(Entry.described(after.size)))
                    """)
            }
            if before.modified != after.modified {
                report.append("""
                    \(path): modification date changed \
                    (\(Entry.stamp(before.modified)) → \(Entry.stamp(after.modified)))
                    """)
            }
        }

        return report
    }
}

extension TreeFingerprint.Entry {
    var kindAndSize: String {
        guard let size else { return kind.rawValue }
        return "\(kind.rawValue) of \(size) bytes"
    }

    static func shortened(_ hash: String?) -> String {
        guard let hash else { return "none" }
        return String(hash.prefix(12))
    }

    static func described(_ size: Int64?) -> String {
        guard let size else { return "no size" }
        return "\(size) bytes"
    }

    static func stamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }
}

/// SHA-256 (FIPS 180-4), written out so the portable `ShelfCore` test target keeps importing
/// nothing but Foundation. `TreeFingerprintTests` checks it against the published vectors.
enum TreeHash {
    static func sha256Hex(_ message: Data) -> String {
        var state: [UInt32] = [
            0x6a09_e667, 0xbb67_ae85, 0x3c6e_f372, 0xa54f_f53a,
            0x510e_527f, 0x9b05_688c, 0x1f83_d9ab, 0x5be0_cd19,
        ]
        var schedule = [UInt32](repeating: 0, count: 64)

        // The final partial block plus the padding and the 64-bit length, built on its own so the
        // whole blocks can be read straight out of `message` without copying it.
        var tail = Data(message.suffix(message.count % 64))
        let bitCount = UInt64(message.count) &* 8
        tail.append(0x80)
        while tail.count % 64 != 56 { tail.append(0) }
        for shift in stride(from: 56, through: 0, by: -8) {
            tail.append(UInt8(truncatingIfNeeded: bitCount >> UInt64(shift)))
        }

        let wholeBlockBytes = message.count - (message.count % 64)
        message.withUnsafeBytes { bytes in
            for start in stride(from: 0, to: wholeBlockBytes, by: 64) {
                compress(bytes, start, &state, &schedule)
            }
        }
        tail.withUnsafeBytes { bytes in
            for start in stride(from: 0, to: bytes.count, by: 64) {
                compress(bytes, start, &state, &schedule)
            }
        }

        return state.map { String(format: "%08x", $0) }.joined()
    }

    private static let roundConstants: [UInt32] = [
        0x428a_2f98, 0x7137_4491, 0xb5c0_fbcf, 0xe9b5_dba5, 0x3956_c25b, 0x59f1_11f1, 0x923f_82a4, 0xab1c_5ed5,
        0xd807_aa98, 0x1283_5b01, 0x2431_85be, 0x550c_7dc3, 0x72be_5d74, 0x80de_b1fe, 0x9bdc_06a7, 0xc19b_f174,
        0xe49b_69c1, 0xefbe_4786, 0x0fc1_9dc6, 0x240c_a1cc, 0x2de9_2c6f, 0x4a74_84aa, 0x5cb0_a9dc, 0x76f9_88da,
        0x983e_5152, 0xa831_c66d, 0xb003_27c8, 0xbf59_7fc7, 0xc6e0_0bf3, 0xd5a7_9147, 0x06ca_6351, 0x1429_2967,
        0x27b7_0a85, 0x2e1b_2138, 0x4d2c_6dfc, 0x5338_0d13, 0x650a_7354, 0x766a_0abb, 0x81c2_c92e, 0x9272_2c85,
        0xa2bf_e8a1, 0xa81a_664b, 0xc24b_8b70, 0xc76c_51a3, 0xd192_e819, 0xd699_0624, 0xf40e_3585, 0x106a_a070,
        0x19a4_c116, 0x1e37_6c08, 0x2748_774c, 0x34b0_bcb5, 0x391c_0cb3, 0x4ed8_aa4a, 0x5b9c_ca4f, 0x682e_6ff3,
        0x748f_82ee, 0x78a5_636f, 0x84c8_7814, 0x8cc7_0208, 0x90be_fffa, 0xa450_6ceb, 0xbef9_a3f7, 0xc671_78f2,
    ]

    private static func compress(
        _ bytes: UnsafeRawBufferPointer,
        _ start: Int,
        _ state: inout [UInt32],
        _ schedule: inout [UInt32]
    ) {
        for index in 0..<16 {
            let offset = start + index * 4
            schedule[index] = UInt32(bytes[offset]) << 24
                | UInt32(bytes[offset + 1]) << 16
                | UInt32(bytes[offset + 2]) << 8
                | UInt32(bytes[offset + 3])
        }
        for index in 16..<64 {
            let left = schedule[index - 15]
            let right = schedule[index - 2]
            let s0 = rotateRight(left, 7) ^ rotateRight(left, 18) ^ (left >> 3)
            let s1 = rotateRight(right, 17) ^ rotateRight(right, 19) ^ (right >> 10)
            schedule[index] = schedule[index - 16] &+ s0 &+ schedule[index - 7] &+ s1
        }

        var a = state[0], b = state[1], c = state[2], d = state[3]
        var e = state[4], f = state[5], g = state[6], h = state[7]
        for index in 0..<64 {
            let s1 = rotateRight(e, 6) ^ rotateRight(e, 11) ^ rotateRight(e, 25)
            let choose = (e & f) ^ (~e & g)
            let temp1 = h &+ s1 &+ choose &+ roundConstants[index] &+ schedule[index]
            let s0 = rotateRight(a, 2) ^ rotateRight(a, 13) ^ rotateRight(a, 22)
            let majority = (a & b) ^ (a & c) ^ (b & c)
            let temp2 = s0 &+ majority
            h = g
            g = f
            f = e
            e = d &+ temp1
            d = c
            c = b
            b = a
            a = temp1 &+ temp2
        }
        state[0] &+= a
        state[1] &+= b
        state[2] &+= c
        state[3] &+= d
        state[4] &+= e
        state[5] &+= f
        state[6] &+= g
        state[7] &+= h
    }

    private static func rotateRight(_ value: UInt32, _ amount: UInt32) -> UInt32 {
        (value >> amount) | (value << (32 - amount))
    }
}
