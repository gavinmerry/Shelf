import Foundation
import Observation
import ShelfCore
import SwiftUI

/// Every preference the Settings screen can change, read once from `database.settings` and
/// written straight back on each edit.
///
/// There is no `UserDefaults` shadow copy (DESIGN.md §2): the typed key/value table is the only
/// place a preference lives, so a toggle that flips here survives a relaunch.
@MainActor
@Observable
final class SettingsModel {
    /// Only the preferences the user can actually change today. Anything the app does not act
    /// on yet is rendered disabled in the UI and deliberately has no field here.
    struct Values: Equatable, Sendable {
        var watchFolders = true
        var skipLiveBackupFolders = true
        var includePackLibraries = false
        var outputDeviceUID: String?
        var loudnessReferenceLUFS: Double = -14
    }

    private(set) var values = Values()
    private(set) var isLoaded = false
    private(set) var writeFailure: String?

    /// The stored output device as the player wants it (GitHub #70).
    ///
    /// Here rather than in the Settings screen because the player belongs to the *window*, not to
    /// a screen that only exists while Settings is open — which is how the preference came to be
    /// written and never read.
    var outputSelection: AudioOutputSelection {
        AudioOutputSelection(storedUID: values.outputDeviceUID)
    }

    @ObservationIgnored private var store: SettingsStore?

    func load(from database: ShelfDatabase) async {
        guard !isLoaded else { return }
        let store = database.settings
        self.store = store

        var loaded = Values()
        loaded.watchFolders = await read(store, SettingsKeys.watchLibraryFolders)
        loaded.skipLiveBackupFolders = await read(store, SettingsKeys.skipLiveBackupFolders)
        loaded.includePackLibraries = await read(store, AppSettingsKeys.includePackLibraries)
        loaded.outputDeviceUID = await read(store, SettingsKeys.outputDeviceUID)
        loaded.loudnessReferenceLUFS = await read(store, SettingsKeys.loudnessReferenceLUFS)

        values = loaded
        isLoaded = true
    }

    /// A two-way binding that persists on every change, and optionally runs `onChange`
    /// afterwards for settings that only take effect on the next scan.
    func binding<Value: Codable & Sendable & Equatable>(
        _ keyPath: WritableKeyPath<Values, Value>,
        _ key: SettingsKey<Value>,
        onChange: (() -> Void)? = nil
    ) -> Binding<Value> {
        Binding(
            get: { self.values[keyPath: keyPath] },
            set: { newValue in
                guard self.values[keyPath: keyPath] != newValue else { return }
                self.values[keyPath: keyPath] = newValue
                self.write(newValue, for: key)
                onChange?()
            })
    }

    /// Sets the output device from somewhere that is not a `Binding` — the project page's own
    /// menu (GitHub #9). Writes through the same path as the Settings picker, so the two always
    /// agree and the choice survives a relaunch.
    func setOutputDeviceUID(_ uid: String?) {
        guard values.outputDeviceUID != uid else { return }
        values.outputDeviceUID = uid
        write(uid, for: SettingsKeys.outputDeviceUID)
    }

    func dismissWriteFailure() {
        writeFailure = nil
    }

    private func read<Value>(_ store: SettingsStore, _ key: SettingsKey<Value>) async -> Value {
        (try? await store.value(for: key)) ?? key.defaultValue
    }

    private func write<Value: Codable & Sendable>(_ value: Value, for key: SettingsKey<Value>) {
        guard let store else { return }
        Task { @MainActor in
            do {
                try await store.setValue(value, for: key)
                writeFailure = nil
            } catch {
                writeFailure = "Shelf could not save that setting: \(error.localizedDescription)"
            }
        }
    }
}
