import Foundation
import Testing
@testable import ShelfCore

/// The real library contains `SampleRef/FileRef` elements with no path and no relative path —
/// empty sample slots. Reporting those as missing files is a false positive, which the Phase 1
/// acceptance bar in DESIGN.md 10 rules out.
@Suite("Empty sample slots are not missing samples")
struct ALSEmptySampleSlotTests {
    private func resolver() -> ALSSampleResolver {
        ALSSampleResolver(
            roots: ALSSampleRoots(
                projectFolder: URL(fileURLWithPath: "/project"),
                userLibrary: URL(fileURLWithPath: "/userlibrary")),
            fileExistence: NeverExists())
    }

    @Test("A reference with no path at all is unspecified, not missing")
    func emptyReferenceIsUnspecified() {
        let empty = ALSSampleRef(relativePathType: 3, relativePath: "", path: "")
        let resolution = resolver().resolve([empty])

        #expect(resolution.samples.count == 1)
        #expect(resolution.samples[0].location == .unspecified)
        #expect(resolution.samples[0].isMissing == false)
        #expect(resolution.missingCount == 0)
    }

    @Test("A nil-path, nil-relative-path reference is also unspecified")
    func nilReferenceIsUnspecified() {
        let empty = ALSSampleRef(relativePathType: 6, relativePath: nil, path: nil)
        #expect(resolver().resolve([empty]).missingCount == 0)
    }

    @Test("A reference that names a file which is absent is still missing")
    func namedButAbsentIsStillMissing() {
        let named = ALSSampleRef(
            relativePathType: 6,
            relativePath: "Samples/Splice/gone.wav",
            path: "/elsewhere/gone.wav")
        let resolution = resolver().resolve([named])

        #expect(resolution.missingCount == 1)
        #expect(resolution.samples[0].location == .missing)
    }

    @Test("Empty slots do not dilute a real missing-sample warning")
    func emptySlotsDoNotMaskRealMissingFiles() {
        let refs = [
            ALSSampleRef(relativePathType: 3, relativePath: "", path: ""),
            ALSSampleRef(relativePathType: 6, relativePath: "Samples/Splice/a.wav", path: "/x/a.wav"),
            ALSSampleRef(relativePathType: 1, relativePath: nil, path: nil),
        ]
        let resolution = resolver().resolve(refs)

        #expect(resolution.missingCount == 1)
        #expect(resolution.samples(in: .unspecified).count == 2)
    }
}

private struct NeverExists: FileExistenceChecking {
    func fileExists(atPath path: String) -> Bool { false }
}
