import Foundation
import GRDB

/// When a copied sample is worth mentioning (DESIGN.md §3.3, principle 7).
///
/// Live's own Collect All and Save copies samples into the project folder on purpose, so some
/// duplication is the healthy state of a library, not a fault. Both floors exist to keep the amber
/// card quiet until there is a real amount of space to win back:
///
/// - `minimumCopyBytes` drops files too small for a second copy to cost anything. A one-shot
///   duplicated across forty folders is a rounding error on any disk made this decade, and listing
///   hundreds of them would bury the stems and loops that actually matter.
/// - `minimumReclaimableBytes` decides whether the card appears at all. A gigabyte is the point at
///   which deleting copies is worth an evening; below it the card would be nagging about nothing.
///   The mockup's 4.2 GB sits comfortably above it.
public struct DuplicateSampleOptions: Sendable, Equatable {
    public var minimumCopyBytes: Int64
    public var minimumReclaimableBytes: Int64

    public init(
        minimumCopyBytes: Int64 = 1 << 20,
        minimumReclaimableBytes: Int64 = 1 << 30
    ) {
        self.minimumCopyBytes = minimumCopyBytes
        self.minimumReclaimableBytes = minimumReclaimableBytes
    }

    public static let `default` = DuplicateSampleOptions()
}

/// One `sample_ref` row, reduced to what grouping needs.
public struct DuplicateSampleCandidate: Sendable, Equatable {
    /// Where the scan found the file. A row that never resolved has nothing to compare.
    public var resolvedPath: String
    /// `original_size`, the size Live recorded in the `FileRef`. A row without one is skipped:
    /// the only way to learn the size would be to go to the disk, and health never does that
    /// (principle 5).
    public var byteCount: Int64?
    /// `original_crc`. Not a CRC-32 and not an identifier on its own (DESIGN.md §11), but it is
    /// "useful for comparing two FileRefs to each other", which is exactly this job: it is read
    /// only to *reject* two same-sized files that disagree.
    public var checksum: Int?

    public init(resolvedPath: String, byteCount: Int64?, checksum: Int? = nil) {
        self.resolvedPath = resolvedPath
        self.byteCount = byteCount
        self.checksum = checksum
    }
}

/// A project folder a copy can live in.
public struct DuplicateSampleProject: Sendable, Equatable {
    public var id: Int64?
    public var name: String
    public var folderPath: String

    public init(id: Int64?, name: String, folderPath: String) {
        self.id = id
        self.name = name
        self.folderPath = folderPath
    }
}

/// One copy of a duplicated file, and the project folder holding it.
public struct DuplicateSampleCopy: Sendable, Equatable, Identifiable {
    public var path: String
    public var projectID: Int64?
    public var projectName: String
    public var projectFolderPath: String

    public var id: String { path }

    public init(path: String, projectID: Int64?, projectName: String, projectFolderPath: String) {
        self.path = path
        self.projectID = projectID
        self.projectName = projectName
        self.projectFolderPath = projectFolderPath
    }
}

/// One file that exists as separate copies in more than one project folder.
public struct DuplicateSampleGroup: Sendable, Equatable, Identifiable {
    public var fileName: String
    /// The size of a single copy; every copy in the group has the same one.
    public var byteCount: Int64
    /// Sorted by path, so the order a group is shown in never depends on row order.
    public var copies: [DuplicateSampleCopy]

    public var id: String { "\(fileName.lowercased())|\(byteCount)" }

    public init(fileName: String, byteCount: Int64, copies: [DuplicateSampleCopy]) {
        self.fileName = fileName
        self.byteCount = byteCount
        self.copies = copies
    }

    public var copyCount: Int { copies.count }

    /// Distinct project folders holding a copy, in the order the copies are listed.
    public var projectFolderPaths: [String] {
        var seen = Set<String>()
        return copies.map(\.projectFolderPath).filter { seen.insert($0).inserted }
    }

    /// What deleting every copy but one would give back.
    public var reclaimableBytes: Int64 { byteCount * Int64(max(copyCount - 1, 0)) }
}

/// What the "Duplicate samples" card and a future "Review duplicates" list both read.
public struct DuplicateSampleReport: Sendable, Equatable {
    /// Biggest win first.
    public var groups: [DuplicateSampleGroup]
    public var reclaimableBytes: Int64
    /// Whether `reclaimableBytes` cleared `DuplicateSampleOptions.minimumReclaimableBytes`.
    ///
    /// Stored rather than recomputed so the groups stay readable by a review list even when the
    /// total is too small to deserve a card.
    public var meetsCardThreshold: Bool

    public init(
        groups: [DuplicateSampleGroup] = [],
        reclaimableBytes: Int64 = 0,
        meetsCardThreshold: Bool = false
    ) {
        self.groups = groups
        self.reclaimableBytes = reclaimableBytes
        self.meetsCardThreshold = meetsCardThreshold
    }

    public static let empty = DuplicateSampleReport()

    /// Files that exist more than once, not the number of copies.
    public var fileCount: Int { groups.count }

    public var projectFolderCount: Int {
        var folders = Set<String>()
        for group in groups { folders.formUnion(group.projectFolderPaths) }
        return folders.count
    }
}

/// Finds samples that have been copied into several project folders (DESIGN.md §3.3).
///
/// Everything here comes from `sample_ref` rows the scan already wrote: the finder never looks at
/// a disk (principle 5) and never flags a sample merely for living in a shared library — one file
/// referenced by twenty projects is normal and is not a duplicate (principle 7). Only a file that
/// physically exists inside two or more project folders counts.
public enum DuplicateSampleFinder {
    public static func find(
        samples: [DuplicateSampleCandidate],
        projects: [DuplicateSampleProject],
        options: DuplicateSampleOptions = .default
    ) -> DuplicateSampleReport {
        var projectsByFolder: [String: DuplicateSampleProject] = [:]
        for project in projects {
            let key = PathKey.normalise(project.folderPath)
            guard key.count > 1 else { continue }
            projectsByFolder[key] = project
        }
        // Nothing can be "copied across project folders" when there is only one folder.
        guard projectsByFolder.count > 1 else { return .empty }
        let folders = Set(projectsByFolder.keys)

        let copies = locateCopies(samples, in: folders, options: options)
        let groups = group(copies, projectsByFolder: projectsByFolder)
        let reclaimable = groups.reduce(0) { $0 + $1.reclaimableBytes }
        return DuplicateSampleReport(
            groups: groups,
            reclaimableBytes: reclaimable,
            meetsCardThreshold: !groups.isEmpty && reclaimable >= options.minimumReclaimableBytes)
    }

    /// Reads the candidates straight out of the database.
    public static func find(
        in database: ShelfDatabase,
        options: DuplicateSampleOptions = .default
    ) async throws -> DuplicateSampleReport {
        let rows = try await database.read { db in try Rows(db, minimumBytes: options.minimumCopyBytes) }
        return find(samples: rows.samples, projects: rows.projects, options: options)
    }

    // MARK: - One entry per file on disk

    /// What one path on disk looks like once every row naming it has been read.
    private struct Copy {
        var size: Int64
        var checksum: Int?
        var folder: String
        var fileName: String
    }

    /// Collapses rows to files.
    ///
    /// The same file is referenced by every set in a project and often several times within one
    /// set, so rows are not copies: paths are. Two rows for one path that disagree about the file
    /// are dropped rather than guessed at.
    private static func locateCopies(
        _ samples: [DuplicateSampleCandidate],
        in folders: Set<String>,
        options: DuplicateSampleOptions
    ) -> [String: Copy] {
        var copies: [String: Copy] = [:]
        var contradicted = Set<String>()

        for sample in samples {
            guard let size = sample.byteCount, size >= options.minimumCopyBytes else { continue }
            let path = PathKey.normalise(sample.resolvedPath)
            guard path.count > 1 else { continue }
            // Outside every project folder: a library or pack sample, which is not a copy.
            guard let folder = PathKey.nearestAncestor(of: path, in: folders) else { continue }
            let fileName = PathKey.lastComponent(of: path)
            guard !fileName.isEmpty else { continue }

            guard var existing = copies[path] else {
                copies[path] = Copy(size: size, checksum: sample.checksum, folder: folder, fileName: fileName)
                continue
            }
            if existing.size != size {
                contradicted.insert(path)
                continue
            }
            if let checksum = sample.checksum {
                if let known = existing.checksum, known != checksum {
                    contradicted.insert(path)
                    continue
                }
                existing.checksum = checksum
                copies[path] = existing
            }
        }

        for path in contradicted { copies.removeValue(forKey: path) }
        return copies
    }

    // MARK: - Grouping

    /// Groups copies by file name and size.
    ///
    /// Name plus size is the strongest identity available without reading bytes, and the card is
    /// informational — it offers a review, never a deletion. Where the rows also carry an
    /// `original_crc`, a disagreement throws the whole group away: being quiet is cheaper than
    /// being wrong (principle 7).
    private static func group(
        _ copies: [String: Copy],
        projectsByFolder: [String: DuplicateSampleProject]
    ) -> [DuplicateSampleGroup] {
        var byIdentity: [String: [(path: String, copy: Copy)]] = [:]
        for (path, copy) in copies {
            let identity = "\(copy.fileName.lowercased())|\(copy.size)"
            byIdentity[identity, default: []].append((path, copy))
        }

        var groups: [DuplicateSampleGroup] = []
        for (_, members) in byIdentity {
            guard members.count > 1 else { continue }
            guard Set(members.map(\.copy.folder)).count > 1 else { continue }
            let checksums = Set(members.compactMap(\.copy.checksum))
            guard checksums.count <= 1 else { continue }
            guard let first = members.first else { continue }

            let sorted = members.sorted { $0.path < $1.path }
            groups.append(
                DuplicateSampleGroup(
                    fileName: first.copy.fileName,
                    byteCount: first.copy.size,
                    copies: sorted.map { member in
                        let project = projectsByFolder[member.copy.folder]
                        return DuplicateSampleCopy(
                            path: member.path,
                            projectID: project?.id,
                            projectName: project?.name ?? PathKey.lastComponent(of: member.copy.folder),
                            projectFolderPath: member.copy.folder)
                    }))
        }

        // Dictionary order is not stable, so the sort has to settle every tie itself.
        return groups.sorted { left, right in
            if left.reclaimableBytes != right.reclaimableBytes {
                return left.reclaimableBytes > right.reclaimableBytes
            }
            if left.fileName != right.fileName { return left.fileName < right.fileName }
            return left.id < right.id
        }
    }

    // MARK: - Reading

    /// One read transaction for both queries, so the folders and the samples agree with each other.
    private struct Rows: Sendable {
        var samples: [DuplicateSampleCandidate]
        var projects: [DuplicateSampleProject]

        init(_ db: Database, minimumBytes: Int64) throws {
            // Archived projects are left out: DESIGN.md §6.5 may have moved the folder to the Bin,
            // so its sample rows describe copies that are not on the disk any more. Counting them
            // would promise space that deleting cannot give back.
            projects = try Row
                .fetchAll(db, sql: "SELECT id, display_name, folder_path FROM project WHERE archived = 0")
                .map {
                    DuplicateSampleProject(
                        id: $0["id"],
                        name: $0["display_name"],
                        folderPath: $0["folder_path"])
                }
            // DISTINCT because a sample is referenced once per set and often many times per set;
            // the size floor is applied here so a large library never materialises rows the
            // grouping would throw away. `sample_ref_on_resolved_path` serves both.
            samples = try Row
                .fetchAll(
                    db,
                    sql: """
                        SELECT DISTINCT resolved_path, original_size, original_crc
                        FROM sample_ref
                        WHERE resolved_path IS NOT NULL AND original_size >= ?
                        """,
                    arguments: [minimumBytes])
                .map {
                    DuplicateSampleCandidate(
                        resolvedPath: $0["resolved_path"],
                        byteCount: $0["original_size"],
                        checksum: $0["original_crc"])
                }
        }
    }
}
