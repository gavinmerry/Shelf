import Foundation
import ShelfCore
import ShelfPlatform

/// Settings the app owns rather than ShelfCore: UI state and watcher bookkeeping, kept in the
/// same table so there is exactly one place preferences live (DESIGN.md §2, no `UserDefaults`
/// shadow copy of the database).
enum AppSettingsKeys {
    /// Lets a relaunch replay the changes made while Shelf was not running instead of
    /// forcing a cold scan of 593 sets.
    static let watcherResumeToken = SettingsKey<FolderWatchResumeToken?>(
        "watcher.resume_token", default: nil)

    static let lastScanFinishedAt = SettingsKey<Double?>("library.last_scan_finished_at", default: nil)

    /// DESIGN.md §4.1: pack libraries are skipped, with a toggle to include them.
    static let includePackLibraries = SettingsKey("library.include_pack_libraries", default: false)
}
