/// The app's display name. DESIGN.md keeps this in one place so renaming is a find-and-replace.
public enum AppInfo {
    public static let name = "Shelf"

    /// The Application Support folder name. Deliberately NOT `name`: the display name may change
    /// (DESIGN.md says the working name might), and moving this folder would orphan the notes,
    /// tags, ratings and to-dos that exist nowhere else and cannot be rebuilt by rescanning.
    public static let storageDirectoryName = "Shelf"
}
