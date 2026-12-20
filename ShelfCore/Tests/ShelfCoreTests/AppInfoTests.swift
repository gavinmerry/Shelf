import Testing
@testable import ShelfCore

@Test func appNameIsDefinedOnce() {
    #expect(AppInfo.name == "Shelf")
}
