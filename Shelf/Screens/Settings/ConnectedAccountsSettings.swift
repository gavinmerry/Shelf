import ShelfCore
import ShelfPlatform
import SwiftUI

/// Settings → Connected accounts (DESIGN.md §3.5, §8).
///
/// **Shelf ships no SoundCloud credentials.** Registering an API application requires a SoundCloud
/// Artist Pro subscription and gives you a client id and secret of your own; this panel is where
/// they go. They are stored in the Keychain beside the tokens, never in the database (§2).
///
/// Shelf has to hold a secret at all because SoundCloud's token exchange requires one even with
/// PKCE — see `SoundCloudAuth`. That is fine for a tool one person runs on their own Mac and would
/// not be if Shelf were distributed.
struct ConnectedAccountsSettings: View {
    let database: ShelfDatabase

    @State private var sharing = SoundCloudUpload.Sharing.private
    @State private var titleTemplate = SoundCloudUpload.Options.defaultTitleTemplate
    @State private var includesFacts = true
    @State private var offersForNewBounces = false
    @State private var warnsOnDuplicate = true
    @State private var clientID = ""
    @State private var clientSecret = ""
    @State private var redirectURI = "shelf://soundcloud-callback"
    @State private var isConnected = false
    @State private var connectedUsername: String?
    @State private var message: String?
    @State private var hasLoaded = false

    private var keychain: SoundCloudKeychain { SoundCloudKeychain() }

    var body: some View {
        Section {
            if isConnected {
                connectedRow
            } else {
                registrationRows
            }
            uploadDefaults
            if let message {
                Text(message)
                    .shelfFont(.small)
                    .foregroundStyle(ShelfColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            ShelfSectionHeader("Connected accounts")
        }
        .task {
            guard !hasLoaded else { return }
            hasLoaded = true
            await load()
        }
    }

    // MARK: - Connecting

    private var connectedRow: some View {
        VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.s) {
            HStack {
                Text(connectedUsername.map { "SoundCloud · \($0)" } ?? "SoundCloud · connected")
                    .shelfFont(.body)
                    .foregroundStyle(ShelfColor.text)
                Spacer(minLength: ShelfMetrics.Spacing.m)
                Button("Disconnect", role: .destructive) { disconnect() }
            }
            Text("Your tokens are in the login Keychain. Disconnecting removes them from this Mac; "
                + "it does not touch anything already uploaded.")
                .shelfFont(.small)
                .foregroundStyle(ShelfColor.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var registrationRows: some View {
        VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.s) {
            Text("Shelf uploads to your own SoundCloud account using an API application you "
                + "register. Registering one needs an Artist Pro subscription.")
                .shelfFont(.small)
                .foregroundStyle(ShelfColor.muted)
                .fixedSize(horizontal: false, vertical: true)

            TextField("Client ID", text: $clientID)
            SecureField("Client secret", text: $clientSecret)
            TextField("Redirect URI", text: $redirectURI)
                .help("Must match the registration exactly, including any trailing slash.")

            HStack {
                Button("Save credentials") { saveClient() }
                    .disabled(clientID.isEmpty || clientSecret.isEmpty || redirectURI.isEmpty)
                Spacer(minLength: ShelfMetrics.Spacing.m)
            }

            SettingsNotYetNote(text:
                "Connecting opens SoundCloud in a browser window. That step is not wired up yet, "
                + "so saving the credentials is as far as this goes today.")
        }
        .textFieldStyle(.roundedBorder)
        .frame(maxWidth: 420, alignment: .leading)
    }

    // MARK: - Upload defaults

    private var uploadDefaults: some View {
        VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.s) {
                Picker("Default privacy", selection: $sharing) {
                ForEach(SoundCloudUpload.Sharing.allCases, id: \.self) { sharing in
                    Text(sharing.displayName).tag(sharing)
                }
            }
            .pickerStyle(.menu)
            .frame(maxWidth: 260, alignment: .leading)
            .help("SoundCloud's own default is public. Shelf always sends this explicitly.")

            TextField("Title template", text: $titleTemplate)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 360, alignment: .leading)
                .help("{project} and {bounce} are filled in.")

            Toggle("Put BPM, key and tags in the description", isOn: $includesFacts)
            Toggle("Offer to upload when a new bounce appears", isOn: $offersForNewBounces)
            Toggle("Warn before uploading a bounce I have already uploaded", isOn: $warnsOnDuplicate)
        }
        .toggleStyle(.checkbox)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: sharing) { _, _ in persist() }
        .onChange(of: titleTemplate) { _, _ in persist() }
        .onChange(of: includesFacts) { _, _ in persist() }
        .onChange(of: offersForNewBounces) { _, _ in persist() }
        .onChange(of: warnsOnDuplicate) { _, _ in persist() }
    }

    // MARK: - Persisting

    private func persist() {
        let database = self.database
        let sharing = self.sharing
        let template = self.titleTemplate
        let facts = self.includesFacts
        let offers = self.offersForNewBounces
        let warns = self.warnsOnDuplicate
        Task {
            let store = database.settings
            try? await store.setValue(sharing.rawValue, for: SoundCloudSettingsKeys.defaultSharing)
            try? await store.setValue(template, for: SoundCloudSettingsKeys.titleTemplate)
            try? await store.setValue(
                facts, for: SoundCloudSettingsKeys.includesTempoKeyAndTagsInDescription)
            try? await store.setValue(
                offers, for: SoundCloudSettingsKeys.offersUploadForNewBounces)
            try? await store.setValue(warns, for: SoundCloudSettingsKeys.warnsOnDuplicateUpload)
        }
    }

    // MARK: - Actions

    private func load() async {
        isConnected = keychain.isConnected()
        if let client = try? keychain.loadClient() {
            clientID = client.id
            clientSecret = client.secret
            redirectURI = client.redirectURI
        }
        let store = database.settings
        sharing = SoundCloudUpload.Sharing(
            rawValue: (try? await store.value(for: SoundCloudSettingsKeys.defaultSharing)) ?? "")
            ?? .private
        titleTemplate = (try? await store.value(for: SoundCloudSettingsKeys.titleTemplate))
            ?? SoundCloudUpload.Options.defaultTitleTemplate
        includesFacts = (try? await store.value(
            for: SoundCloudSettingsKeys.includesTempoKeyAndTagsInDescription)) ?? true
        offersForNewBounces = (try? await store.value(
            for: SoundCloudSettingsKeys.offersUploadForNewBounces)) ?? false
        warnsOnDuplicate = (try? await store.value(
            for: SoundCloudSettingsKeys.warnsOnDuplicateUpload)) ?? true
        connectedUsername = try? await store.value(
            for: SoundCloudSettingsKeys.connectedUsername)
    }

    private func saveClient() {
        do {
            try keychain.saveClient(SoundCloudAuth.Client(
                id: clientID.trimmingCharacters(in: .whitespaces),
                secret: clientSecret,
                redirectURI: redirectURI.trimmingCharacters(in: .whitespaces)))
            message = "Saved to the Keychain."
        } catch {
            message = String(describing: error)
        }
    }

    private func disconnect() {
        do {
            try keychain.disconnect()
            isConnected = false
            connectedUsername = nil
            message = "Disconnected. Nothing already uploaded was touched."
        } catch {
            message = String(describing: error)
        }
    }
}
