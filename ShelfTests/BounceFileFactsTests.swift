import Foundation
import ShelfCore
import Testing
@testable import Shelf

/// The line under the waveform that says what the bounce is as a file (GitHub #9).
///
/// The point of it is telling two bounces apart — the 48k master from the 44.1k rough — so what
/// matters is that a difference in the file shows up as a difference in the line, and that a fact
/// nobody knows yet is left out rather than rendered as a gap or a zero.
@Suite("Bounce file facts")
struct BounceFileFactsTests {
    @Test("Reads as a producer would say it")
    func readsNaturally() {
        let facts = BounceFileFacts(
            fileType: "WAV", sampleRate: 48_000, channelCount: 2, sizeBytes: 42_100_000)

        #expect(facts.summary.contains("WAV"))
        #expect(facts.summary.contains("48 kHz"))
        #expect(facts.summary.contains("Stereo"))
        #expect(facts.summary.contains("MB"))
    }

    /// `48 kHz`, not `48.0 kHz` — a whole number reads like a setting, a decimal like a
    /// measurement. 44.1 keeps its decimal because it has one.
    @Test(
        "Writes the rate the way the rate is written",
        arguments: [
            (44_100.0, "44.1 kHz"),
            (48_000.0, "48 kHz"),
            (88_200.0, "88.2 kHz"),
            (96_000.0, "96 kHz"),
            (192_000.0, "192 kHz"),
        ])
    func formatsSampleRates(hertz: Double, expected: String) {
        #expect(BounceFileFacts.sampleRateText(hertz) == expected)
    }

    @Test(
        "Names the layouts that have names",
        arguments: [(1, "Mono"), (2, "Stereo"), (6, "6 channels")])
    func formatsChannelCounts(count: Int, expected: String) {
        #expect(BounceFileFacts.channelText(count) == expected)
    }

    /// Analysis runs in the background, so the row exists before the rate and channel count do. It
    /// has to show what it has — "WAV · 42.1 MB" — rather than an empty line or "0 kHz".
    @Test("Leaves out what it does not know yet")
    func omitsUnknownFacts() {
        let unanalysed = BounceFileFacts(
            fileType: "AIFF", sampleRate: nil, channelCount: nil, sizeBytes: 1_000_000)

        #expect(unanalysed.summary.hasPrefix("AIFF"))
        #expect(!unanalysed.summary.contains("kHz"))
        #expect(!unanalysed.summary.contains("0"), "A missing rate must not read as zero")
        #expect(unanalysed.summary.contains("MB"))
    }

    /// A bounce moved out of the project folder since it was indexed still has a tab, and the row
    /// under it must not claim the file is zero bytes.
    @Test("Leaves out a size it could not read")
    func omitsAMissingSize() {
        let gone = BounceFileFacts(
            fileType: "WAV", sampleRate: 44_100, channelCount: 2, sizeBytes: nil)

        #expect(gone.summary == "WAV\(ShelfGlyph.separator)44.1 kHz\(ShelfGlyph.separator)Stereo")
    }

    @Test("Shows nothing at all when nothing is known")
    func survivesKnowingNothing() {
        let nothing = BounceFileFacts(
            fileType: "", sampleRate: nil, channelCount: nil, sizeBytes: nil)

        #expect(nothing.summary.isEmpty)
    }

    /// The size is the one fact that is not in the analysis, so it is read from disk — and read
    /// from the file, not guessed from the extension.
    @Test("Reads the size off the file")
    func readsTheSizeFromDisk() throws {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("shelf-facts-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("mix v4.wav", isDirectory: false)
        try Data(repeating: 0, count: 2_048).write(to: url)

        let facts = BounceFileFacts.forFile(at: url, sampleRate: 48_000, channelCount: 2)

        #expect(facts.fileType == "WAV", "Uppercased, which is what a producer calls it")
        #expect(facts.sizeBytes == 2_048)
        #expect(facts.summary.contains("48 kHz"))
    }

    /// And answers for a file that is not there rather than throwing or claiming a size.
    @Test("Survives a bounce that has gone")
    func survivesAMissingFile() {
        let facts = BounceFileFacts.forFile(
            at: URL(fileURLWithPath: "/nowhere/at/all/mix v4.aiff"))

        #expect(facts.fileType == "AIFF")
        #expect(facts.sizeBytes == nil)
        #expect(facts.summary == "AIFF")
    }
}

/// That the output device chosen in Settings actually reaches the player (GitHub #70).
///
/// It did not. `BouncesAudioSettings` wrote `outputDeviceUID` to the settings table and nothing
/// ever read it back, and `SettingsModel` was `@State` inside `SettingsScreen`, so the value did
/// not exist outside that screen to be read. Every existing device test — enumeration, resolution,
/// the unplug fallback — passed throughout, because none of them asked whether a *stored* choice
/// was ever applied.
@MainActor
@Suite("Stored output device")
struct StoredOutputDeviceTests {
    private func makeDatabase() throws -> ShelfDatabase {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("shelf-output-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try ShelfDatabase(fileURL: folder.appendingPathComponent("library.db"))
    }

    /// No stored UID means "same as system", which is also what an unset preference reads as.
    @Test("Nothing stored means the system default")
    func noStoredUIDIsTheSystemDefault() {
        #expect(AudioOutputSelection(storedUID: nil) == .systemDefault)
    }

    @Test("A stored UID becomes that device")
    func storedUIDBecomesADevice() {
        #expect(AudioOutputSelection(storedUID: "ABC123") == .device(uid: "ABC123"))
    }

    /// Round-trips, so a selection written and read back is the same selection. The Settings
    /// picker and the project page's menu both go through this.
    @Test("Round-trips through the stored value", arguments: [nil, "ABC123", "Scarlett-2i2"])
    func roundTrips(uid: String?) {
        #expect(AudioOutputSelection(storedUID: uid).uid == uid)
    }

    /// The load path, which is the one that was broken: a UID in the database has to come back out
    /// of `SettingsModel` as a selection the player can be given.
    @Test("A UID in the database comes back as a selection")
    func loadsTheStoredSelection() async throws {
        let database = try makeDatabase()
        try await database.settings.setValue("Scarlett-2i2", for: SettingsKeys.outputDeviceUID)

        let settings = SettingsModel()
        await settings.load(from: database)

        #expect(settings.values.outputDeviceUID == "Scarlett-2i2")
        #expect(
            settings.outputSelection == .device(uid: "Scarlett-2i2"),
            "This is the value `RootView` hands to the player; nil here is the bug in #70")
    }

    /// And a database with nothing in it hands over the system default rather than nothing at all.
    @Test("An untouched database gives the system default")
    func defaultsWithNothingStored() async throws {
        let settings = SettingsModel()
        await settings.load(from: try makeDatabase())

        #expect(settings.outputSelection == .systemDefault)
    }

    /// Writing from the project page's menu has to go through the store, or that menu and the
    /// Settings picker would show different things and the choice would not survive a relaunch.
    @Test("Setting it from the panel persists and is read back")
    func panelWritesPersist() async throws {
        let database = try makeDatabase()
        let settings = SettingsModel()
        await settings.load(from: database)

        settings.setOutputDeviceUID("Scarlett-2i2")
        #expect(settings.outputSelection == .device(uid: "Scarlett-2i2"))

        // A second model over the same database is the next launch.
        let reloaded = try await Self.reload(database, until: .device(uid: "Scarlett-2i2"))

        #expect(reloaded == .device(uid: "Scarlett-2i2"))
    }

    /// The ordering, asserted so it cannot regress quietly.
    ///
    /// Each write used to be its own unordered `Task`, so two edits to the same key in quick
    /// succession raced and the *older* value could land last — picking a device and then going
    /// back to "Same as system" could persist the device, while the UI went on showing "Same as
    /// system". Only a relaunch revealed it.
    ///
    /// **This test and `clearingPersists` are a pair, and neither is sufficient alone.** The
    /// reordering only happens under contention: run either suite on its own and an unordered
    /// implementation passes, because `Task { @MainActor }` bodies created in order do run in
    /// order when nothing else wants the actor. Measured against the unordered write with the full
    /// 175-test suite, this one caught it in three runs of four and `clearingPersists` in two, and
    /// between them every run was caught; with the ordering in place both passed every time.
    ///
    /// So: twenty-four alternating writes rather than two because more writes means more chances
    /// to be overtaken, not because it makes the test deterministic. It is not. What makes it a
    /// usable guard is that the suite always runs as a suite — and that it has no false failures
    /// in the other direction, which is the half that matters for a red build.
    @Test("Rapid edits to one preference land in order")
    func rapidEditsLandInOrder() async throws {
        let database = try makeDatabase()
        let settings = SettingsModel()
        await settings.load(from: database)

        for index in 0..<24 {
            settings.setOutputDeviceUID(index.isMultiple(of: 2) ? "device-\(index)" : nil)
        }
        await settings.drainPendingWrites()

        let reloaded = SettingsModel()
        await reloaded.load(from: database)
        #expect(
            reloaded.values.outputDeviceUID == nil,
            "The last edit set it to nil, so nil is what the next launch must read")
        #expect(settings.values.outputDeviceUID == nil, "And what this session shows, too")
    }

    /// Clearing it goes back to the system default, both in force and on disk.
    @Test("Clearing it goes back to the system default")
    func clearingPersists() async throws {
        let database = try makeDatabase()
        let settings = SettingsModel()
        await settings.load(from: database)
        settings.setOutputDeviceUID("Scarlett-2i2")

        settings.setOutputDeviceUID(nil)

        let reloaded = try await Self.reload(database, until: .systemDefault)

        #expect(reloaded == .systemDefault)
    }

    /// Reads the preference back the way the next launch would, polling until the write has landed.
    ///
    /// `SettingsModel.write` dispatches a detached task, so the value is not on disk when
    /// `setOutputDeviceUID` returns. A fixed sleep was the obvious thing and was wrong: 300ms
    /// passed on a quiet machine and failed under a parallel test run — which is precisely the
    /// shape of flake #72 is about, so it would have been poor form to ship one here.
    ///
    /// Polls for the expected value rather than for "any change", and returns whatever it last saw
    /// when the deadline passes, so a wrong value fails the caller's assertion with the real
    /// answer rather than timing out with none.
    private static func reload(
        _ database: ShelfDatabase,
        until expected: AudioOutputSelection,
        timeout: TimeInterval = 10
    ) async throws -> AudioOutputSelection {
        let deadline = Date().addingTimeInterval(timeout)
        var last = AudioOutputSelection.systemDefault
        repeat {
            let model = SettingsModel()
            await model.load(from: database)
            last = model.outputSelection
            if last == expected { return last }
            try await Task.sleep(for: .milliseconds(50))
        } while Date() < deadline
        return last
    }

    /// The player accepts what it is given. Cheap to assert and it is the far end of the chain:
    /// everything above is pointless if this does not stick.
    @Test("The player takes the selection it is handed")
    func thePlayerTakesIt() {
        let player = BouncePlayer()
        #expect(player.outputSelection == .systemDefault)

        player.outputSelection = AudioOutputSelection(storedUID: "Scarlett-2i2")

        #expect(player.outputSelection == .device(uid: "Scarlett-2i2"))
    }
}
