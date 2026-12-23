import Foundation
import Testing
@testable import ShelfCore

@Suite("Uploading a bounce")
struct SoundCloudUploadTests {
    private let subject = SoundCloudUpload.Subject(
        projectName: "Night Bus Home",
        bounceName: "mix v3",
        tempo: 140.4,
        key: "A minor",
        tags: ["ukg"],
        durationSeconds: 384,
        sizeBytes: 60_000_000)

    // MARK: - Title

    @Test func theDefaultTemplateIsTheOneTheSpecGives() {
        #expect(SoundCloudUpload.Options.defaultTitleTemplate == "{project} ({bounce})")
        #expect(SoundCloudUpload.title(
            template: SoundCloudUpload.Options.defaultTitleTemplate, subject: subject)
            == "Night Bus Home (mix v3)")
    }

    @Test func aTemplateCanBeAnythingTheUserLikes() {
        #expect(SoundCloudUpload.title(template: "{bounce} — {project}", subject: subject)
            == "mix v3 — Night Bus Home")
        #expect(SoundCloudUpload.title(template: "Just a fixed title", subject: subject)
            == "Just a fixed title")
    }

    /// A typo left visible is fixable; a silently blank title looks like Shelf lost the name.
    @Test func anUnknownPlaceholderIsLeftVisibleRatherThanBlanked() {
        #expect(SoundCloudUpload.title(template: "{albun} ({bounce})", subject: subject)
            == "{albun} (mix v3)")
    }

    @Test func anEmptyTemplateFallsBackToTheBounceName() {
        #expect(SoundCloudUpload.title(template: "   ", subject: subject) == "mix v3")
    }

    // MARK: - Description

    @Test func theDescriptionCarriesTempoKeyAndTags() {
        let text = SoundCloudUpload.description(
            options: SoundCloudUpload.Options(tags: ["garage"]), subject: subject)
        #expect(text.contains("140 BPM"))
        #expect(text.contains("A minor"))
        #expect(text.contains("#garage"))
        #expect(text.contains("#ukg"))
    }

    @Test func theDescriptionIsEmptyWhenTheUserTurnedItOff() {
        let text = SoundCloudUpload.description(
            options: SoundCloudUpload.Options(includesTempoKeyAndTagsInDescription: false),
            subject: subject)
        #expect(text.isEmpty)
    }

    @Test func missingFactsAreLeftOutRatherThanWrittenAsUnknown() {
        let bare = SoundCloudUpload.Subject(projectName: "P", bounceName: "b")
        #expect(SoundCloudUpload.description(options: .init(), subject: bare).isEmpty)
    }

    /// SoundCloud's `tag_list` is space-separated with multi-word tags quoted.
    @Test func theTagListFollowsSoundCloudsFormat() {
        #expect(SoundCloudUpload.tagList(["ukg", "deep house"]) == "ukg \"deep house\"")
        #expect(SoundCloudUpload.tagList(["ukg", "ukg"]) == "ukg")
        #expect(SoundCloudUpload.tagList([]).isEmpty)
    }

    // MARK: - Limits

    @Test func aBounceWithinTheLimitsPasses() throws {
        try SoundCloudUpload.validate(subject)
    }

    @Test func aFileOverFourGigabytesIsRefusedBeforeAnythingIsUploaded() {
        var big = subject
        big.sizeBytes = SoundCloudUpload.maximumBytes + 1
        #expect(throws: SoundCloudUploadError.self) { try SoundCloudUpload.validate(big) }
    }

    @Test func audioOverTwentyFourHoursIsRefused() {
        var long = subject
        long.durationSeconds = SoundCloudUpload.maximumDuration + 1
        #expect(throws: SoundCloudUploadError.self) { try SoundCloudUpload.validate(long) }
    }

    @Test func anEmptyFileIsRefused() {
        var empty = subject
        empty.sizeBytes = 0
        #expect(throws: SoundCloudUploadError.emptyFile) { try SoundCloudUpload.validate(empty) }
    }

    // MARK: - The request

    /// §8: uploads are private unless the user chose otherwise. SoundCloud's own default is
    /// **public**, so leaving the field out would put an unreleased mix on the internet.
    @Test func sharingIsAlwaysSentExplicitlyAndDefaultsToPrivate() throws {
        #expect(SoundCloudUpload.Options().sharing == .private)
        let body = SoundCloudUpload.multipartBody(
            options: SoundCloudUpload.Options(),
            subject: subject,
            fileName: "mix v3.wav",
            boundary: "BOUNDARY")
        let prologue = String(decoding: body.prologue, as: UTF8.self)
        #expect(prologue.contains("name=\"track[sharing]\""))
        #expect(prologue.contains("\r\n\r\nprivate\r\n"))
    }

    @Test func theBodyUsesSoundCloudsFieldNames() {
        let body = SoundCloudUpload.multipartBody(
            options: SoundCloudUpload.Options(),
            subject: subject,
            fileName: "mix v3.wav",
            boundary: "BOUNDARY")
        let prologue = String(decoding: body.prologue, as: UTF8.self)

        #expect(prologue.contains("name=\"track[title]\""))
        #expect(prologue.contains("name=\"track[description]\""))
        #expect(prologue.contains("name=\"track[tag_list]\""))
        #expect(prologue.contains("name=\"track[asset_data]\"; filename=\"mix v3.wav\""))
        #expect(body.contentType == "multipart/form-data; boundary=BOUNDARY")
        #expect(String(decoding: body.epilogue, as: UTF8.self) == "\r\n--BOUNDARY--\r\n")
    }

    /// The audio is never in the body value: a 2 GB bounce must be streamed between the two
    /// halves, not read into memory.
    @Test func theAudioIsNotInTheBodyAndTheLengthStillAccountsForIt() {
        let body = SoundCloudUpload.multipartBody(
            options: .init(), subject: subject, fileName: "a.wav", boundary: "B")
        let total = body.contentLength(audioBytes: 60_000_000)
        #expect(total == Int64(body.prologue.count) + 60_000_000 + Int64(body.epilogue.count))
        #expect(body.prologue.count < 2_000)
    }

    /// A quote in a file name would end the header early and corrupt the request.
    @Test func anAwkwardFileNameCannotBreakTheHeader() {
        let body = SoundCloudUpload.multipartBody(
            options: .init(),
            subject: subject,
            fileName: "he said \"hello\"\nmix.wav",
            boundary: "B")
        let prologue = String(decoding: body.prologue, as: UTF8.self)
        #expect(prologue.contains("filename=\"he said 'hello' mix.wav\""))
    }

    @Test func theRequestIsAuthorisedAndAddressedCorrectly() {
        let body = SoundCloudUpload.multipartBody(
            options: .init(), subject: subject, fileName: "a.wav", boundary: "B")
        let request = SoundCloudUpload.request(
            accessToken: "tok", body: body, audioBytes: 1_000)

        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://api.soundcloud.com/tracks")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "OAuth tok")
        #expect(request.value(forHTTPHeaderField: "Content-Type")
            == "multipart/form-data; boundary=B")
    }

    // MARK: - The track that comes back

    @Test func aTrackDecodesFromSoundCloudsJSON() throws {
        let json = Data("""
            {"id":123456,"permalink_url":"https://soundcloud.com/me/night-bus-home",
             "sharing":"private","secret_token":"s-AbCdEf"}
            """.utf8)
        let track = try JSONDecoder().decode(SoundCloudTrack.self, from: json)

        #expect(track.id == 123_456)
        #expect(track.isPrivate)
        #expect(track.secretLink == "https://soundcloud.com/me/night-bus-home/s-AbCdEf")
    }

    /// DESIGN.md §11's open question. The documentation confirms a secret token exists but does
    /// not say it comes back on the upload response, so the absent case must be handled rather
    /// than assumed away — the caller fetches the track again.
    @Test func aTrackWithNoSecretTokenHasNoSecretLinkRatherThanABrokenOne() throws {
        let json = Data("""
            {"id":1,"permalink_url":"https://soundcloud.com/me/x","sharing":"private"}
            """.utf8)
        let track = try JSONDecoder().decode(SoundCloudTrack.self, from: json)
        #expect(track.secretLink == nil)
    }

    @Test func aTrailingSlashDoesNotDoubleUpInTheSecretLink() {
        let track = SoundCloudTrack(
            id: 1, permalinkURL: "https://soundcloud.com/me/x/", secretToken: "s-tok")
        #expect(track.secretLink == "https://soundcloud.com/me/x/s-tok")
    }
}
