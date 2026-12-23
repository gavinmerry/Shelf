import Foundation
import Testing
@testable import ShelfCore

@Suite("Project health cards")
struct ProjectHealthTests {
    // MARK: - Hand-built inputs

    private func summary(
        id: Int64,
        _ name: String,
        status: ProjectStatus = .idea,
        archived: Bool = false,
        missing: Int = 0,
        bounces: Int = 1
    ) -> LibraryStore.ProjectSummary {
        LibraryStore.ProjectSummary(
            project: ProjectRecord(
                id: id,
                folderPath: "/Music/Projects/\(name)",
                displayName: name,
                status: status,
                archived: archived),
            missingSampleCount: missing,
            bounceCount: bounces)
    }

    private func missingPlugins(_ plugins: [(name: String, project: String)]) -> PluginLibrarySummary {
        PluginLibrarySummary(
            rows: plugins.enumerated().map { index, plugin in
                PluginRow(
                    id: "name:\(plugin.name.lowercased())",
                    name: plugin.name,
                    status: .missing,
                    projects: [PluginProjectReference(id: String(index + 1), name: plugin.project)])
            },
            missingCount: plugins.count)
    }

    private func duplicates(files: Int, folders: Int, bytesPerCopy: Int64) -> DuplicateSampleReport {
        let groups = (0..<files).map { index in
            DuplicateSampleGroup(
                fileName: "break \(index).wav",
                byteCount: bytesPerCopy,
                copies: (0..<folders).map { folder in
                    DuplicateSampleCopy(
                        path: "/Music/Projects/P\(folder)/Samples/break \(index).wav",
                        projectID: Int64(folder + 1),
                        projectName: "P\(folder)",
                        projectFolderPath: "/Music/Projects/P\(folder)")
                })
        }
        return DuplicateSampleReport(
            groups: groups,
            reclaimableBytes: groups.reduce(0) { $0 + $1.reclaimableBytes },
            meetsCardThreshold: true)
    }

    // MARK: - Which cards appear

    @Test func anEmptyLibraryProducesNoCardsRatherThanFiveZeroes() {
        let report = ProjectHealthBuilder.build(projects: [])

        #expect(report.isEmpty)
        #expect(report.cards.isEmpty)
        #expect(report.card(.missingSamples) == nil)
    }

    /// The column can still be drawn at a fixed height when a screen wants that.
    @Test func allCardsFillsTheGapsWithEmptyOnes() {
        let report = ProjectHealthBuilder.build(projects: [summary(id: 1, "Lowlands", status: .finished)])

        #expect(report.cards.map(\.kind) == [.readyToArchive])
        #expect(report.allCards.map(\.kind) == ProjectHealthCard.Kind.allCases)
        let empty = report.allCards.filter(\.isEmpty)
        #expect(empty.count == 4)
        let labelled = report.allCards.filter { !$0.title.isEmpty && !$0.actionLabel.isEmpty }
        #expect(labelled.count == 5)
    }

    @Test func cardsComeInTheMockupsOrder() {
        let report = ProjectHealthBuilder.build(
            projects: [
                summary(id: 1, "untitled jam 14 Oct", missing: 3, bounces: 0),
                summary(id: 2, "Lowlands", status: .finished),
            ],
            plugins: missingPlugins([("RC-20 Retro Color", "Night Bus Home")]),
            duplicates: duplicates(files: 318, folders: 3, bytesPerCopy: 13_000_000))

        #expect(report.cards.map(\.kind) == [
            .missingSamples, .readyToArchive, .missingPlugins, .duplicateSamples, .noBounceYet,
        ])
    }

    /// Principle 7: only missing samples and missing plugins are allowed to be loud.
    @Test func onlyTheTwoMissingCardsAreRed() {
        #expect(ProjectHealthCard.Kind.missingSamples.tone == .danger)
        #expect(ProjectHealthCard.Kind.missingPlugins.tone == .danger)
        #expect(ProjectHealthCard.Kind.readyToArchive.tone == .info)
        #expect(ProjectHealthCard.Kind.duplicateSamples.tone == .warning)
        #expect(ProjectHealthCard.Kind.noBounceYet.tone == .neutral)
    }

    /// Its folder is in the Bin and its samples are in the zip: nothing here is actionable.
    @Test func anArchivedProjectIsNotCountedByAnyCard() {
        let report = ProjectHealthBuilder.build(
            projects: [
                summary(id: 1, "Old Thing", status: .archived, archived: true, missing: 4, bounces: 0),
            ])

        #expect(report.isEmpty)
    }

    // MARK: - Counts and wording

    @Test func theMissingSamplesCardCountsFilesAndQuotesOne() throws {
        let report = ProjectHealthBuilder.build(
            projects: [summary(id: 7, "untitled jam 14 Oct", missing: 3)],
            missingSampleNames: [7: ["vox chop 2.wav", "pad.aif"]])

        let card = try #require(report.card(.missingSamples))
        #expect(card.count == 3)
        #expect(card.projectCount == 1)
        #expect(card.countText == "3")
        #expect(card.byteCount == nil)
        #expect(card.projects.map(\.id) == [7])
        #expect(card.detail == """
            untitled jam 14 Oct can't find 3 files (e.g. "vox chop 2.wav"). \
            Open the set in Live to locate them.
            """)
    }

    @Test func severalProjectsWithMissingSamplesAreSummedUp() throws {
        let report = ProjectHealthBuilder.build(
            projects: [
                summary(id: 1, "untitled jam 14 Oct", missing: 3),
                summary(id: 2, "Lowlands", missing: 4),
            ],
            missingSampleNames: [1: ["vox chop 2.wav"]])

        let card = try #require(report.card(.missingSamples))
        #expect(card.count == 7)
        #expect(card.projectCount == 2)
        #expect(card.detail == """
            2 projects can't find 7 files (e.g. "vox chop 2.wav"). \
            Open the sets in Live to locate them.
            """)
    }

    @Test func oneMissingFileReadsAsOneFile() throws {
        let report = ProjectHealthBuilder.build(
            projects: [summary(id: 1, "Lowlands", missing: 1)],
            missingSampleNames: [1: ["pad.aif"]])

        #expect(try #require(report.card(.missingSamples)).detail == """
            Lowlands can't find 1 file ("pad.aif"). Open the set in Live to locate it.
            """)
    }

    @Test func readyToArchiveCountsFinishedProjectsThatAreNotArchivedYet() throws {
        let report = ProjectHealthBuilder.build(
            projects: [
                summary(id: 1, "Lowlands", status: .finished),
                summary(id: 2, "Night Bus Home", status: .finished),
                summary(id: 3, "Done Already", status: .finished, archived: true),
                summary(id: 4, "Still Mixing", status: .mixing),
            ])

        let card = try #require(report.card(.readyToArchive))
        #expect(card.count == 2)
        #expect(card.projects.map(\.name) == ["Lowlands", "Night Bus Home"])
        #expect(card.detail == "2 finished projects haven't been collected and archived yet.")
    }

    @Test func missingPluginsNamesTwoAndCountsTheRest() throws {
        let report = ProjectHealthBuilder.build(
            projects: [],
            plugins: missingPlugins([
                ("RC-20 Retro Color", "Night Bus Home"),
                ("Ozone 9", "Lowlands"),
            ]))

        let card = try #require(report.card(.missingPlugins))
        #expect(card.count == 2)
        #expect(card.projects.map(\.name) == ["Night Bus Home", "Lowlands"])
        #expect(card.detail == """
            RC-20 Retro Color (Night Bus Home) and Ozone 9 (Lowlands) aren't installed on this Mac.
            """)

        let many = ProjectHealthBuilder.build(
            projects: [],
            plugins: missingPlugins([
                ("RC-20 Retro Color", "Night Bus Home"),
                ("Ozone 9", "Lowlands"),
                ("Serum 2", "Lowlands"),
                ("Valhalla", "Lowlands"),
            ]))
        #expect(try #require(many.card(.missingPlugins)).detail == """
            RC-20 Retro Color (Night Bus Home), Ozone 9 (Lowlands) and 2 others \
            aren't installed on this Mac.
            """)
    }

    /// DESIGN.md §4.7 prefers showing nothing to showing something wrong: without a plugin scan
    /// nothing is known to be missing.
    @Test func withoutAPluginScanThereIsNoMissingPluginsCard() {
        let report = ProjectHealthBuilder.build(projects: [summary(id: 1, "Lowlands")])

        #expect(report.card(.missingPlugins) == nil)
    }

    @Test func theDuplicatesCardCarriesBytesForTheViewToFormat() throws {
        let report = ProjectHealthBuilder.build(
            projects: [],
            duplicates: duplicates(files: 318, folders: 3, bytesPerCopy: 13_000_000))

        let card = try #require(report.card(.duplicateSamples))
        #expect(card.count == 318)
        #expect(card.byteCount == 8_268_000_000)
        // Nothing in ShelfCore turns that into "4.2 GB": the view owns the formatter.
        #expect(card.countText == nil)
        #expect(card.projectCount == 3)
        #expect(card.detail == "The same 318 files are copied across 3 project folders.")
    }

    @Test func aQuietDuplicateReportGetsNoCard() {
        var report = duplicates(files: 2, folders: 2, bytesPerCopy: 8 << 20)
        report.meetsCardThreshold = false

        #expect(ProjectHealthBuilder.build(projects: [], duplicates: report).card(.duplicateSamples) == nil)
    }

    @Test func noBounceYetCountsProjectsWithNoExportedAudio() throws {
        let report = ProjectHealthBuilder.build(
            projects: [
                summary(id: 1, "Lowlands", bounces: 0),
                summary(id: 2, "Night Bus Home", bounces: 2),
            ])

        let card = try #require(report.card(.noBounceYet))
        #expect(card.count == 1)
        #expect(card.projects.map(\.id) == [1])
        #expect(card.detail == "1 project has no exported audio, so it can't be previewed.")
    }

    // MARK: - From the database

    @Test func aSeededLibraryProducesAllFiveCards() async throws {
        try await withTempDatabase { database in
            let jamID = try await database.library.save(
                scan(
                    "untitled jam 14 Oct",
                    samples: [
                        .init(path: "/Splice/vox chop 2.wav", status: .missing),
                        .init(path: "/Splice/sub drop.wav", status: .missing),
                        .init(path: "/Splice/riser.wav", status: .missing),
                    ]))
            let nightBusID = try await database.library.save(
                scan(
                    "Night Bus Home",
                    samples: [
                        .init(
                            path: "/Music/Projects/Night Bus Home/Samples/Imported/break.wav",
                            status: .inProject,
                            originalSize: 8 << 20),
                    ],
                    bounces: ["mix v3.wav"]))
            try await database.library.save(
                scan(
                    "Lowlands",
                    samples: [
                        .init(
                            path: "/Music/Projects/Lowlands/Samples/Imported/break.wav",
                            status: .inProject,
                            originalSize: 8 << 20),
                    ],
                    bounces: ["bounce 1.wav"]))
            try await database.userData.setStatus(.finished, projectID: nightBusID)

            let reader = ProjectHealthReader(database: database)
            let report = try await reader.report(
                plugins: missingPlugins([("RC-20 Retro Color", "Night Bus Home")]),
                duplicateOptions: DuplicateSampleOptions(
                    minimumCopyBytes: 1 << 20,
                    minimumReclaimableBytes: 1 << 20))

            #expect(report.cards.map(\.kind) == ProjectHealthCard.Kind.allCases)
            #expect(report.card(.missingSamples)?.count == 3)
            #expect(report.card(.missingSamples)?.projects.map(\.id) == [jamID])
            #expect(report.card(.missingSamples)?.detail == """
                untitled jam 14 Oct can't find 3 files (e.g. "vox chop 2.wav"). \
                Open the set in Live to locate them.
                """)
            #expect(report.card(.readyToArchive)?.count == 1)
            #expect(report.card(.missingPlugins)?.count == 1)
            #expect(report.card(.duplicateSamples)?.count == 1)
            #expect(report.card(.duplicateSamples)?.byteCount == 8 << 20)
            #expect(report.card(.noBounceYet)?.count == 1)
            #expect(report.cards.filter { $0.byteCount != nil }.map(\.kind) == [.duplicateSamples])
        }
    }

    @Test func anEmptyDatabaseProducesNoCards() async throws {
        try await withTempDatabase { database in
            let report = try await ProjectHealthReader(database: database).report()

            #expect(report.isEmpty)
            let empty = report.allCards.filter(\.isEmpty)
            #expect(empty.count == 5)
        }
    }

    private struct Sample {
        var path: String
        var status: SampleRefRecord.Status
        var originalSize: Int64?

        init(path: String, status: SampleRefRecord.Status, originalSize: Int64? = nil) {
            self.path = path
            self.status = status
            self.originalSize = originalSize
        }
    }

    private func scan(_ name: String, samples: [Sample], bounces: [String] = []) -> ProjectScanInput {
        let folder = "/Music/Projects/\(name)"
        let setPath = "\(folder)/\(name).als"
        return ProjectScanInput(
            folderPath: folder,
            displayName: name,
            sets: [
                SetScanInput(
                    setFile: SetFileRecord(path: setPath),
                    samples: samples.map {
                        SampleRefRecord(
                            path: $0.path,
                            resolvedPath: $0.status == .missing ? nil : $0.path,
                            status: $0.status,
                            originalSize: $0.originalSize)
                    }),
            ],
            currentSetPath: setPath,
            bounces: bounces.map { BounceRecord(path: "\(folder)/\($0)") })
    }
}
