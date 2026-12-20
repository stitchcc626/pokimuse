import XCTest
@testable import Poki

/// External Connections and the Permissions page no longer offer a relay.
final class R1bRelayUITests: XCTestCase {
    func testNetworkSectionHasNoRelayRow() throws {
        let network = try XCTUnwrap(PermissionsCatalog.sections(for: PermissionsSnapshot()).first { $0.id == "network" })
        XCTAssertEqual(network.items.map(\.id), [.localNetwork, .loopback])
        XCTAssertFalse(network.items.contains { AppLocalization.text($0.title) == "Relay" })
    }

    func testEveryPermissionsItemIDIsInTheCatalog() {
        let items = PermissionsCatalog.sections(for: PermissionsSnapshot()).flatMap(\.items)
        XCTAssertEqual(Set(items.map(\.id)), Set(PermissionsItemID.allCases))
    }
}
