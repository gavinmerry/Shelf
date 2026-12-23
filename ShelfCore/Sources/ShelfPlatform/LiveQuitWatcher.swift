import Foundation
import ShelfCore

/// One application quitting, reduced to what the backup trigger needs.
public struct LiveQuit: Sendable, Equatable {
    /// The bundle id the notification carried, as it was written.
    public let bundleIdentifier: String
    /// Which copy of Live it was, when the notification said. Carried only for the log and for the
    /// "several Live versions installed" case below — nothing branches on it.
    public let applicationPath: String?
    public let at: Date

    public init(bundleIdentifier: String, applicationPath: String?, at: Date) {
        self.bundleIdentifier = bundleIdentifier
        self.applicationPath = applicationPath
        self.at = at
    }
}

/// Notices Ableton Live quitting, which is the first of DESIGN.md §5's three backup triggers.
///
/// Shelf runs in the menu bar with no window precisely so this keeps working after the user closes
/// it (DESIGN.md §2; `ShelfAppDelegate.applicationShouldTerminateAfterLastWindowClosed` returns
/// false and `ShelfMenuBarContent` is what proves Shelf is still there).
///
/// **It hands over and does nothing else.** A quit yields a `LiveQuit` and the run is somebody
/// else's job: `BackupSchedule.quitDecision` says whether to start one, and §5's "wait until its
/// writes settle" is already `FileSettlePolicy`, which `SnapshotEngine` runs over every set before
/// it reads a byte. Waiting here as well would be a second, untested copy of that rule.
///
/// **The notification source is injected, and there is no default.** The posting centre is
/// `NSWorkspace.shared.notificationCenter`, which is *not* `NotificationCenter.default` — but
/// `NSWorkspace` is AppKit, and this target may not import AppKit (DESIGN.md §2). Both facts point
/// the same way: the app passes the centre in, in one line,
///
/// ```swift
/// LiveQuitWatcher(center: NSWorkspace.shared.notificationCenter, bundleIdentifiers: ids)
/// ```
///
/// and a test posts to a `NotificationCenter()` of its own, with no Ableton Live installed.
///
/// Everything else about the notification is a value, verified by observing a real termination on
/// this Mac (macOS 27, December 2026): the name is `NSWorkspaceDidTerminateApplicationNotification`
/// and the `userInfo` carries `NSApplicationBundleIdentifier` and `NSApplicationPath` as plain
/// `String`s, alongside the `NSRunningApplication` under `NSWorkspaceApplicationKey`. **The string
/// keys are what this reads**, so no AppKit type is ever cast or touched.
public final class LiveQuitWatcher: Sendable {
    // MARK: - The notification, as values

    public static let terminationNotificationName = Notification.Name(
        "NSWorkspaceDidTerminateApplicationNotification")
    public static let bundleIdentifierUserInfoKey = "NSApplicationBundleIdentifier"
    public static let applicationPathUserInfoKey = "NSApplicationPath"

    /// Live 12.4.17's bundle id, read from `/Applications/Ableton Live 12 Suite.app` on this Mac.
    ///
    /// It carries no version: Suite, Standard and Intro all ship the same id, and so (as far as is
    /// known) do Live 10 and 11 — unverified, like the rest of DESIGN.md §11's older-versions
    /// question. That is why `bundleIdentifiers(forApplicationAt:)` below falls back to it rather
    /// than refusing to watch, and why **which** Live quit is not something this can report.
    public static let abletonLiveBundleIdentifier = "com.ableton.live"

    // MARK: - State

    /// Quits of the watched apps. Safe to start iterating before `start()`.
    public let quits: AsyncStream<LiveQuit>

    /// Lower-cased, and compared lower-cased: bundle ids are case-insensitive, and a user who
    /// renamed nothing should not be caught out by a vendor capitalising differently in one release.
    public let bundleIdentifiers: Set<String>

    private let center: NotificationCenter
    private let notificationName: Notification.Name
    private let now: @Sendable () -> Date
    private let state: LiveQuitWatcherState

    /// - Parameters:
    ///   - center: `NSWorkspace.shared.notificationCenter` in the app. See the note above.
    ///   - bundleIdentifiers: which apps count. Usually one id from
    ///     `bundleIdentifiers(forApplicationAt:)`.
    ///   - now: injected so a test does not have to accept whatever the clock says.
    public init(
        center: NotificationCenter,
        bundleIdentifiers: Set<String> = [LiveQuitWatcher.abletonLiveBundleIdentifier],
        notificationName: Notification.Name = LiveQuitWatcher.terminationNotificationName,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.center = center
        self.notificationName = notificationName
        self.bundleIdentifiers = Set(bundleIdentifiers.map { $0.lowercased() })
        self.now = now

        var escapedContinuation: AsyncStream<LiveQuit>.Continuation!
        quits = AsyncStream(bufferingPolicy: .unbounded) { escapedContinuation = $0 }
        state = LiveQuitWatcherState(continuation: escapedContinuation)
    }

    deinit {
        state.removeObserver(from: center)
        state.finish()
    }

    /// Starts observing. Calling it twice is a no-op rather than an error: the menu bar and the
    /// Settings screen can both switch the rule on, and double-observing would back up twice.
    public func start() {
        state.addObserver(to: center, name: notificationName) { [bundleIdentifiers, now] userInfo in
            Self.liveQuit(from: userInfo, matching: bundleIdentifiers, at: now())
        }
    }

    /// Stops observing. `start()` may be called again afterwards — the user turning the rule off
    /// and on in Settings is exactly that.
    public func stop() {
        state.removeObserver(from: center)
    }

    /// Stops observing and closes `quits`, so a consumer's `for await` loop ends. Terminal.
    public func finish() {
        state.removeObserver(from: center)
        state.finish()
    }

    public var isWatching: Bool { state.isObserving }

    // MARK: - Reading the notification

    /// The pure half: a `userInfo` dictionary in, a quit worth acting on out.
    ///
    /// `nil` for every other app's termination, and for a notification carrying no bundle id at all
    /// — which is why the id is read rather than the process dying being taken at face value.
    public static func liveQuit(
        from userInfo: [AnyHashable: Any]?,
        matching bundleIdentifiers: Set<String>,
        at date: Date
    ) -> LiveQuit? {
        guard let userInfo,
              let bundleIdentifier = userInfo[bundleIdentifierUserInfoKey] as? String,
              bundleIdentifiers.contains(bundleIdentifier.lowercased())
        else { return nil }
        return LiveQuit(
            bundleIdentifier: bundleIdentifier,
            applicationPath: userInfo[applicationPathUserInfoKey] as? String,
            at: date)
    }

    // MARK: - Which app is Live

    /// The ids to watch, given Settings' chosen Live application
    /// (`SettingsKeys.liveApplicationPath`, DESIGN.md §3.5).
    ///
    /// The chosen app's own `CFBundleIdentifier` wins, so a Live this code has never heard of still
    /// triggers a backup as soon as the user points Shelf at it. Anything else — no path set, a path
    /// that no longer exists, a bundle with no readable `Info.plist` — falls back to
    /// `abletonLiveBundleIdentifier`, because a watcher that gives up watches nothing and the user
    /// would only find out by losing a backup.
    ///
    /// **With several Live versions installed this cannot tell them apart**, and does not try: they
    /// share one bundle id, so Live 11 quitting looks exactly like Live 12 quitting. That is the
    /// right answer anyway — the trigger is "a Live quit", the projects to back up come from
    /// `BackupSchedule`, and §4.2 reads the version that saved a set from the set itself. The chosen
    /// path narrows *which app Shelf opens* (§3.5), not which quit counts.
    public static func bundleIdentifiers(forApplicationAt path: String?) -> Set<String> {
        guard let path, !path.isEmpty else { return [abletonLiveBundleIdentifier] }
        // Reuses the plugin scan's reader: it reads `Contents/Info.plist` of any bundle and answers
        // nil rather than throwing for a missing or malformed one, which is this fallback exactly.
        let info = PluginBundleInfoReader.read(
            bundleAt: URL(fileURLWithPath: path, isDirectory: true))
        guard let identifier = info?.bundleIdentifier, !identifier.isEmpty else {
            return [abletonLiveBundleIdentifier]
        }
        return [identifier]
    }
}

// MARK: - Mutable state

/// Holds the observer token, which is not `Sendable`. Guarded by a lock, like `FolderWatcherState`,
/// so `start()` and `stop()` can be called from anywhere.
private final class LiveQuitWatcherState: @unchecked Sendable {
    private let lock = NSLock()
    private let continuation: AsyncStream<LiveQuit>.Continuation
    private var observer: (any NSObjectProtocol)?
    private var finished = false

    init(continuation: AsyncStream<LiveQuit>.Continuation) {
        self.continuation = continuation
    }

    var isObserving: Bool {
        lock.lock()
        defer { lock.unlock() }
        return observer != nil
    }

    /// `transform` turns one notification's `userInfo` into an event, or into nothing.
    func addObserver(
        to center: NotificationCenter,
        name: Notification.Name,
        transform: @escaping @Sendable ([AnyHashable: Any]?) -> LiveQuit?
    ) {
        lock.lock()
        let alreadyObserving = observer != nil || finished
        lock.unlock()
        guard !alreadyObserving else { return }

        // `queue: nil` delivers on the thread that posted, which for the workspace centre is the
        // main thread. Nothing is done there but a yield into an unbounded stream, so the quit is
        // handed to whichever task is iterating and the notification returns at once.
        let token = center.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
            guard let self, let quit = transform(note.userInfo) else { return }
            self.yield(quit)
        }

        lock.lock()
        // A second `start()` racing the first: keep one, remove the other rather than leaking it.
        let duplicate = observer != nil || finished
        if !duplicate { observer = token }
        lock.unlock()
        if duplicate { center.removeObserver(token) }
    }

    func removeObserver(from center: NotificationCenter) {
        lock.lock()
        let token = observer
        observer = nil
        lock.unlock()
        if let token { center.removeObserver(token) }
    }

    func finish() {
        lock.lock()
        let alreadyFinished = finished
        finished = true
        lock.unlock()
        guard !alreadyFinished else { return }
        continuation.finish()
    }

    private func yield(_ quit: LiveQuit) {
        lock.lock()
        let isFinished = finished
        lock.unlock()
        guard !isFinished else { return }
        continuation.yield(quit)
    }
}
