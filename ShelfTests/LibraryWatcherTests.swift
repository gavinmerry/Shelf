import Testing
@testable import Shelf

@Suite("Mapping FSEvents paths onto projects")
struct LibraryWatcherPathTests {
    /// Sorted longest-first, the way `setProjectFolders` stores them.
    private let folders = [
        "/private/tmp/lib/Night Bus Home/Templates/Drums Project",
        "/private/tmp/lib/Night Bus Home",
        "/private/tmp/lib/Glasshouse",
    ]

    @Test func matchesTheProjectContainingTheEventPath() {
        #expect(
            LibraryWatcher.projectFolder(
                containing: "/private/tmp/lib/Glasshouse/Glasshouse.als",
                in: folders) == "/private/tmp/lib/Glasshouse")
    }

    @Test func prefersTheDeepestNestedProject() {
        #expect(
            LibraryWatcher.projectFolder(
                containing: "/private/tmp/lib/Night Bus Home/Templates/Drums Project/a.als",
                in: folders) == "/private/tmp/lib/Night Bus Home/Templates/Drums Project")
    }

    @Test func matchesTheProjectFolderItself() {
        #expect(
            LibraryWatcher.projectFolder(containing: "/private/tmp/lib/Glasshouse", in: folders)
                == "/private/tmp/lib/Glasshouse")
    }

    /// A sibling whose name merely starts with a project's name is a different project.
    @Test func doesNotMatchOnACommonNamePrefix() {
        #expect(
            LibraryWatcher.projectFolder(
                containing: "/private/tmp/lib/Glasshouse 2/set.als",
                in: folders) == nil)
    }

    /// Atomic saves emit events for temp paths that are already gone: they must simply miss.
    @Test func unknownPathsMatchNothing() {
        #expect(
            LibraryWatcher.projectFolder(
                containing: "/private/var/folders/zz/T/.als.tmp", in: folders) == nil)
    }
}

@Suite("Scan state")
struct ScanStateTests {
    @Test func reportsProgressWhileParsing() {
        var state = ScanState()
        state.begin()
        #expect(state.isRunning)

        var progress = LibraryIndexProgress()
        progress.phase = .parsing
        progress.setsParsed = 142
        progress.setsTotal = 593
        state.apply(progress)

        #expect(state.statusText == "Reading sets\(ShelfGlyph.ellipsis) 142 of 593")
        #expect(state.isRunning)
    }

    @Test func finishingClearsTheRun() {
        var state = ScanState()
        state.begin()
        state.finish()
        #expect(!state.isRunning)
        #expect(state.failureMessage == nil)
    }

    @Test func aFailureIsKeptAndVisible() {
        var state = ScanState()
        state.begin()
        state.finish(error: "disk went away")
        #expect(!state.isRunning)
        #expect(state.failureMessage == "disk went away")
        #expect(state.statusText == "disk went away")
    }
}

@Suite("Plugin availability")
struct PluginAvailabilityTests {
    @Test func normalisationIgnoresCaseSpacingAndPunctuation() {
        #expect(PluginAvailability.normalise("Pro-Q 3") == PluginAvailability.normalise("ProQ3"))
        #expect(PluginAvailability.normalise("Valhalla VintageVerb")
            == PluginAvailability.normalise("valhalla vintageverb"))
        #expect(PluginAvailability.normalise("Ozone 9") != PluginAvailability.normalise("Ozone 11"))
    }
}
