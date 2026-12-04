import XCTest
@testable import MacCoreCleaner

/// Launching the app must not read privacy-protected folders, because macOS answers
/// each first read with a permission prompt the user did not ask for.
final class LaunchPrivacyTests: XCTestCase {
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func increment() { lock.lock(); count += 1; lock.unlock() }
        var value: Int { lock.lock(); defer { lock.unlock() }; return count }
    }

    private static let node = SpaceNode(url: URL(fileURLWithPath: "/fixture/Library"), bytes: 1_000, isDirectory: true)

    @MainActor
    func testHomePreviewWaitsForTheUserWithoutFullDiskAccess() async {
        let measured = Counter()
        let vm = DashboardViewModel(measureHome: { measured.increment(); return [Self.node] }, hasFullDiskAccess: { false })

        // Launch, refresh and quick scan all take the automatic path.
        await vm.refreshSpacePreview()
        XCTAssertEqual(measured.value, 0)
        XCTAssertTrue(vm.spaceNodes.isEmpty)
        XCTAssertFalse(vm.spaceMeasured)

        // The button on the card is the user asking for it.
        await vm.measureSpace()
        XCTAssertEqual(measured.value, 1)
        XCTAssertEqual(vm.spaceNodes, [Self.node])
        XCTAssertTrue(vm.spaceMeasured)
        XCTAssertFalse(vm.isMeasuringSpace)

        // Once they have asked, later refreshes keep the preview current.
        await vm.refreshSpacePreview()
        XCTAssertEqual(measured.value, 2)
    }

    @MainActor
    func testHomePreviewLoadsOnItsOwnWithFullDiskAccess() async {
        let measured = Counter()
        let vm = DashboardViewModel(measureHome: { measured.increment(); return [Self.node] }, hasFullDiskAccess: { true })
        await vm.refreshSpacePreview()
        XCTAssertEqual(measured.value, 1)
        XCTAssertEqual(vm.spaceNodes, [Self.node])
    }
}
