import XCTest
import PokiCore
@testable import Poki

final class QuickRequestFallbackTests: XCTestCase {
    private let notes = "com.apple.mobilenotes"
    private let other = "com.apple.Maps"

    private func answer(
        readApp: String? = nil,
        observedBundleID: String? = nil,
        isError: Bool = false,
        waitingForOwner: Bool = false,
        automationAuthorizationDeclined: Bool = false,
        manualUnlockRequired: Bool = false
    ) -> PokiCore.ToolAnswer {
        PokiCore.ToolAnswer(
            text: "app: Notes",
            jpeg: nil,
            isError: isError,
            waitingForOwner: waitingForOwner,
            automationAuthorizationDeclined: automationAuthorizationDeclined,
            manualUnlockRequired: manualUnlockRequired,
            readApp: readApp,
            observedBundleID: observedBundleID
        )
    }

    func testVerifiedAcceptsMatchingReadApp() {
        XCTAssertTrue(QuickRequest.verified(notes, after: answer(readApp: notes)))
    }

    func testVerifiedAcceptsObservedBundleWhenTreeWasNotRead() {
        XCTAssertTrue(QuickRequest.verified(notes, after: answer(readApp: nil, observedBundleID: notes)))
    }

    func testVerifiedAcceptsMatchingReadAppEvenWhenObservedDiffers() {
        XCTAssertTrue(QuickRequest.verified(notes, after: answer(readApp: notes, observedBundleID: other)))
    }

    func testVerifiedRejectsObservedBundleWhenReadAppDiffers() {
        XCTAssertFalse(QuickRequest.verified(notes, after: answer(readApp: other, observedBundleID: notes)))
    }

    func testVerifiedRejectsMissingOrDifferentBundles() {
        XCTAssertFalse(QuickRequest.verified(notes, after: answer()))
        XCTAssertFalse(QuickRequest.verified(notes, after: answer(observedBundleID: other)))
        XCTAssertFalse(QuickRequest.verified(notes, after: answer(readApp: other)))
        XCTAssertFalse(QuickRequest.verified(notes, after: answer(readApp: other, observedBundleID: other)))
        XCTAssertFalse(QuickRequest.verified(other, after: answer(readApp: notes)))
        XCTAssertFalse(QuickRequest.verified(other, after: answer(observedBundleID: notes)))
    }

    func testVerifiedRejectsFailureFlagsEvenWhenBundleMatches() {
        XCTAssertFalse(QuickRequest.verified(notes, after: answer(readApp: notes, observedBundleID: notes, isError: true)))
        XCTAssertFalse(QuickRequest.verified(notes, after: answer(readApp: notes, observedBundleID: notes, waitingForOwner: true)))
        XCTAssertFalse(QuickRequest.verified(notes, after: answer(readApp: notes, observedBundleID: notes, automationAuthorizationDeclined: true)))
        XCTAssertFalse(QuickRequest.verified(notes, after: answer(readApp: notes, observedBundleID: notes, manualUnlockRequired: true)))
        XCTAssertFalse(QuickRequest.verified(notes, after: answer(observedBundleID: notes, isError: true)))
        XCTAssertFalse(QuickRequest.verified(notes, after: answer(observedBundleID: notes, waitingForOwner: true)))
        XCTAssertFalse(QuickRequest.verified(notes, after: answer(observedBundleID: notes, automationAuthorizationDeclined: true)))
        XCTAssertFalse(QuickRequest.verified(notes, after: answer(observedBundleID: notes, manualUnlockRequired: true)))
    }

    func testToolAnswerDefaultsObservedBundleToNil() {
        let legacy = PokiCore.ToolAnswer(text: "ok", jpeg: nil, isError: false)
        XCTAssertNil(legacy.observedBundleID)
    }

    func testMatchOpenKnownAppByName() {
        XCTAssertEqual(QuickRequest.match("open Calculator"), .open("com.apple.calculator"))
        XCTAssertEqual(QuickRequest.match("打开计算器"), .open("com.apple.calculator"))
        XCTAssertNil(QuickRequest.match("open "))
    }

    func testMatchVersionQuestion() {
        XCTAssertEqual(QuickRequest.match("what is my iOS version?"), .version)
        XCTAssertEqual(QuickRequest.match("我的iOS版本是多少"), .version)
    }
}
