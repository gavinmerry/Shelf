# Working on Shelf

- **Read `DESIGN.md` first.** It is the source of truth for behaviour, and the principles in §1 are hard rules (never write into project folders, never overwrite, warn about missing samples but don't search for them, destinations are plain folders).
- **Look at `design/screens/*.png`** before building a screen. Use `design/source/*.dc.html` for exact colours, spacing and wording. Build native SwiftUI that matches the look and follows macOS conventions; don't port the HTML.
- **Platform:** macOS 14+, Swift + SwiftUI. Put logic in the `ShelfCore` Swift package (no AppKit or SwiftUI imports) and UI in the app target.
- **Build order:** follow the phases in `DESIGN.md` §10. Finish Phase 1 before starting backups or archive.
- **Tests:** `ShelfCore` tests use `fixtures/`. Expected values are in `fixtures/README.md`. Never modify fixture files; copy to a temp folder for anything that writes. Inject the User Library and other roots; don't rely on the absolute `/Users/...` paths inside the sets.
- **`.als` facts:** `docs/als-format-findings.md`. Only `SampleRef/FileRef` counts as a sample. Group set versions by project folder, not by set name.
- **Archive collect rewrites `.als` files:** use a targeted edit of the sample `FileRef` values only and keep every other byte identical. Test thoroughly.
- **Open questions** are listed in `DESIGN.md` §11. Check them (e.g. the SoundCloud secret link, the scale index table) rather than guessing, and update the spec when they're answered.
- **Keep `DESIGN.md` current** when a decision changes.
