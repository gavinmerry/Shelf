/// Live 12's scale index table.
///
/// Recovered from the ordered interval table in the Live 12 binary and cross-checked
/// against the degree sets. The LOM docstring in the same binary lists the names in a
/// different order and is wrong at indices 21-23; this order is the authoritative one.
public enum ALSScaleTable {
    public static let scaleNames: [String] = [
        "Major",
        "Minor",
        "Dorian",
        "Mixolydian",
        "Lydian",
        "Phrygian",
        "Locrian",
        "Whole Tone",
        "Half-whole Dim.",
        "Whole-half Dim.",
        "Minor Blues",
        "Minor Pentatonic",
        "Major Pentatonic",
        "Harmonic Minor",
        "Harmonic Major",
        "Dorian #4",
        "Phrygian Dominant",
        "Melodic Minor",
        "Lydian Augmented",
        "Lydian Dominant",
        "Super Locrian",
        "8-Tone Spanish",
        "Bhairav",
        "Hungarian Minor",
        "Hirajoshi",
        "In-Sen",
        "Iwato",
        "Kumoi",
        "Pelog Selisir",
        "Pelog Tembung",
        "Messiaen 3",
        "Messiaen 4",
        "Messiaen 5",
        "Messiaen 6",
        "Messiaen 7",
    ]

    public static let rootNoteNames: [String] = [
        "C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B",
    ]

    /// Nil for an index outside 0-34 (a user-defined scale, for instance): unknown,
    /// so the caller must leave the key blank rather than guess.
    public static func scaleName(_ index: Int) -> String? {
        guard scaleNames.indices.contains(index) else { return nil }
        return scaleNames[index]
    }

    public static func rootNoteName(_ root: Int) -> String? {
        guard rootNoteNames.indices.contains(root) else { return nil }
        return rootNoteNames[root]
    }
}
