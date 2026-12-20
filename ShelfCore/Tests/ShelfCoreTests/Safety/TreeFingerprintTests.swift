import Foundation
import Testing

/// The read-only invariant is only worth as much as the instrument that measures it, so the
/// fingerprint is checked against the published SHA-256 vectors and against each way a tree can
/// change.
@Suite("Tree fingerprint")
struct TreeFingerprintTests {

    // MARK: - The hash

    @Test("SHA-256 matches the published vectors")
    func sha256MatchesTheKnownAnswers() {
        #expect(TreeHash.sha256Hex(Data())
            == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(TreeHash.sha256Hex(Data("abc".utf8))
            == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        // 56 bytes: the length no longer fits beside the padding, so this one needs a second block.
        #expect(TreeHash.sha256Hex(Data("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8))
            == "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
        // Exactly one block, so the padding block carries nothing but the length.
        #expect(TreeHash.sha256Hex(Data(String(repeating: "a", count: 64).utf8))
            == "ffe054fe7ae0cb6dc65c3af9b61d5209f439851db43d0ba5997337df154668eb")
        #expect(TreeHash.sha256Hex(Data(String(repeating: "a", count: 1_000_000).utf8))
            == "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
    }

    @Test("One flipped byte changes the hash")
    func oneFlippedByteChangesTheHash() {
        let original = Data(repeating: 0x41, count: 200)
        var flipped = original
        flipped[137] = 0x42
        #expect(TreeHash.sha256Hex(original) != TreeHash.sha256Hex(flipped))
    }

    // MARK: - What the walk covers

    @Test("Dotfiles, dot-folders and empty files are all fingerprinted")
    func coversHiddenEntriesAndEmptyFiles() throws {
        try withLibraryTemporaryFolder { folder in
            try folder.makeFile(".MAKID/project-data.json", contents: "{}")
            try folder.makeFile("Icon", contents: "")
            try folder.makeDirectory("Samples/Processed")

            let fingerprint = try TreeFingerprint.read(folder.url)

            #expect(fingerprint.entries[".MAKID"]?.kind == .directory)
            #expect(fingerprint.entries[".MAKID/project-data.json"]?.size == 2)
            #expect(fingerprint.entries["Icon"]?.size == 0)
            #expect(fingerprint.entries["Icon"]?.contentHash
                == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
            #expect(fingerprint.entries["Samples/Processed"]?.kind == .directory)
            #expect(fingerprint.paths == [
                ".MAKID", ".MAKID/project-data.json", "Icon", "Samples", "Samples/Processed",
            ])
        }
    }

    // MARK: - What it notices

    @Test("A new file is reported by path")
    func noticesAnAddedFile() throws {
        try withLibraryTemporaryFolder { folder in
            try folder.makeFile("Set.als", contents: "set")
            let before = try TreeFingerprint.read(folder.url)

            try folder.makeFile(".MAKID/project-data.json", contents: "{\"id\":1}")
            let differences = try TreeFingerprint.read(folder.url).differences(from: before)

            #expect(differences.contains("added file of 8 bytes: .MAKID/project-data.json"))
            #expect(differences.contains("added directory: .MAKID"))
        }
    }

    @Test("A rewritten file is caught even when its size and modification date are unchanged")
    func noticesContentChangedBehindAnUnchangedStamp() throws {
        try withLibraryTemporaryFolder { folder in
            let stamp = Date(timeIntervalSince1970: 1_700_000_000)
            let file = try folder.makeFile("Samples/loop.wav", contents: "aaaa", modified: stamp)
            let before = try TreeFingerprint.read(folder.url)

            try Data("bbbb".utf8).write(to: file)
            try FileManager().setAttributes([.modificationDate: stamp], ofItemAtPath: file.path)

            let differences = try TreeFingerprint.read(folder.url).differences(from: before)
            #expect(differences.count == 1)
            let line = try #require(differences.first)
            #expect(line.hasPrefix("Samples/loop.wav: contents changed (sha256 "))
            #expect(line.contains("4 bytes → 4 bytes"))
        }
    }

    @Test("A touched file is caught even when its contents are unchanged")
    func noticesATouchedFile() throws {
        try withLibraryTemporaryFolder { folder in
            let file = try folder.makeFile(
                "Set.als",
                contents: "set",
                modified: Date(timeIntervalSince1970: 1_700_000_000))
            let before = try TreeFingerprint.read(folder.url)

            try FileManager().setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: 1_700_000_060)],
                ofItemAtPath: file.path)

            let differences = try TreeFingerprint.read(folder.url).differences(from: before)
            #expect(differences.count == 1)
            #expect(differences.first?.hasPrefix("Set.als: modification date changed (") == true)
        }
    }

    @Test("A deleted file is reported by path")
    func noticesARemovedFile() throws {
        try withLibraryTemporaryFolder { folder in
            let file = try folder.makeFile("Samples/loop.wav", contents: "aaaa")
            try folder.makeFile("Set.als", contents: "set")
            let before = try TreeFingerprint.read(folder.url)

            try FileManager().removeItem(at: file)
            let differences = try TreeFingerprint.read(folder.url).differences(from: before)

            #expect(differences.contains("removed file of 4 bytes: Samples/loop.wav"))
        }
    }

    @Test("An unchanged tree reports no differences")
    func anUnchangedTreeIsQuiet() throws {
        try withLibraryTemporaryFolder { folder in
            try folder.makeFile("Set.als", contents: "set")
            try folder.makeFile("Samples/Processed/Crop/loop.wav", contents: "aaaa")
            try folder.makeFile(".MAKID/project-data.json", contents: "{}")

            let before = try TreeFingerprint.read(folder.url)
            let after = try TreeFingerprint.read(folder.url)
            #expect(after.differences(from: before).isEmpty)
        }
    }
}
