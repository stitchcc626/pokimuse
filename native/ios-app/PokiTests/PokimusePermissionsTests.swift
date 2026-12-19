import AVFoundation
import CoreLocation
import Photos
import PokiCore
import Speech
import UIKit
import UserNotifications
import XCTest
@testable import Poki

/// Settings › Permissions: the status mapping and the rows built from a snapshot. The live probe
/// is not exercised here; every framework status is fed to the mapping directly.
final class PokimusePermissionsTests: XCTestCase {
    // MARK: Access mapping

    func testNotificationAccessMapping() {
        XCTAssertEqual(PermissionsStatus.notifications(.notDetermined), .notRequested)
        XCTAssertEqual(PermissionsStatus.notifications(.denied), .denied)
        XCTAssertEqual(PermissionsStatus.notifications(.authorized), .authorized)
        XCTAssertEqual(PermissionsStatus.notifications(.provisional), .authorized)
        XCTAssertEqual(PermissionsStatus.notifications(.ephemeral), .authorized)
        XCTAssertNil(PermissionsStatus.notificationsNote(.authorized))
        XCTAssertNotNil(PermissionsStatus.notificationsNote(.provisional))
        XCTAssertNotNil(PermissionsStatus.notificationsNote(.ephemeral))
    }

    func testMicrophoneAccessMapping() {
        XCTAssertEqual(PermissionsStatus.microphone(.undetermined), .notRequested)
        XCTAssertEqual(PermissionsStatus.microphone(.denied), .denied)
        XCTAssertEqual(PermissionsStatus.microphone(.granted), .authorized)
    }

    func testSpeechAccessMapping() {
        XCTAssertEqual(PermissionsStatus.speech(.notDetermined), .notRequested)
        XCTAssertEqual(PermissionsStatus.speech(.denied), .denied)
        XCTAssertEqual(PermissionsStatus.speech(.restricted), .restricted)
        XCTAssertEqual(PermissionsStatus.speech(.authorized), .authorized)
    }

    func testCameraAccessMapping() {
        XCTAssertEqual(PermissionsStatus.camera(.notDetermined), .notRequested)
        XCTAssertEqual(PermissionsStatus.camera(.denied), .denied)
        XCTAssertEqual(PermissionsStatus.camera(.restricted), .restricted)
        XCTAssertEqual(PermissionsStatus.camera(.authorized), .authorized)
    }

    func testPhotosAccessMappingKeepsLimitedAccessVisible() {
        XCTAssertEqual(PermissionsStatus.photos(.notDetermined), .notRequested)
        XCTAssertEqual(PermissionsStatus.photos(.denied), .denied)
        XCTAssertEqual(PermissionsStatus.photos(.restricted), .restricted)
        XCTAssertEqual(PermissionsStatus.photos(.authorized), .authorized)
        XCTAssertEqual(PermissionsStatus.photos(.limited), .authorized)
        XCTAssertNotNil(PermissionsStatus.photosNote(.limited))
        XCTAssertNil(PermissionsStatus.photosNote(.authorized))
        XCTAssertNil(PermissionsStatus.photosNote(.denied))
    }

    func testLocationAccessMappingDistinguishesWhileUsingOnlyByNote() {
        XCTAssertEqual(PermissionsStatus.location(.notDetermined), .notRequested)
        XCTAssertEqual(PermissionsStatus.location(.denied), .denied)
        XCTAssertEqual(PermissionsStatus.location(.restricted), .restricted)
        XCTAssertEqual(PermissionsStatus.location(.authorizedWhenInUse), .authorized)
        XCTAssertEqual(PermissionsStatus.location(.authorizedAlways), .authorized)
        XCTAssertNotNil(PermissionsStatus.locationNote(.authorizedWhenInUse))
        XCTAssertNil(PermissionsStatus.locationNote(.authorizedAlways))
        XCTAssertNil(PermissionsStatus.locationNote(.notDetermined))
    }

    func testBackgroundRefreshAccessMapping() {
        XCTAssertEqual(PermissionsStatus.backgroundRefresh(.available), .authorized)
        XCTAssertEqual(PermissionsStatus.backgroundRefresh(.denied), .denied)
        XCTAssertEqual(PermissionsStatus.backgroundRefresh(.restricted), .restricted)
    }

    func testLocalNetworkInferenceUsesOnlyExistingSignals() {
        // A refused probe wins even when another signal says connected.
        XCTAssertEqual(PermissionsStatus.localNetwork(denied: true, connected: true), .denied)
        XCTAssertEqual(PermissionsStatus.localNetwork(denied: true, connected: false), .denied)
        XCTAssertEqual(PermissionsStatus.localNetwork(denied: false, connected: true), .authorized)
        // No refused probe and no working connection is not a claim of access.
        XCTAssertEqual(PermissionsStatus.localNetwork(denied: false, connected: false), .notRequested)
    }

    func testTheFourAccessWordsAreDistinctAndNonEmpty() {
        XCTAssertEqual(PermissionsAccess.allCases, [.authorized, .denied, .restricted, .notRequested])
        let words = PermissionsAccess.allCases.map(\.word)
        XCTAssertTrue(words.allSatisfy { !$0.isEmpty })
        XCTAssertEqual(Set(words).count, PermissionsAccess.allCases.count)
    }

    func testToneMatchesAccess() {
        XCTAssertEqual(PermissionsCatalog.tone(for: .authorized), .ok)
        XCTAssertEqual(PermissionsCatalog.tone(for: .denied), .blocked)
        XCTAssertEqual(PermissionsCatalog.tone(for: .restricted), .caution)
        XCTAssertEqual(PermissionsCatalog.tone(for: .notRequested), .neutral)
    }

    // MARK: Catalog

    func testCatalogListsEverySectionAndItemOnce() throws {
        let sections = PermissionsCatalog.sections(for: PermissionsSnapshot())
        XCTAssertEqual(sections.map(\.id), ["poki", "system", "network", "files"])
        let items = sections.flatMap(\.items)
        XCTAssertEqual(items.count, PermissionsItemID.allCases.count)
        XCTAssertEqual(Set(items.map(\.id)), Set(PermissionsItemID.allCases))
        for item in items {
            XCTAssertFalse(item.symbol.isEmpty)
            XCTAssertFalse(item.statusWord.isEmpty, "\(item.id) has no status word")
            XCTAssertFalse(item.detail.isEmpty, "\(item.id) has no detail")
            XCTAssertFalse(AppLocalization.text(item.title).isEmpty)
        }
    }

    func testSystemPermissionRowsAlwaysUseOneOfTheFourAccessWords() throws {
        let accessRows: [PermissionsItemID] = [
            .notifications, .microphone, .speechRecognition, .camera,
            .photosAdd, .photosLibrary, .localNetwork, .backgroundRefresh, .location,
        ]
        let snapshots: [PermissionsSnapshot] = [
            PermissionsSnapshot(),
            {
                var s = PermissionsSnapshot()
                s.notifications = .denied
                s.microphone = .denied
                s.speech = .restricted
                s.camera = .authorized
                s.photosAdd = .limited
                s.photosLibrary = .denied
                s.localNetworkDenied = true
                s.backgroundRefresh = .restricted
                s.location = .authorizedWhenInUse
                return s
            }(),
        ]
        for snapshot in snapshots {
            for id in accessRows {
                let row = try row(id, snapshot)
                let access = try XCTUnwrap(row.access, "\(id) is a system permission and needs an access state")
                XCTAssertEqual(row.statusWord, access.word, "\(id) shows a word other than its access state")
                XCTAssertEqual(row.tone, PermissionsCatalog.tone(for: access))
            }
        }
        // Poki's own modes and the explanation rows are not four-state permissions.
        for id in [PermissionsItemID.approvals, .automation, .screenHistory, .loopback, .relay, .filesSandbox] {
            XCTAssertNil(try row(id, PermissionsSnapshot()).access, "\(id) should not claim a system access state")
        }
    }

    func testApprovalsRowReportsTheCurrentModeAndOpensTheApprovalsPage() throws {
        var snapshot = PermissionsSnapshot()
        snapshot.approvalMode = .confirm
        snapshot.approvalLevel = .strict
        let row = try row(.approvals, snapshot)
        XCTAssertEqual(row.statusWord, ApprovalMode.confirm.title)
        XCTAssertEqual(row.tone, .mode)
        XCTAssertEqual(row.action, .appRoute(.approvals))
        XCTAssertTrue(row.detail.contains(ApprovalLevel.strict.title))

        snapshot.approvalMode = .off
        let off = try row(.approvals, snapshot)
        XCTAssertEqual(off.statusWord, ApprovalMode.off.title)
        XCTAssertEqual(off.tone, .caution)
    }

    func testAutomationRowStates() throws {
        var snapshot = PermissionsSnapshot()
        snapshot.setupReady = false
        snapshot.automationOn = true
        XCTAssertEqual(try row(.automation, snapshot).statusWord, AppLocalization.text(LocalizedStringResource("Finish Setup")))
        XCTAssertEqual(try row(.automation, snapshot).tone, .caution)

        snapshot.setupReady = true
        snapshot.automationOn = true
        snapshot.automationPaused = true
        XCTAssertEqual(try row(.automation, snapshot).statusWord, AppLocalization.text(LocalizedStringResource("Paused")))
        XCTAssertEqual(try row(.automation, snapshot).tone, .caution)

        snapshot.automationPaused = false
        XCTAssertEqual(try row(.automation, snapshot).statusWord, AppLocalization.text(LocalizedStringResource("On")))
        XCTAssertEqual(try row(.automation, snapshot).tone, .ok)

        snapshot.automationOn = false
        XCTAssertEqual(try row(.automation, snapshot).statusWord, AppLocalization.text(LocalizedStringResource("Off")))
        XCTAssertEqual(try row(.automation, snapshot).tone, .neutral)
        XCTAssertEqual(try row(.automation, snapshot).action, .appRoute(.connection))
    }

    func testScreenHistoryRowStates() throws {
        var snapshot = PermissionsSnapshot()
        snapshot.screenHistoryOn = false
        let off = try row(.screenHistory, snapshot)
        XCTAssertEqual(off.statusWord, AppLocalization.text(LocalizedStringResource("Off")))
        XCTAssertEqual(off.tone, .neutral)
        XCTAssertEqual(off.action, .appRoute(.screenHistorySettings))

        snapshot.screenHistoryOn = true
        let on = try row(.screenHistory, snapshot)
        XCTAssertEqual(on.statusWord, AppLocalization.text(LocalizedStringResource("On")))
        XCTAssertEqual(on.tone, .ok)
        let details = Set(try [PermissionsHistoryLock.locked, .unlocked, .unavailable, .deviceLocked].map { lock -> String in
            snapshot.screenHistoryLock = lock
            return try row(.screenHistory, snapshot).detail
        })
        XCTAssertEqual(details.count, 4, "each Screen History lock state should be described")
        XCTAssertFalse(details.contains(off.detail))
    }

    func testSystemPermissionRowsLinkToTheRightPlace() throws {
        let snapshot = PermissionsSnapshot()
        XCTAssertEqual(try row(.notifications, snapshot).action, .notificationSettings)
        XCTAssertEqual(try row(.microphone, snapshot).action, .systemSettings)
        XCTAssertEqual(try row(.speechRecognition, snapshot).action, .systemSettings)
        XCTAssertEqual(try row(.camera, snapshot).action, .systemSettings)
        XCTAssertEqual(try row(.photosAdd, snapshot).action, .systemSettings)
        XCTAssertEqual(try row(.photosLibrary, snapshot).action, .systemSettings)
        XCTAssertEqual(try row(.backgroundRefresh, snapshot).action, .systemSettings)
        XCTAssertEqual(try row(.localNetwork, snapshot).action, .appRoute(.mac))
        XCTAssertEqual(try row(.loopback, snapshot).action, .appRoute(.connection))
        XCTAssertEqual(try row(.relay, snapshot).action, .appRoute(.agents))
        XCTAssertEqual(try row(.filesSandbox, snapshot).action, .none)
    }

    func testLocalNetworkRowShowsInferredAccess() throws {
        var snapshot = PermissionsSnapshot()
        XCTAssertEqual(try row(.localNetwork, snapshot).access, .notRequested)
        snapshot.localNetworkConnected = true
        XCTAssertEqual(try row(.localNetwork, snapshot).access, .authorized)
        snapshot.localNetworkDenied = true
        XCTAssertEqual(try row(.localNetwork, snapshot).access, .denied)
        XCTAssertEqual(try row(.localNetwork, snapshot).tone, .blocked)
    }

    func testLocationRowOpensSetupUntilRequestedThenSystemSettings() throws {
        var snapshot = PermissionsSnapshot()
        snapshot.location = .notDetermined
        XCTAssertEqual(try row(.location, snapshot).action, .appRoute(.connection))
        XCTAssertEqual(try row(.location, snapshot).access, .notRequested)
        snapshot.location = .authorizedWhenInUse
        XCTAssertEqual(try row(.location, snapshot).action, .systemSettings)
        snapshot.location = .denied
        XCTAssertEqual(try row(.location, snapshot).action, .systemSettings)
        XCTAssertEqual(try row(.location, snapshot).access, .denied)
        snapshot.location = .authorizedAlways
        XCTAssertEqual(try row(.location, snapshot).access, .authorized)
    }

    func testRelayRowStates() throws {
        var snapshot = PermissionsSnapshot()
        snapshot.relay = .notSet
        XCTAssertEqual(try row(.relay, snapshot).statusWord, AppLocalization.text(LocalizedStringResource("Not Set")))
        snapshot.relay = .off
        XCTAssertEqual(try row(.relay, snapshot).statusWord, AppLocalization.text(LocalizedStringResource("Off")))
        snapshot.relay = .connecting
        XCTAssertEqual(try row(.relay, snapshot).statusWord, AppLocalization.text(LocalizedStringResource("Connecting")))
        snapshot.relay = .online
        XCTAssertEqual(try row(.relay, snapshot).statusWord, AppLocalization.text(LocalizedStringResource("Online")))
        XCTAssertEqual(try row(.relay, snapshot).tone, .ok)
        snapshot.relay = .offline
        XCTAssertEqual(try row(.relay, snapshot).statusWord, AppLocalization.text(LocalizedStringResource("Offline")))
        XCTAssertEqual(try row(.relay, snapshot).tone, .blocked)
    }

    func testLoopbackRowStates() throws {
        var snapshot = PermissionsSnapshot()
        snapshot.loopback = .working
        XCTAssertEqual(try row(.loopback, snapshot).statusWord, AppLocalization.text(LocalizedStringResource("On")))
        XCTAssertEqual(try row(.loopback, snapshot).tone, .ok)
        snapshot.loopback = .checking
        XCTAssertEqual(try row(.loopback, snapshot).statusWord, AppLocalization.text(LocalizedStringResource("Checking…")))
        snapshot.loopback = .noAnswer
        XCTAssertEqual(try row(.loopback, snapshot).statusWord, AppLocalization.text(LocalizedStringResource("No Answer")))
        XCTAssertEqual(try row(.loopback, snapshot).tone, .blocked)
        snapshot.loopback = .off
        XCTAssertEqual(try row(.loopback, snapshot).statusWord, AppLocalization.text(LocalizedStringResource("Off")))
        XCTAssertEqual(try row(.loopback, snapshot).tone, .neutral)
    }

    func testPhotosRowsShowTheLimitedNoteOnlyWhenLimited() throws {
        var snapshot = PermissionsSnapshot()
        snapshot.photosAdd = .authorized
        let authorizedDetail = try row(.photosAdd, snapshot).detail
        snapshot.photosAdd = .limited
        let limited = try row(.photosAdd, snapshot)
        XCTAssertEqual(limited.access, .authorized)
        XCTAssertEqual(limited.statusWord, PermissionsAccess.authorized.word)
        XCTAssertNotEqual(limited.detail, authorizedDetail)
        XCTAssertTrue(limited.detail.hasPrefix(authorizedDetail))
    }

    // MARK: Helpers

    private func row(_ id: PermissionsItemID, _ snapshot: PermissionsSnapshot) throws -> PermissionItem {
        let items = PermissionsCatalog.sections(for: snapshot).flatMap(\.items)
        return try XCTUnwrap(items.first { $0.id == id }, "no row for \(id)")
    }
}
