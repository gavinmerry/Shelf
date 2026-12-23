import Foundation
import GRDB
import Testing
@testable import ShelfCore

@Suite("Writing a scan")
struct ScanWriteTests {
    @Test func savesTheFixtureProjectAndReadsItBack() async throws {
        try await withTempDatabase { database in
            let projectID = try await database.library.save(fixtureScan())

            let project = try #require(try await database.library.project(id: projectID))
            #expect(project.folderPath == Fixture.projectFolder.path)
            #expect(project.displayName == "Triple Point - UKG Idea 2")
            #expect(project.status == .idea)

            // The current set plus Live's four auto-backups (fixtures/README.md).
            let sets = try await database.library.sets(projectID: projectID)
            #expect(sets.count == 5)
            #expect(sets.filter(\.isBackup).count == 4)

            let current = try #require(try await database.library.currentSet(projectID: projectID))
            #expect(current.path == Fixture.currentSetPath)
            #expect(current.liveVersion == "Ableton Live 12.4.17")
            #expect(current.tempo == 139.5)
            #expect(current.timeSig == "4/4")
            #expect(current.keyRoot == 0)
            #expect(current.keyScale == 0)
            #expect(current.inKey)
            #expect(current.trackCount == 9)
            #expect(current.sceneCount == 8)
            #expect(current.arrangementEndBeats == 112)
            #expect(current.size > 0)

            let samples = try await database.library.samples(setID: current.id!)
            #expect(samples.count == 10)
            let counts = try await database.library.sampleCounts(setID: current.id!)
            #expect(counts[.inProject] == 5)
            #expect(counts[.missing] == 5)

            let missing = try await database.library.missingSamples(projectID: projectID)
            #expect(missing.count == 5)
            #expect(missing.allSatisfy { $0.resolvedPath == nil })
            #expect(missing.allSatisfy { $0.relativePathType == 6 })

            let plugins = try await database.library.pluginUses(setID: current.id!)
            #expect(plugins.map(\.name) == ["EchoBoy", "FASTERMASTER", "Phase Plant", "Pro-Q 3"])
            #expect(plugins.first { $0.name == "Pro-Q 3" }?.format == .audioUnit)
            #expect(plugins.first { $0.name == "Pro-Q 3" }?.trackNames == ["DRUMS"])

            #expect(try await database.library.bounces(projectID: projectID).count == 1)
        }
    }

    @Test func rescanningKeepsUserDataAndDoesNotDuplicateRows() async throws {
        try await withTempDatabase { database in
            let projectID = try await database.library.save(fixtureScan())
            try await database.userData.setStatus(.mixing, projectID: projectID)
            try await database.userData.setRating(4, projectID: projectID)
            try await database.userData.setNotes("vocal needs riding", projectID: projectID)
            try await database.userData.setTags(["ukg", "2-step"], projectID: projectID)
            try await database.userData.addTodo("fix the hats", projectID: projectID)
            let setIDsBefore = try await database.library.sets(projectID: projectID).compactMap(\.id)

            var second = try fixtureScan()
            second.displayName = "Triple Point - UKG Idea 2 (renamed)"
            let secondID = try await database.library.save(second)

            #expect(secondID == projectID)
            let project = try #require(try await database.library.project(id: projectID))
            #expect(project.displayName == "Triple Point - UKG Idea 2 (renamed)")
            #expect(project.status == .mixing)
            #expect(project.rating == 4)
            #expect(project.notes == "vocal needs riding")

            let data = try #require(try await database.userData.userData(projectID: projectID))
            #expect(data.tags == ["2-step", "ukg"])
            #expect(data.todos.map(\.text) == ["fix the hats"])

            let sets = try await database.library.sets(projectID: projectID)
            #expect(sets.count == 5)
            #expect(sets.compactMap(\.id).sorted() == setIDsBefore.sorted(), "set ids must stay stable")

            let current = try #require(try await database.library.currentSet(projectID: projectID))
            #expect(try await database.library.samples(setID: current.id!).count == 10)
            #expect(try await database.library.pluginUses(setID: current.id!).count == 4)

            let totals = try await database.read { db in
                (
                    sets: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM set_file") ?? 0,
                    samples: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sample_ref") ?? 0,
                    plugins: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM plugin_use") ?? 0,
                    bounces: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM bounce") ?? 0
                )
            }
            #expect(totals.sets == 5)
            #expect(totals.samples == 14)
            #expect(totals.plugins == 8)
            #expect(totals.bounces == 1)
        }
    }

    @Test func setsThatDisappearedAreRemoved() async throws {
        try await withTempDatabase { database in
            let projectID = try await database.library.save(fixtureScan())

            var pruned = try fixtureScan()
            pruned.sets = Array(pruned.sets.prefix(1))
            pruned.bounces = []
            try await database.library.save(pruned)

            let sets = try await database.library.sets(projectID: projectID)
            #expect(sets.count == 1)
            #expect(sets.first?.isBackup == false)
            #expect(try await database.library.bounces(projectID: projectID).isEmpty)
            #expect(try await database.library.currentSet(projectID: projectID) != nil)
        }
    }

    @Test func unparsedSetsKeepTheirSamplesAndPlugins() async throws {
        try await withTempDatabase { database in
            let projectID = try await database.library.save(fixtureScan())
            let current = try #require(try await database.library.currentSet(projectID: projectID))

            var skipped = try fixtureScan()
            skipped.sets = skipped.sets.map { set in
                var set = set
                set.samples = []
                set.plugins = []
                set.contentParsed = false
                return set
            }
            try await database.library.save(skipped)

            #expect(try await database.library.samples(setID: current.id!).count == 10)
            #expect(try await database.library.pluginUses(setID: current.id!).count == 4)
        }
    }

    @Test func reparsingReplacesSamplesAndPlugins() async throws {
        try await withTempDatabase { database in
            let projectID = try await database.library.save(fixtureScan())
            let current = try #require(try await database.library.currentSet(projectID: projectID))

            var relinked = try fixtureScan()
            relinked.sets[0].samples = relinked.sets[0].samples.map { sample in
                var sample = sample
                if sample.status == .missing {
                    sample.status = .library
                    sample.resolvedPath = "/Volumes/Samples" + (sample.relativePath ?? "")
                }
                return sample
            }
            try await database.library.save(relinked)

            let counts = try await database.library.sampleCounts(setID: current.id!)
            #expect(counts[.missing] == nil)
            #expect(counts[.library] == 5)
            #expect(try await database.library.missingSamples(projectID: projectID).isEmpty)
        }
    }

    @Test func bounceAnalysisSurvivesARescanOfTheSameFile() async throws {
        try await withTempDatabase { database in
            var scan = try fixtureScan()
            scan.bounces[0].lufsI = -8.4
            scan.bounces[0].duration = 212.4
            scan.bounces[0].peaksPath = "/tmp/peaks/bounce-hash.peaks"
            let projectID = try await database.library.save(scan)

            // A later scan that has not analysed the file yet sends nil for the analysis columns.
            try await database.library.save(try fixtureScan())
            let kept = try #require(try await database.library.bounces(projectID: projectID).first)
            #expect(kept.lufsI == -8.4)
            #expect(kept.duration == 212.4)
            #expect(kept.peaksPath == "/tmp/peaks/bounce-hash.peaks")

            // A re-exported bounce (new hash) drops the stale analysis.
            var changed = try fixtureScan()
            changed.bounces[0].hash = "a-different-hash"
            try await database.library.save(changed)
            let reset = try #require(try await database.library.bounces(projectID: projectID).first)
            #expect(reset.lufsI == nil)
            #expect(reset.duration == nil)
            #expect(reset.peaksPath == nil)
        }
    }

    @Test func projectSummariesDriveTheLibraryTable() async throws {
        try await withTempDatabase { database in
            let projectID = try await database.library.save(fixtureScan())
            try await database.userData.setTags(["ukg"], projectID: projectID)
            try await database.library.save(
                ProjectScanInput(folderPath: "/tmp/Projects/Empty", displayName: "Empty"))

            let summaries = try await database.library.projectSummaries()
            #expect(summaries.count == 2)
            let fixture = try #require(summaries.first { $0.project.id == projectID })
            #expect(fixture.setCount == 5)
            #expect(fixture.pluginCount == 4)
            #expect(fixture.missingSampleCount == 5)
            #expect(fixture.bounceCount == 1)
            #expect(fixture.tags == ["ukg"])
            #expect(fixture.currentSet?.tempo == 139.5)

            let empty = try #require(summaries.first { $0.project.displayName == "Empty" })
            #expect(empty.setCount == 0)
            #expect(empty.missingSampleCount == 0)
            #expect(empty.currentSet == nil)
        }
    }

    @Test func statusCountsFeedTheSidebar() async throws {
        try await withTempDatabase { database in
            let a = try await makeProject(database, folderPath: "/tmp/a", displayName: "A")
            let b = try await makeProject(database, folderPath: "/tmp/b", displayName: "B")
            _ = try await makeProject(database, folderPath: "/tmp/c", displayName: "C")
            try await database.userData.setStatus(.mixing, projectID: a)
            try await database.userData.setStatus(.mixing, projectID: b)

            let counts = try await database.library.statusCounts()
            #expect(counts[.mixing] == 2)
            #expect(counts[.idea] == 1)
            #expect(counts[.finished] == nil)
            #expect(try await database.library.projects(status: .mixing).count == 2)
        }
    }

    @Test func clearScanDataKeepsProjectsAndUserData() async throws {
        try await withTempDatabase { database in
            let projectID = try await database.library.save(fixtureScan())
            try await database.userData.setNotes("keep", projectID: projectID)
            try await database.userData.addTodo("keep this too", projectID: projectID)
            try await database.library.replaceInstalledPlugins([
                InstalledPluginRecord(format: .vst3, name: "Phase Plant"),
            ])

            try await database.library.clearScanData()

            let project = try #require(try await database.library.project(id: projectID))
            #expect(project.notes == "keep")
            #expect(project.currentSetID == nil)
            #expect(try await database.library.sets(projectID: projectID).isEmpty)
            #expect(try await database.library.bounces(projectID: projectID).isEmpty)
            #expect(try await database.library.installedPlugins().isEmpty)
            #expect(try await database.userData.todos(projectID: projectID).count == 1)
        }
    }

    /// Rebuild library must not destroy what a rescan can never find again. Once DESIGN.md §6.5
    /// bins an archived project's folder, its bounce rows are the only record of the listening
    /// copies, peaks and loudness the archive promised to keep.
    @Test func clearScanDataKeepsAnArchivedProjectsBouncesAndSets() async throws {
        try await withTempDatabase { database in
            let liveID = try await makeProject(database, folderPath: "/tmp/Live One", displayName: "Live One")
            let archivedID = try await makeProject(
                database, folderPath: "/tmp/Archived One", displayName: "Archived One")
            for id in [liveID, archivedID] {
                try await database.write { db in
                    var bounce = BounceRecord(
                        projectID: id,
                        path: "/tmp/b-\(id).wav",
                        lufsI: -9.5,
                        listeningCopyPath: "/listening/\(id).m4a")
                    try bounce.insert(db)
                }
            }
            try await database.write { db in
                try db.execute(
                    sql: "UPDATE project SET archived = 1 WHERE id = ?", arguments: [archivedID])
            }

            try await database.library.clearScanData()

            #expect(try await database.library.bounces(projectID: liveID).isEmpty)
            let kept = try await database.library.bounces(projectID: archivedID)
            #expect(kept.count == 1)
            #expect(kept[0].listeningCopyPath == "/listening/\(archivedID).m4a")
            #expect(kept[0].lufsI == -9.5)
        }
    }

    @Test func pruningRemovesOnlyProjectsLeftOut() async throws {
        try await withTempDatabase { database in
            _ = try await database.library.save(fixtureScan())
            _ = try await makeProject(database, folderPath: "/tmp/gone", displayName: "Gone")

            try await database.library.pruneProjects(keepingFolderPaths: [Fixture.projectFolder.path])

            let projects = try await database.library.projects()
            #expect(projects.map(\.folderPath) == [Fixture.projectFolder.path])
        }
    }

    @Test func installedPluginsAreReplacedWholesale() async throws {
        try await withTempDatabase { database in
            try await database.library.replaceInstalledPlugins([
                InstalledPluginRecord(format: .vst3, name: "Phase Plant", maker: "Kilohearts", version: "2.2.9"),
                InstalledPluginRecord(format: .audioUnit, name: "Pro-Q 3", maker: "FabFilter", codes: "aufx Fq3m Fabf"),
            ])
            #expect(try await database.library.installedPlugins().count == 2)

            try await database.library.replaceInstalledPlugins([
                InstalledPluginRecord(format: .vst2, name: "EchoBoy"),
            ])
            let plugins = try await database.library.installedPlugins()
            #expect(plugins.map(\.name) == ["EchoBoy"])
            #expect(plugins.first?.format == .vst2)
        }
    }

    @Test func pluginsWithNoTrackNamesStillReadBack() async throws {
        try await withTempDatabase { database in
            let path = "/tmp/Projects/P/set.als"
            let projectID = try await database.library.save(ProjectScanInput(
                folderPath: "/tmp/Projects/P",
                displayName: "P",
                sets: [SetScanInput(
                    setFile: SetFileRecord(path: path),
                    plugins: [PluginUseRecord(format: .vst3, name: "Phase Plant", count: 2)])],
                currentSetPath: path))
            let setID = try #require(try await database.library.sets(projectID: projectID).first?.id)

            let plugins = try await database.library.pluginUses(setID: setID)
            #expect(plugins.map(\.name) == ["Phase Plant"])
            #expect(plugins.first?.trackNames == [])
            #expect(plugins.first?.count == 2)

            let stored = try await database.read { db in
                try String.fetchOne(db, sql: "SELECT track_names_json FROM plugin_use")
            }
            #expect(stored == "[]", "track_names_json must never be NULL")
        }
    }

    @Test func libraryFoldersCountTheirProjects() async throws {
        try await withTempDatabase { database in
            let root = "/tmp/Projects"
            let folder = try await database.library.addLibraryFolder(path: root)
            _ = try await makeProject(database, folderPath: "/tmp/Projects/One", displayName: "One")
            _ = try await makeProject(database, folderPath: "/tmp/Projects/Two", displayName: "Two")
            _ = try await makeProject(database, folderPath: "/tmp/Elsewhere/Three", displayName: "Three")

            let counts = try await database.library.projectCountsByLibraryFolder()
            #expect(counts[folder.id!] == 2)
            #expect(try await database.library.libraryFolders().map(\.path) == [root])

            try await database.library.removeLibraryFolder(id: folder.id!)
            #expect(try await database.library.libraryFolders().isEmpty)
        }
    }

    @Test func setFingerprintsLetAScanSkipUnchangedSets() async throws {
        try await withTempDatabase { database in
            let projectID = try await database.library.save(fixtureScan())
            let fingerprints = try await database.library.setFingerprints(projectID: projectID)
            #expect(fingerprints.count == 5)

            let current = try #require(fingerprints[Fixture.currentSetPath])
            let onDisk = try Fixture.attributes(ofFileAt: Fixture.currentSetPath)
            #expect(current.size == onDisk.size)
            #expect(current.mtime == onDisk.mtime)
            #expect(current.contentHash == "current-hash")
        }
    }

    @Test func aFullScanSizedBatchWritesEveryRow() async throws {
        try await withTempDatabase { database in
            // The real library in DESIGN.md is 593 sets; here they are spread over 100 projects
            // with 12 sample refs each, which is what the fixture's current set has.
            let totalSets = 593
            var projects: [ProjectScanInput] = []
            var remaining = totalSets
            for projectIndex in 0..<100 {
                let setCount = min(remaining, projectIndex == 99 ? remaining : 6)
                remaining -= setCount
                let sets = (0..<setCount).map { setIndex in
                    SetScanInput(
                        setFile: SetFileRecord(
                            path: "/tmp/Projects/P\(projectIndex)/set\(setIndex).als",
                            isBackup: setIndex > 0,
                            tempo: 139.5),
                        samples: (0..<12).map { sampleIndex in
                            SampleRefRecord(
                                path: "/tmp/Samples/s\(sampleIndex).wav",
                                relativePathType: 3,
                                resolvedPath: "/tmp/Samples/s\(sampleIndex).wav",
                                status: .inProject)
                        },
                        plugins: [PluginUseRecord(format: .vst3, name: "Phase Plant")])
                }
                projects.append(ProjectScanInput(
                    folderPath: "/tmp/Projects/P\(projectIndex)",
                    displayName: "P\(projectIndex)",
                    sets: sets,
                    currentSetPath: sets.first?.setFile.path))
            }

            let ids = try await database.library.save(projects)
            #expect(ids.count == 100)
            #expect(Set(ids).count == 100)

            let totals = try await database.read { db in
                (
                    sets: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM set_file") ?? 0,
                    samples: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sample_ref") ?? 0,
                    plugins: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM plugin_use") ?? 0
                )
            }
            #expect(totals.sets == totalSets)
            #expect(totals.samples == totalSets * 12)
            #expect(totals.plugins == totalSets)
        }
    }
}
