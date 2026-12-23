import Foundation

/// Settings → Connected accounts (DESIGN.md §3.5).
///
/// Nothing secret is here: the client secret and the tokens live in the Keychain
/// (`SoundCloudKeychain`), per DESIGN.md §2. These are preferences, and losing them would be an
/// annoyance rather than a security problem.
public enum SoundCloudSettingsKeys {
    /// §3.5 and §8: uploads are private unless the user says otherwise.
    public static let defaultSharing = SettingsKey(
        "soundcloud.default_sharing",
        default: SoundCloudUpload.Sharing.private.rawValue)

    public static let titleTemplate = SettingsKey(
        "soundcloud.title_template",
        default: SoundCloudUpload.Options.defaultTitleTemplate)

    public static let includesTempoKeyAndTagsInDescription = SettingsKey(
        "soundcloud.description_includes_facts",
        default: true)

    /// §3.5: "offer to upload when a new bounce appears". Off by default — Shelf noticing a new
    /// file is not consent to put it on the internet.
    public static let offersUploadForNewBounces = SettingsKey(
        "soundcloud.offer_for_new_bounces",
        default: false)

    /// §8: "warn before uploading a bounce whose hash is already uploaded".
    public static let warnsOnDuplicateUpload = SettingsKey(
        "soundcloud.warn_on_duplicate",
        default: true)

    /// Shown in Settings so the user can see which account is connected without opening a browser.
    /// Not a credential.
    public static let connectedUsername = SettingsKey<String?>(
        "soundcloud.connected_username",
        default: nil)
}

extension SettingsStore {
    /// The options an upload runs with, assembled from settings.
    public func soundCloudOptions(tags: [String] = []) async throws -> SoundCloudUpload.Options {
        let sharing = SoundCloudUpload.Sharing(
            rawValue: try await value(for: SoundCloudSettingsKeys.defaultSharing)) ?? .private
        return SoundCloudUpload.Options(
            sharing: sharing,
            titleTemplate: try await value(for: SoundCloudSettingsKeys.titleTemplate),
            includesTempoKeyAndTagsInDescription: try await value(
                for: SoundCloudSettingsKeys.includesTempoKeyAndTagsInDescription),
            tags: tags)
    }
}
