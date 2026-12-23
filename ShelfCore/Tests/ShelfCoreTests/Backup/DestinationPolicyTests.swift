import Foundation
import Testing
@testable import ShelfCore

/// Pure path arithmetic, so every case here is a string rather than a drive.
@Suite("Where a destination may live")
struct DestinationPolicyTests {
    private let context = DestinationPolicyContext(
        libraryFolderPaths: ["/Users/x/Music/Ableton"],
        projectFolderPaths: ["/Users/x/Work/Night Bus Home"],
        destinationPaths: ["/Volumes/T7/Backups"],
        applicationSupportPath: "/Users/x/Library/Application Support/Shelf")

    @Test func anOrdinaryFolderOnAnotherVolumeIsFine() {
        #expect(DestinationPolicy.rejection(forCandidatePath: "/Volumes/NAS/music", in: context) == nil)
        #expect(DestinationPolicy.isAcceptable("/Users/x/Cloud/Music Archive", in: context))
    }

    @Test func nothingRelativeOrEmptyGetsThrough() {
        for candidate in ["", "Backups", "~/Backups", "./x", "/"] {
            #expect(
                DestinationPolicy.rejection(forCandidatePath: candidate, in: context) == .notAnAbsolutePath,
                "accepted \(candidate)")
        }
    }

    /// Principle 2: Shelf creates `Shelf Backups/` inside a destination. Inside a library folder
    /// that lands in a tree Shelf scans, and the next snapshot would copy the store into itself.
    @Test func aFolderInsideALibraryFolderIsRefused() {
        let rejection = DestinationPolicy.rejection(
            forCandidatePath: "/Users/x/Music/Ableton/Backups", in: context)
        #expect(rejection == .insideLibraryFolder("/Users/x/Music/Ableton"))
        #expect(rejection?.message.contains("/Users/x/Music/Ableton") == true)
    }

    @Test func theLibraryFolderItselfIsRefused() {
        #expect(
            DestinationPolicy.rejection(forCandidatePath: "/Users/x/Music/Ableton", in: context)
                == .insideLibraryFolder("/Users/x/Music/Ableton"))
    }

    @Test func aFolderInsideAKnownProjectIsRefused() {
        #expect(
            DestinationPolicy.rejection(
                forCandidatePath: "/Users/x/Work/Night Bus Home/Samples", in: context)
                == .insideProjectFolder("/Users/x/Work/Night Bus Home"))
    }

    @Test func shelfsOwnDataFolderIsRefused() {
        #expect(
            DestinationPolicy.rejection(
                forCandidatePath: "/Users/x/Library/Application Support/Shelf/staging", in: context)
                == .insideApplicationSupport("/Users/x/Library/Application Support/Shelf"))
    }

    @Test func theSameFolderTwiceIsNamedAsADuplicateRatherThanANesting() {
        #expect(
            DestinationPolicy.rejection(forCandidatePath: "/Volumes/T7/Backups", in: context)
                == .sameAsDestination("/Volumes/T7/Backups"))
        // ...including with a trailing slash, which is the same folder.
        #expect(
            DestinationPolicy.rejection(forCandidatePath: "/Volumes/T7/Backups/", in: context)
                == .sameAsDestination("/Volumes/T7/Backups"))
    }

    @Test func destinationsMayNotNestInEitherDirection() {
        #expect(
            DestinationPolicy.rejection(forCandidatePath: "/Volumes/T7/Backups/more", in: context)
                == .insideDestination("/Volumes/T7/Backups"))
        #expect(
            DestinationPolicy.rejection(forCandidatePath: "/Volumes/T7", in: context)
                == .containsDestination("/Volumes/T7/Backups"))
    }

    /// A folder that merely starts with the same characters is not inside it.
    @Test func aSiblingWithASharedPrefixIsNotInside() {
        #expect(DestinationPolicy.rejection(forCandidatePath: "/Users/x/Music/Ableton2", in: context) == nil)
        #expect(DestinationPolicy.rejection(forCandidatePath: "/Volumes/T7/Backups2", in: context) == nil)
    }

    /// A destination above a library folder is allowed: `Shelf Backups/` lands beside the library
    /// root, not inside it.
    @Test func aFolderContainingALibraryFolderIsAllowed() {
        #expect(DestinationPolicy.rejection(forCandidatePath: "/Users/x/Music", in: context) == nil)
    }

    @Test func theDeepestConflictIsTheOneNamed() {
        let nested = DestinationPolicyContext(
            libraryFolderPaths: ["/Users/x", "/Users/x/Music/Ableton"])
        #expect(
            DestinationPolicy.rejection(forCandidatePath: "/Users/x/Music/Ableton/B", in: nested)
                == .insideLibraryFolder("/Users/x/Music/Ableton"))
    }

    /// Live writes sample names the file system may hand back decomposed; `PathKey` precomposes
    /// both sides before comparing (DESIGN.md §4.8's normalisation problem, same rule here).
    @Test func unicodeNormalisationDoesNotLetAFolderSlipThrough() {
        let decomposed = "/Users/x/Music/Cafe\u{0301}"
        let precomposed = "/Users/x/Music/Caf\u{00E9}"
        let context = DestinationPolicyContext(libraryFolderPaths: [decomposed])
        #expect(
            DestinationPolicy.rejection(forCandidatePath: precomposed + "/Backups", in: context)
                == .insideLibraryFolder(precomposed))
    }

    @Test func anEmptyContextRefusesNothingButBadPaths() {
        let empty = DestinationPolicyContext()
        #expect(DestinationPolicy.rejection(forCandidatePath: "/Volumes/Anything", in: empty) == nil)
        #expect(DestinationPolicy.rejection(forCandidatePath: "nope", in: empty) == .notAnAbsolutePath)
    }

    @Test func everyRejectionExplainsItself() {
        let rejections: [DestinationRejection] = [
            .notAnAbsolutePath,
            .insideLibraryFolder("/a"),
            .insideProjectFolder("/a"),
            .sameAsDestination("/a"),
            .insideDestination("/a"),
            .containsDestination("/a"),
            .insideApplicationSupport("/a"),
        ]
        for rejection in rejections {
            #expect(!rejection.message.isEmpty)
            #expect(!rejection.message.hasSuffix("."))
        }
    }
}
