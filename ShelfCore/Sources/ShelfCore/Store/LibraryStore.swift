import Foundation
import GRDB

/// Everything a scan writes and the library screens read. Scan-derived rows only: user data
/// (status, rating, notes, tags, to-dos) is owned by ``UserDataStore`` and survives every rescan.
public struct LibraryStore: Sendable {
    let database: ShelfDatabase
    var pool: DatabasePool { database.pool }

    public init(database: ShelfDatabase) {
        self.database = database
    }

    // MARK: - Writing a scan

    /// Saves scanned projects, in batches, preserving user data and set ids.
    ///
    /// Each batch is its own transaction so a long scan publishes its results progressively and
    /// readers are never blocked for the whole scan.
    @discardableResult
    public func save(_ projects: [ProjectScanInput], batchSize: Int = 25) async throws -> [Int64] {
        precondition(batchSize > 0)
        var ids: [Int64] = []
        ids.reserveCapacity(projects.count)
        var start = projects.startIndex
        while start < projects.endIndex {
            let end = min(start + batchSize, projects.endIndex)
            let batch = Array(projects[start..<end])
            let batchIDs = try await pool.write { db in
                try Self.save(batch, in: db)
            }
            ids.append(contentsOf: batchIDs)
            start = end
        }
        return ids
    }

    @discardableResult
    public func save(_ project: ProjectScanInput) async throws -> Int64 {
        try await save([project]).first ?? 0
    }

    static func save(_ projects: [ProjectScanInput], in db: Database) throws -> [Int64] {
        let statements = try ScanStatements(db)
        return try projects.map { try save($0, in: db, using: statements) }
    }

    private static func save(
        _ project: ProjectScanInput,
        in db: Database,
        using statements: ScanStatements
    ) throws -> Int64 {
        guard let projectID = try Int64.fetchOne(
            statements.upsertProject,
            arguments: [
                project.folderPath,
                project.displayName,
                ProjectStatus.idea.rawValue,
                project.createdAt,
                project.lastModified,
            ])
        else {
            throw ShelfStoreError.upsertReturnedNoRow(table: "project")
        }

        var setIDsByPath: [String: Int64] = [:]
        for input in project.sets {
            let set = input.setFile
            guard let setID = try Int64.fetchOne(
                statements.upsertSet,
                arguments: [
                    projectID,
                    set.path,
                    set.isBackup,
                    set.size,
                    set.mtime,
                    set.contentHash,
                    set.liveVersion,
                    set.tempo,
                    set.timeSig,
                    set.keyRoot,
                    set.keyScale,
                    set.inKey,
                    set.trackCount,
                    set.sceneCount,
                    set.arrangementEndBeats,
                    set.parsedJSON,
                ])
            else {
                throw ShelfStoreError.upsertReturnedNoRow(table: "set_file")
            }
            setIDsByPath[set.path] = setID

            guard input.contentParsed else { continue }

            // The save log is appended here, inside the write, because this is the only point at
            // which the project id and the parsed set both exist: the id is minted by
            // `upsertProject` a few lines above, and on a first scan there is no project row at
            // all before that. Carrying a pre-built record on `SetScanInput` would mean inventing
            // a project id and rewriting it, which is why it is not done that way.
            if let hash = set.contentHash {
                let uniqueSamples = Set(
                    input.samples.compactMap { $0.resolvedPath ?? $0.path }).count
                try statements.appendSaveLog.execute(arguments: [
                    projectID,
                    PathKey.lastComponent(of: set.path),
                    set.mtime,
                    hash,
                    set.size,
                    set.liveVersion,
                    set.tempo,
                    set.trackCount,
                    set.sceneCount,
                    uniqueSamples,
                    Self.encodeJSON(input.plugins.map(\.name)),
                    Date(),
                ])
            }

            try statements.deleteSamples.execute(arguments: [setID])
            for sample in input.samples {
                try statements.insertSample.execute(arguments: [
                    setID,
                    sample.path,
                    sample.relativePath,
                    sample.relativePathType,
                    sample.resolvedPath,
                    sample.status.rawValue,
                    sample.originalSize,
                    sample.originalCrc,
                ])
            }

            try statements.deletePlugins.execute(arguments: [setID])
            for plugin in input.plugins {
                try statements.insertPlugin.execute(arguments: [
                    setID,
                    plugin.format.rawValue,
                    plugin.name,
                    plugin.maker,
                    plugin.uidOrCodes,
                    plugin.count,
                    Self.encodeJSON(plugin.trackNames),
                ])
            }
        }

        try deleteRows(
            in: "set_file",
            projectID: projectID,
            keepingPaths: project.sets.map(\.setFile.path),
            in: db)

        for bounce in project.bounces {
            try statements.upsertBounce.execute(arguments: [
                projectID,
                bounce.path,
                bounce.size,
                bounce.mtime,
                bounce.hash,
                bounce.duration,
                bounce.sampleRate,
                bounce.lufsI,
                bounce.lufsStMax,
                bounce.truePeak,
                bounce.lra,
                bounce.correlation,
                bounce.peaksPath,
                bounce.listeningCopyPath,
            ])
        }
        try deleteRows(
            in: "bounce",
            projectID: projectID,
            keepingPaths: project.bounces.map(\.path),
            in: db)

        let currentSetID = project.currentSetPath.flatMap { setIDsByPath[$0] }
        try statements.updateCurrentSet.execute(arguments: [currentSetID, projectID])

        return projectID
    }

    private static func deleteRows(
        in table: String,
        projectID: Int64,
        keepingPaths paths: [String],
        in db: Database
    ) throws {
        if paths.isEmpty {
            try db.execute(sql: "DELETE FROM \(table) WHERE project_id = ?", arguments: [projectID])
        } else {
            let placeholders = databaseQuestionMarks(count: paths.count)
            var arguments: [any DatabaseValueConvertible] = [projectID]
            arguments.append(contentsOf: paths)
            try db.execute(
                sql: "DELETE FROM \(table) WHERE project_id = ? AND path NOT IN (\(placeholders))",
                arguments: StatementArguments(arguments))
        }
    }

    static func encodeJSON(_ values: [String]) -> String {
        guard let data = try? JSONEncoder().encode(values) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - Reading projects

    public func projects() async throws -> [ProjectRecord] {
        try await pool.read { db in try Self.fetchProjects(db) }
    }

    public func projects(status: ProjectStatus) async throws -> [ProjectRecord] {
        try await pool.read { db in
            try ProjectRecord.fetchAll(
                db,
                sql: """
                    SELECT * FROM project WHERE status = ?
                    ORDER BY last_modified DESC NULLS LAST, display_name COLLATE NOCASE
                    """,
                arguments: [status.rawValue])
        }
    }

    public func project(id: Int64) async throws -> ProjectRecord? {
        try await pool.read { db in try ProjectRecord.fetchOne(db, key: id) }
    }

    public func project(folderPath: String) async throws -> ProjectRecord? {
        try await pool.read { db in
            try ProjectRecord.fetchOne(
                db,
                sql: "SELECT * FROM project WHERE folder_path = ?",
                arguments: [folderPath])
        }
    }

    public func statusCounts() async throws -> [ProjectStatus: Int] {
        try await pool.read { db in
            var counts: [ProjectStatus: Int] = [:]
            let rows = try Row.fetchAll(db, sql: "SELECT status, COUNT(*) AS n FROM project GROUP BY status")
            for row in rows {
                let raw: String = row["status"]
                let count: Int = row["n"]
                if let status = ProjectStatus(rawValue: raw) {
                    counts[status] = count
                }
            }
            return counts
        }
    }

    /// Deletes a project and, by cascade, its sets, samples, plugin uses, bounces, tags and
    /// to-dos. This destroys user data: only call it when the user asked for it.
    public func deleteProject(id: Int64) async throws {
        try await pool.write { db in
            try db.execute(sql: "DELETE FROM project WHERE id = ?", arguments: [id])
        }
    }

    /// Removes projects whose folders a scan no longer finds. Destroys their user data, so this
    /// is never called from `save`: a project whose drive is unmounted must not lose its notes.
    ///
    /// Archived projects are exempt. After DESIGN.md §6.5 moves the original folder to the Bin, an
    /// archived project's folder is *expected* to be absent — it is the one case where "the scan
    /// cannot find it" means the feature worked, not that the project is gone.
    public func pruneProjects(keepingFolderPaths paths: [String]) async throws {
        try await pool.write { db in
            if paths.isEmpty {
                try db.execute(sql: "DELETE FROM project WHERE archived = 0")
            } else {
                let placeholders = databaseQuestionMarks(count: paths.count)
                try db.execute(
                    sql: """
                        DELETE FROM project
                        WHERE archived = 0 AND folder_path NOT IN (\(placeholders))
                        """,
                    arguments: StatementArguments(paths))
            }
        }
    }

    /// Drops everything a scan can rebuild, keeping projects and their user data.
    ///
    /// An **archived** project's rows are not rebuildable, so they are kept. Once DESIGN.md §6.5
    /// has moved the original folder to the Bin, no rescan can ever rediscover that project, and
    /// its `bounce` rows are the only record of the listening copies, waveform peaks and loudness
    /// that §6.5 promises survive archiving. Deleting them here would make Settings → Rebuild
    /// library a one-click, irreversible loss of data the user was told was safe.
    public func clearScanData() async throws {
        try await pool.write { db in
            try db.execute(sql: "UPDATE project SET current_set_id = NULL WHERE archived = 0")
            try db.execute(sql: """
                DELETE FROM set_file WHERE project_id IN (SELECT id FROM project WHERE archived = 0)
                """)
            try db.execute(sql: """
                DELETE FROM bounce WHERE project_id IN (SELECT id FROM project WHERE archived = 0)
                """)
            try db.execute(sql: "DELETE FROM installed_plugin")
        }
    }

    // MARK: - Reading sets and their contents

    public func sets(projectID: Int64, includeBackups: Bool = true) async throws -> [SetFileRecord] {
        try await pool.read { db in
            try SetFileRecord.fetchAll(
                db,
                sql: """
                    SELECT * FROM set_file
                    WHERE project_id = ? \(includeBackups ? "" : "AND is_backup = 0")
                    ORDER BY mtime ASC, path ASC
                    """,
                arguments: [projectID])
        }
    }

    public func currentSet(projectID: Int64) async throws -> SetFileRecord? {
        try await pool.read { db in
            try SetFileRecord.fetchOne(
                db,
                sql: """
                    SELECT s.* FROM set_file s
                    JOIN project p ON p.current_set_id = s.id
                    WHERE p.id = ?
                    """,
                arguments: [projectID])
        }
    }

    /// Set fingerprints for a project, keyed by path, so a scan can skip unchanged sets.
    public func setFingerprints(projectID: Int64) async throws -> [String: SetFingerprint] {
        try await pool.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT id, path, size, mtime, content_hash FROM set_file WHERE project_id = ?",
                arguments: [projectID])
            var fingerprints: [String: SetFingerprint] = [:]
            for row in rows {
                let path: String = row["path"]
                fingerprints[path] = SetFingerprint(
                    id: row["id"],
                    size: row["size"],
                    mtime: row["mtime"],
                    contentHash: row["content_hash"])
            }
            return fingerprints
        }
    }

    public func samples(setID: Int64) async throws -> [SampleRefRecord] {
        try await pool.read { db in
            try SampleRefRecord.fetchAll(
                db,
                sql: "SELECT * FROM sample_ref WHERE set_id = ? ORDER BY id",
                arguments: [setID])
        }
    }

    /// Every sample reference of the named sets, in set then id order.
    ///
    /// One query rather than one per set, because the archive check asks this of every set version
    /// a project has and the real library holds projects with dozens (GitHub #45). An empty list of
    /// ids answers empty without touching the database — `IN ()` is not valid SQLite.
    public func samples(setIDs: [Int64]) async throws -> [SampleRefRecord] {
        guard !setIDs.isEmpty else { return [] }
        return try await pool.read { db in
            let placeholders = databaseQuestionMarks(count: setIDs.count)
            return try SampleRefRecord.fetchAll(
                db,
                sql: """
                    SELECT * FROM sample_ref
                    WHERE set_id IN (\(placeholders))
                    ORDER BY set_id, id
                    """,
                arguments: StatementArguments(setIDs))
        }
    }

    public func sampleCounts(setID: Int64) async throws -> [SampleRefRecord.Status: Int] {
        try await pool.read { db in
            var counts: [SampleRefRecord.Status: Int] = [:]
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT status, COUNT(*) AS n FROM sample_ref WHERE set_id = ? GROUP BY status",
                arguments: [setID])
            for row in rows {
                let raw: String = row["status"]
                let count: Int = row["n"]
                if let status = SampleRefRecord.Status(rawValue: raw) {
                    counts[status] = count
                }
            }
            return counts
        }
    }

    /// The missing samples of the project's current set: what Live would open with silent clips.
    public func missingSamples(projectID: Int64) async throws -> [SampleRefRecord] {
        try await pool.read { db in
            try SampleRefRecord.fetchAll(
                db,
                sql: """
                    SELECT s.* FROM sample_ref s
                    JOIN project p ON p.current_set_id = s.set_id
                    WHERE p.id = ? AND s.status = ?
                    ORDER BY s.id
                    """,
                arguments: [projectID, SampleRefRecord.Status.missing.rawValue])
        }
    }

    public func pluginUses(setID: Int64) async throws -> [PluginUseRecord] {
        try await pool.read { db in
            try PluginUseRecord.fetchAll(
                db,
                sql: "SELECT * FROM plugin_use WHERE set_id = ? ORDER BY name COLLATE NOCASE",
                arguments: [setID])
        }
    }

    // MARK: - The save log

    /// Every save Shelf has noticed for a project, newest first (DESIGN.md §4.5).
    ///
    /// Ordered by `mtime`, not by when the row was written: a rescan discovers Live's `Backup/`
    /// files in whatever order the file system hands them over, and the timeline shows when the
    /// user saved, not when Shelf looked.
    public func saveLog(projectID: Int64) async throws -> [SaveLogRecord] {
        try await pool.read { db in
            try SaveLogRecord.fetchAll(
                db,
                sql: "SELECT * FROM save_log WHERE project_id = ? ORDER BY mtime DESC, id DESC",
                arguments: [projectID])
        }
    }

    public func saveLogCount(projectID: Int64) async throws -> Int {
        try await pool.read { db in
            try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM save_log WHERE project_id = ?",
                arguments: [projectID]) ?? 0
        }
    }

    public func bounces(projectID: Int64) async throws -> [BounceRecord] {
        try await pool.read { db in
            try BounceRecord.fetchAll(
                db,
                sql: "SELECT * FROM bounce WHERE project_id = ? ORDER BY mtime DESC, path",
                arguments: [projectID])
        }
    }

    // MARK: - Library folders

    public func libraryFolders() async throws -> [LibraryFolderRecord] {
        try await pool.read { db in
            try LibraryFolderRecord.fetchAll(db, sql: "SELECT * FROM library_folder ORDER BY path")
        }
    }

    @discardableResult
    public func addLibraryFolder(path: String, bookmark: Data? = nil) async throws -> LibraryFolderRecord {
        try await pool.write { db in
            var folder = LibraryFolderRecord(path: path, bookmark: bookmark)
            try folder.upsert(db)
            if folder.id == nil {
                folder.id = try Int64.fetchOne(
                    db,
                    sql: "SELECT id FROM library_folder WHERE path = ?",
                    arguments: [path])
            }
            return folder
        }
    }

    public func removeLibraryFolder(id: Int64) async throws {
        try await pool.write { db in
            try db.execute(sql: "DELETE FROM library_folder WHERE id = ?", arguments: [id])
        }
    }

    /// Project counts per library folder, for Settings → Library folders (DESIGN.md §3.5).
    public func projectCountsByLibraryFolder() async throws -> [Int64: Int] {
        try await pool.read { db in
            let folders = try LibraryFolderRecord.fetchAll(db, sql: "SELECT * FROM library_folder")
            var counts: [Int64: Int] = [:]
            for folder in folders {
                guard let id = folder.id else { continue }
                let prefix = folder.path.hasSuffix("/") ? folder.path : folder.path + "/"
                counts[id] = try Int.fetchOne(
                    db,
                    sql: """
                        SELECT COUNT(*) FROM project
                        WHERE folder_path = ? OR folder_path LIKE ? ESCAPE '\\'
                        """,
                    arguments: [folder.path, Self.likePrefix(prefix) + "%"]) ?? 0
            }
            return counts
        }
    }

    /// The newest modification time the scan recorded for anything in each project folder — the
    /// content half of `ProjectBackupFacts` (DESIGN.md §3.1, GitHub #59).
    ///
    /// Two grouped maxima rather than a walk of the folders, because the Library draws this for
    /// every row and may not stat 200 projects to render a table. Projects with no sets and no
    /// bounces are simply absent, which `ProjectBackupFacts` reads as "nothing known" rather than
    /// as "unchanged".
    ///
    /// **`Backup/` sets are included**, deliberately. A snapshot covers that folder
    /// (`SnapshotFileLister.Options.includesLiveBackupFolder`), so a change in it is a change the
    /// backup would carry — filtering `is_backup` here would have the column say "backed up" about
    /// bytes that are not.
    public func latestContentChanges() async throws -> [Int64: Date] {
        try await pool.read { db in
            var newest: [Int64: Double] = [:]
            for table in ["set_file", "bounce"] {
                // The table names are literals from the array above, never caller input.
                let rows = try Row.fetchAll(
                    db,
                    sql: "SELECT project_id, MAX(mtime) AS newest FROM \(table) GROUP BY project_id")
                for row in rows {
                    guard let id = Int64.fromDatabaseValue(row["project_id"]),
                          let mtime = Double.fromDatabaseValue(row["newest"]),
                          mtime > 0
                    else { continue }
                    if mtime > (newest[id] ?? 0) { newest[id] = mtime }
                }
            }
            return newest.mapValues { Date(timeIntervalSince1970: $0) }
        }
    }

    static func likePrefix(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }

    // MARK: - Installed plugins

    /// Replaces the whole installed-plugin table; that scan is a full enumeration every time.
    public func replaceInstalledPlugins(_ plugins: [InstalledPluginRecord]) async throws {
        try await pool.write { db in
            try db.execute(sql: "DELETE FROM installed_plugin")
            let statement = try db.makeStatement(sql: """
                INSERT INTO installed_plugin (format, name, maker, version, bundle_path, codes)
                VALUES (?, ?, ?, ?, ?, ?)
                """)
            for plugin in plugins {
                try statement.execute(arguments: [
                    plugin.format.rawValue,
                    plugin.name,
                    plugin.maker,
                    plugin.version,
                    plugin.bundlePath,
                    plugin.codes,
                ])
            }
        }
    }

    public func installedPlugins() async throws -> [InstalledPluginRecord] {
        try await pool.read { db in
            try InstalledPluginRecord.fetchAll(
                db,
                sql: "SELECT * FROM installed_plugin ORDER BY name COLLATE NOCASE, format")
        }
    }

    // MARK: - Library screen

    /// One row of the library table (DESIGN.md §3.1), assembled in a single read transaction.
    public struct ProjectSummary: Sendable, Equatable, Identifiable {
        public var project: ProjectRecord
        public var currentSet: SetFileRecord?
        public var setCount: Int
        public var pluginCount: Int
        public var missingSampleCount: Int
        public var bounceCount: Int
        public var tags: [String]

        public var id: Int64? { project.id }

        public init(
            project: ProjectRecord,
            currentSet: SetFileRecord? = nil,
            setCount: Int = 0,
            pluginCount: Int = 0,
            missingSampleCount: Int = 0,
            bounceCount: Int = 0,
            tags: [String] = []
        ) {
            self.project = project
            self.currentSet = currentSet
            self.setCount = setCount
            self.pluginCount = pluginCount
            self.missingSampleCount = missingSampleCount
            self.bounceCount = bounceCount
            self.tags = tags
        }
    }

    public func projectSummaries() async throws -> [ProjectSummary] {
        try await pool.read { db in
            let projects = try Self.fetchProjects(db)
            let currentSets = try SetFileRecord.fetchAll(
                db,
                sql: """
                    SELECT * FROM set_file
                    WHERE id IN (SELECT current_set_id FROM project WHERE current_set_id IS NOT NULL)
                    """)
            let setsByID = Dictionary(
                currentSets.compactMap { set in set.id.map { ($0, set) } },
                uniquingKeysWith: { first, _ in first })

            let setCounts = try Self.countsByProject(
                db, sql: "SELECT project_id, COUNT(*) AS n FROM set_file GROUP BY project_id")
            let bounceCounts = try Self.countsByProject(
                db, sql: "SELECT project_id, COUNT(*) AS n FROM bounce GROUP BY project_id")
            let pluginCounts = try Self.countsByProject(db, sql: """
                SELECT p.id AS project_id, COUNT(DISTINCT u.name) AS n
                FROM project p
                JOIN plugin_use u ON u.set_id = p.current_set_id
                GROUP BY p.id
                """)
            let missingCounts = try Self.countsByProject(db, sql: """
                SELECT p.id AS project_id,
                       COUNT(DISTINCT COALESCE(NULLIF(s.path, ''), NULLIF(s.relative_path, ''), s.id)) AS n
                FROM project p
                JOIN sample_ref s ON s.set_id = p.current_set_id AND s.status = 'missing'
                GROUP BY p.id
                """)

            var tagsByProject: [Int64: [String]] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT project_id, tag FROM tag ORDER BY tag") {
                let projectID: Int64 = row["project_id"]
                let tag: String = row["tag"]
                tagsByProject[projectID, default: []].append(tag)
            }

            return projects.map { project in
                let id = project.id ?? 0
                return ProjectSummary(
                    project: project,
                    currentSet: project.currentSetID.flatMap { setsByID[$0] },
                    setCount: setCounts[id] ?? 0,
                    pluginCount: pluginCounts[id] ?? 0,
                    missingSampleCount: missingCounts[id] ?? 0,
                    bounceCount: bounceCounts[id] ?? 0,
                    tags: tagsByProject[id] ?? [])
            }
        }
    }

    private static func fetchProjects(_ db: Database) throws -> [ProjectRecord] {
        try ProjectRecord.fetchAll(db, sql: """
            SELECT * FROM project
            ORDER BY last_modified DESC NULLS LAST, display_name COLLATE NOCASE
            """)
    }

    private static func countsByProject(_ db: Database, sql: String) throws -> [Int64: Int] {
        var counts: [Int64: Int] = [:]
        for row in try Row.fetchAll(db, sql: sql) {
            let projectID: Int64 = row["project_id"]
            let count: Int = row["n"]
            counts[projectID] = count
        }
        return counts
    }
}

// MARK: - Prepared statements

/// Prepared once per write transaction and reused for every row: a full scan writes rows for
/// hundreds of sets and thousands of samples.
private struct ScanStatements {
    let upsertProject: Statement
    let upsertSet: Statement
    let insertSample: Statement
    let deleteSamples: Statement
    let insertPlugin: Statement
    let deletePlugins: Statement
    let upsertBounce: Statement
    let appendSaveLog: Statement
    let updateCurrentSet: Statement

    init(_ db: Database) throws {
        upsertProject = try db.makeStatement(sql: """
            INSERT INTO project (folder_path, display_name, status, notes, created_at, last_modified, archived)
            VALUES (?, ?, ?, '', ?, ?, 0)
            ON CONFLICT(folder_path) DO UPDATE SET
                display_name = excluded.display_name,
                created_at = COALESCE(project.created_at, excluded.created_at),
                last_modified = COALESCE(excluded.last_modified, project.last_modified)
            RETURNING id
            """)

        upsertSet = try db.makeStatement(sql: """
            INSERT INTO set_file (
                project_id, path, is_backup, size, mtime, content_hash, live_version, tempo,
                time_sig, key_root, key_scale, in_key, track_count, scene_count,
                arrangement_end_beats, parsed_json)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(project_id, path) DO UPDATE SET
                is_backup = excluded.is_backup,
                size = excluded.size,
                mtime = excluded.mtime,
                content_hash = excluded.content_hash,
                live_version = excluded.live_version,
                tempo = excluded.tempo,
                time_sig = excluded.time_sig,
                key_root = excluded.key_root,
                key_scale = excluded.key_scale,
                in_key = excluded.in_key,
                track_count = excluded.track_count,
                scene_count = excluded.scene_count,
                arrangement_end_beats = excluded.arrangement_end_beats,
                parsed_json = COALESCE(excluded.parsed_json, set_file.parsed_json)
            RETURNING id
            """)

        insertSample = try db.makeStatement(sql: """
            INSERT INTO sample_ref (
                set_id, path, relative_path, relative_path_type, resolved_path, status,
                original_size, original_crc)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            """)
        deleteSamples = try db.makeStatement(sql: "DELETE FROM sample_ref WHERE set_id = ?")

        insertPlugin = try db.makeStatement(sql: """
            INSERT INTO plugin_use (set_id, format, name, maker, uid_or_codes, count, track_names_json)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            """)
        deletePlugins = try db.makeStatement(sql: "DELETE FROM plugin_use WHERE set_id = ?")

        // Analysis is expensive, so it is kept when the file's hash says the bounce is unchanged
        // and the scan has nothing newer to offer.
        let analysisColumns = [
            "duration", "sample_rate", "lufs_i", "lufs_st_max", "true_peak", "lra",
            "correlation", "peaks_path", "listening_copy_path",
        ]
        let keep = analysisColumns.map { column in
            """
            \(column) = CASE WHEN excluded.hash IS bounce.hash \
            THEN COALESCE(excluded.\(column), bounce.\(column)) ELSE excluded.\(column) END
            """
        }.joined(separator: ",\n    ")
        upsertBounce = try db.makeStatement(sql: """
            INSERT INTO bounce (
                project_id, path, size, mtime, hash, duration, sample_rate, lufs_i, lufs_st_max,
                true_peak, lra, correlation, peaks_path, listening_copy_path)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(project_id, path) DO UPDATE SET
                size = excluded.size,
                mtime = excluded.mtime,
                \(keep),
                hash = excluded.hash
            """)

        // OR IGNORE, not an upsert: a save log row is a record of something that happened, and
        // re-parsing the same bytes is not a new save. The unique key is (project_id, content_hash).
        appendSaveLog = try db.makeStatement(sql: """
            INSERT OR IGNORE INTO save_log (
                project_id, set_name, mtime, content_hash, size, live_version, tempo,
                track_count, scene_count, unique_sample_count, plugins_json, recorded_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """)

        updateCurrentSet = try db.makeStatement(
            sql: "UPDATE project SET current_set_id = ? WHERE id = ?")
    }
}
