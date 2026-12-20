import Darwin
import Foundation

public enum CanonicalPath {
    /// Fully resolves `url`, the way FSEvents reports paths (`/private/tmp`, not `/tmp`).
    ///
    /// `URL.resolvingSymlinksInPath()` cannot be used for this: it resolves the symlink
    /// and then strips the leading `/private` again, so `/tmp` comes back as `/tmp` and
    /// never matches an event path. `realpath(3)` is the real answer, with
    /// `resolvingSymlinksInPath()` as the fallback for a path that does not exist yet.
    public static func resolve(_ url: URL) -> String {
        resolve(url.standardizedFileURL.path)
            ?? trimTrailingSlash(url.resolvingSymlinksInPath().standardizedFileURL.path)
    }

    public static func resolve(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return trimTrailingSlash(String(cString: resolved))
    }

    private static func trimTrailingSlash(_ path: String) -> String {
        path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }
}
