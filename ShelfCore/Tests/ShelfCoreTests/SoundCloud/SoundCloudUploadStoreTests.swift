import Foundation
import GRDB
import Testing
@testable import ShelfCore

@Suite("Remembering what has been uploaded")
struct SoundCloudUploadStoreTests {
    private func makeBounce(
        _ database: ShelfDatabase,
        projectID: Int64,
        path: String,
        hash: String?
    ) async throws -> Int64 {
        try await database.write { db in
            var bounce = BounceRecord(projectID: projectID, path: path, hash: hash)
            try bounce.insert(db)
            return bounce.id ?? 0
        }
    }

    @Test func anUploadIsRecordedAndReadBackByHash() async throws {
        try await withTempDatabase { database in
            try await database.soundCloud.record(
                SoundCloudUploadRecord(
                    bounceHash: "abc",
                    trackID: 123,
                    permalink: "https://soundcloud.com/me/x",
                    secretLink: "https://soundcloud.com/me/x/s-tok",
                    uploadedAt: Date(timeIntervalSince1970: 100)))

            let found = try #require(try await database.soundCloud.upload(bounceHash: "abc"))
            #expect(found.trackID == 123)
            #expect(found.isPrivate)
            #expect(found.shareableLink == "https://soundcloud.com/me/x/s-tok")
        }
    }

    /// §8: "warn before uploading a bounce whose hash is already uploaded."
    @Test func aBounceWithAlreadyUploadedBytesIsRecognised() async throws {
        try await withTempDatabase { database in
            let projectID = try await makeProject(database)
            _ = try await makeBounce(database, projectID: projectID, path: "/p/v1.wav", hash: "abc")
            try await database.soundCloud.record(
                SoundCloudUploadRecord(bounceHash: "abc", trackID: 1))

            let bounce = try #require(try await database.library.bounces(projectID: projectID).first)
            #expect(try await database.soundCloud.existingUpload(forBounce: bounce)?.trackID == 1)
        }
    }

    /// The hash is the identity, not the row: this is exactly why. The same bytes exported again
    /// under a new name are the same audio, and uploading them twice is the thing §8 warns about.
    @Test func theSameBytesUnderANewNameAreStillRecognised() async throws {
        try await withTempDatabase { database in
            let projectID = try await makeProject(database)
            try await database.soundCloud.record(
                SoundCloudUploadRecord(bounceHash: "same-bytes", trackID: 7))
            _ = try await makeBounce(
                database, projectID: projectID, path: "/p/final master.wav", hash: "same-bytes")

            let renamed = try #require(try await database.library.bounces(projectID: projectID).first)
            #expect(try await database.soundCloud.existingUpload(forBounce: renamed)?.trackID == 7)
        }
    }

    @Test func aBounceWithNoHashYetIsSimplyUnknown() async throws {
        try await withTempDatabase { database in
            let projectID = try await makeProject(database)
            _ = try await makeBounce(database, projectID: projectID, path: "/p/new.wav", hash: nil)
            let bounce = try #require(try await database.library.bounces(projectID: projectID).first)
            #expect(try await database.soundCloud.existingUpload(forBounce: bounce) == nil)
        }
    }

    /// The secret link may only be discoverable after a follow-up fetch (DESIGN.md §11), so it
    /// has to be fillable later.
    @Test func aSecretLinkCanBeFilledInAfterTheUpload() async throws {
        try await withTempDatabase { database in
            try await database.soundCloud.record(
                SoundCloudUploadRecord(
                    bounceHash: "abc", trackID: 1, permalink: "https://soundcloud.com/me/x"))
            #expect(try await database.soundCloud.upload(bounceHash: "abc")?.secretLink == nil)

            try await database.soundCloud.setSecretLink(
                "https://soundcloud.com/me/x/s-tok", bounceHash: "abc")

            #expect(try await database.soundCloud.upload(bounceHash: "abc")?.shareableLink
                == "https://soundcloud.com/me/x/s-tok")
        }
    }

    @Test func fillingASecretLinkForSomethingNotUploadedIsAnError() async throws {
        try await withTempDatabase { database in
            await #expect(throws: ShelfStoreError.unknownSoundCloudUpload(bounceHash: "nope")) {
                try await database.soundCloud.setSecretLink("x", bounceHash: "nope")
            }
        }
    }

    /// A public track needs no secret link; the plain permalink is the shareable one.
    @Test func aPublicTrackSharesItsPermalink() async throws {
        try await withTempDatabase { database in
            try await database.soundCloud.record(
                SoundCloudUploadRecord(
                    bounceHash: "pub",
                    trackID: 2,
                    permalink: "https://soundcloud.com/me/public",
                    sharing: SoundCloudUpload.Sharing.public.rawValue))
            let found = try #require(try await database.soundCloud.upload(bounceHash: "pub"))
            #expect(!found.isPrivate)
            #expect(found.shareableLink == "https://soundcloud.com/me/public")
        }
    }

    /// Re-uploading the same bytes replaces the row: the newer track is the one the user wants
    /// the link to.
    @Test func recordingTheSameHashTwiceKeepsOneRow() async throws {
        try await withTempDatabase { database in
            try await database.soundCloud.record(
                SoundCloudUploadRecord(bounceHash: "abc", trackID: 1))
            try await database.soundCloud.record(
                SoundCloudUploadRecord(bounceHash: "abc", trackID: 2))

            #expect(try await database.soundCloud.uploadCount() == 1)
            #expect(try await database.soundCloud.upload(bounceHash: "abc")?.trackID == 2)
        }
    }

    @Test func uploadsAreFoundForAProjectsBounces() async throws {
        try await withTempDatabase { database in
            let projectID = try await makeProject(database)
            let uploaded = try await makeBounce(
                database, projectID: projectID, path: "/p/v1.wav", hash: "abc")
            _ = try await makeBounce(database, projectID: projectID, path: "/p/v2.wav", hash: "def")
            try await database.soundCloud.record(
                SoundCloudUploadRecord(bounceHash: "abc", trackID: 1))

            let byBounce = try await database.soundCloud.uploadsByBounce(projectID: projectID)
            #expect(byBounce.count == 1)
            #expect(byBounce[uploaded]?.trackID == 1)
        }
    }

    @Test func anUploadCanBeForgotten() async throws {
        try await withTempDatabase { database in
            try await database.soundCloud.record(
                SoundCloudUploadRecord(bounceHash: "abc", trackID: 1))
            try await database.soundCloud.forget(bounceHash: "abc")
            #expect(try await database.soundCloud.uploadCount() == 0)
        }
    }
}
