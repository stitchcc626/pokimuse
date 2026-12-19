import XCTest
@testable import Poki

/// Profile parsing for the retained self-signer runtime.
final class SigningProfileTests: XCTestCase {
    private let created = Date(timeIntervalSince1970: 1_795_000_000)

    func testSevenDayProfileIsFree() {
        let profile: [String: Any] = ["CreationDate": created, "ExpirationDate": created.addingTimeInterval(7 * 86_400)]
        XCTAssertTrue(SelfSigner.profileIsFree(profile))
    }

    func testYearLongProfileIsPaid() {
        let profile: [String: Any] = ["CreationDate": created, "ExpirationDate": created.addingTimeInterval(365 * 86_400)]
        XCTAssertFalse(SelfSigner.profileIsFree(profile))
    }

    func testEnterpriseAndIncompleteProfilesAreNotFree() {
        let enterprise: [String: Any] = ["CreationDate": created, "ExpirationDate": created.addingTimeInterval(86_400), "ProvisionsAllDevices": true]
        XCTAssertFalse(SelfSigner.profileIsFree(enterprise))
        XCTAssertFalse(SelfSigner.profileIsFree(["ExpirationDate": created]))
    }

    func testProfilePlistReadsInsideTheEnvelope() throws {
        let plist = try PropertyListSerialization.data(fromPropertyList: ["CreationDate": created, "ExpirationDate": created.addingTimeInterval(6 * 86_400)],
                                                       format: .xml, options: 0)
        let envelope = Data([0x30, 0x82, 0x01, 0x00]) + plist + Data([0xA0, 0x00])
        let profile = try XCTUnwrap(SelfSigner.profilePlist(envelope))
        XCTAssertTrue(SelfSigner.profileIsFree(profile))
    }

    func testInstalledProfileReusesTheSameFileUntilItsPathOrModificationDateChanges() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }
        let first = directory.appendingPathComponent("first.mobileprovision")
        let second = directory.appendingPathComponent("second.mobileprovision")
        func write(_ value: String, to url: URL, modified: Date) throws {
            let data = try PropertyListSerialization.data(fromPropertyList: ["Name": value], format: .xml, options: 0)
            try data.write(to: url)
            try files.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        }

        try write("First", to: first, modified: created)
        XCTAssertEqual(SelfSigner.installedProfile(at: first)?["Name"] as? String, "First")
        try write("Renewed", to: first, modified: created)
        XCTAssertEqual(SelfSigner.installedProfile(at: first)?["Name"] as? String, "First")
        let later = created.addingTimeInterval(60)
        try files.setAttributes([.modificationDate: later], ofItemAtPath: first.path)
        XCTAssertEqual(SelfSigner.installedProfile(at: first)?["Name"] as? String, "Renewed")
        try write("Second", to: second, modified: later)
        XCTAssertEqual(SelfSigner.installedProfile(at: second)?["Name"] as? String, "Second")
    }
}
