import XCTest
@testable import Poki

/// Update centre logic: release parsing (Gitee + GitHub shapes), version comparison,
/// Gitee -> GitHub fallback with typed failures, asset selection, build manifest parsing,
/// verification (length + SHA-256), resume policy, URL allowlist, notes and history file naming.
final class PokimuseUpdatesTests: XCTestCase {
    private let giteeURL = PokimuseReleaseFetchDefaults.giteeReleasesURL
    private let githubURL = PokimuseReleaseFetchDefaults.githubReleasesURL
    private let atomgitURL = PokimuseReleaseFetchDefaults.atomgitReleasesURL

    private var giteeFeed: PokimuseReleaseFeed { PokimuseReleaseFeed(source: .gitee, url: giteeURL) }
    private var githubFeed: PokimuseReleaseFeed { PokimuseReleaseFeed(source: .github, url: githubURL) }

    // MARK: Fixtures

    private static let giteeJSON = #"""
    [
      {
        "tag_name": "app-0.1.0-alpha",
        "name": "PokiMuse 0.1.0-alpha",
        "body": "## 更新内容\n- 新增更新中心\n- 支持断点续传\n\n> 提示：安装需重签\n",
        "created_at": "2026-12-18T10:00:00+08:00",
        "published_at": "2026-12-18T10:05:00+08:00",
        "prerelease": true,
        "html_url": "https://gitee.com/stitchxin/pokimuse/releases/tag/app-0.1.0-alpha",
        "assets": [
          {"name": "BUILD-INFO.json", "browser_download_url": "https://gitee.com/stitchxin/pokimuse/releases/download/app-0.1.0-alpha/BUILD-INFO.json", "size": 420},
          {"name": "PokiMuse-0.1.0-alpha-source.ipa", "browser_download_url": "https://gitee.com/stitchxin/pokimuse/releases/download/app-0.1.0-alpha/source.ipa", "size": 10},
          {"name": "PokiMuse-0.1.0-alpha.ipa", "browser_download_url": "https://gitee.com/stitchxin/pokimuse/releases/download/app-0.1.0-alpha/PokiMuse-0.1.0-alpha.ipa", "size": 52000000, "digest": "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"},
          {"name": "notes.txt", "browser_download_url": "https://gitee.com/stitchxin/pokimuse/releases/download/app-0.1.0-alpha/notes.txt"}
        ]
      },
      {"tag_name": "app-0.0.1-beta", "name": "", "body": "", "assets": []},
      {"tag_name": "draft-tag", "draft": true, "assets": []}
    ]
    """#

    private static let githubJSON = #"""
    [
      {
        "tag_name": "v0.1.0-alpha",
        "name": "PokiMuse 0.1.0-alpha",
        "body": "更新内容",
        "published_at": "2026-12-18T02:05:00Z",
        "prerelease": true,
        "assets": [
          {"name": "PokiMuse-0.1.0-alpha.ipa", "browser_download_url": "https://github.com/stitchcc626/pokimuse/releases/download/v0.1.0-alpha/PokiMuse-0.1.0-alpha.ipa", "size": 123, "digest": "sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"},
          {"name": "BUILD-INFO.json", "browser_download_url": "https://github.com/stitchcc626/pokimuse/releases/download/v0.1.0-alpha/BUILD-INFO.json", "size": 420}
        ]
      }
    ]
    """#

    private static let buildInfoJSON = #"""
    {"name":"PokiMuse","version":"0.1.0-alpha","build":"7","bundle_id":"io.github.stitchcc626.pokimuse","display_name":"PokiMuse","minimum_os":"18.0","arch":"arm64","signed":false,"ipa":"PokiMuse-0.1.0-alpha.ipa","size_bytes":52000000,"sha256":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","launcher":"real","codex_voice":"fallback","built_at":"2026-12-18T02:00:00+00:00"}
    """#

    private func giteeReleases() throws -> [PokimuseRelease] {
        try PokimuseReleaseParser.parse(Data(Self.giteeJSON.utf8), source: .gitee)
    }

    private func makeTemporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("PokiMuseUpdatesTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    // MARK: Release parsing

    func testParsesGiteeReleaseList() throws {
        let releases = try giteeReleases()
        XCTAssertEqual(releases.count, 2, "Draft releases are skipped")
        let newest = try XCTUnwrap(releases.first)
        XCTAssertEqual(newest.tag, "app-0.1.0-alpha")
        XCTAssertEqual(newest.name, "PokiMuse 0.1.0-alpha")
        XCTAssertEqual(newest.displayVersion, "0.1.0-alpha")
        XCTAssertEqual(newest.source, .gitee)
        XCTAssertTrue(newest.isPrerelease)
        XCTAssertTrue(newest.body.contains("更新中心"))
        XCTAssertNotNil(newest.publishedAt)
        XCTAssertEqual(newest.htmlURL?.absoluteString, "https://gitee.com/stitchxin/pokimuse/releases/tag/app-0.1.0-alpha")
        XCTAssertEqual(newest.assets.count, 4)
        XCTAssertEqual(newest.assets.first?.name, "BUILD-INFO.json")
        XCTAssertEqual(newest.assets.first?.size, 420)
        XCTAssertEqual(newest.noteBlocks.first, .heading(level: 2, text: "更新内容"))
        XCTAssertTrue(newest.noteBlocks.contains(.bullet("新增更新中心")))
        XCTAssertTrue(newest.noteBlocks.contains(.bullet("支持断点续传")))
        XCTAssertTrue(newest.noteBlocks.contains(.quote("提示：安装需重签")))
        // Releases are ordered newest first even if the API returns them in another order.
        XCTAssertEqual(releases.map(\.tag), ["app-0.1.0-alpha", "app-0.0.1-beta"])
    }

    func testParsesGitHubReleaseListWithDigest() throws {
        let releases = try PokimuseReleaseParser.parse(Data(Self.githubJSON.utf8), source: .github)
        let release = try XCTUnwrap(releases.first)
        XCTAssertEqual(release.tag, "v0.1.0-alpha")
        XCTAssertEqual(release.source, .github)
        XCTAssertEqual(release.version?.description, "0.1.0-alpha")
        XCTAssertNotNil(release.publishedAt)
        let ipa = try XCTUnwrap(release.ipaAsset)
        XCTAssertEqual(ipa.name, "PokiMuse-0.1.0-alpha.ipa")
        XCTAssertEqual(ipa.digest, "sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc")
        XCTAssertEqual(ipa.size, 123)
        XCTAssertEqual(release.buildInfoAsset?.name, "BUILD-INFO.json")
        let digest = try XCTUnwrap(PokimuseDownloadExpectation.normalizedSHA256(ipa.digest))
        XCTAssertEqual(digest.count, 64)
        XCTAssertEqual(digest, String(repeating: "c", count: 64))
    }

    func testRelativeAssetURLIsResolvedAgainstGitee() throws {
        let json = #"{"tag_name":"v0.2.0","assets":[{"name":"PokiMuse-0.2.0.ipa","browser_download_url":"/stitchxin/pokimuse/releases/download/v0.2.0/PokiMuse-0.2.0.ipa"}]}"#
        let release = try XCTUnwrap(try PokimuseReleaseParser.parse(Data(json.utf8), source: .gitee).first)
        XCTAssertEqual(release.ipaAsset?.downloadURL.absoluteString,
                       "https://gitee.com/stitchxin/pokimuse/releases/download/v0.2.0/PokiMuse-0.2.0.ipa")
    }

    func testInvalidJSONAndUnexpectedShapeThrow() {
        XCTAssertThrowsError(try PokimuseReleaseParser.parse(Data("<html>oops".utf8), source: .gitee)) { error in
            XCTAssertEqual(error as? PokimuseReleaseParseError, .invalidJSON)
        }
        XCTAssertThrowsError(try PokimuseReleaseParser.parse(Data(#"{"message":"Not Found"}"#.utf8), source: .gitee)) { error in
            XCTAssertEqual(error as? PokimuseReleaseParseError, .unexpectedShape)
        }
    }

    func testParsesBuildInfoManifest() throws {
        let info = try XCTUnwrap(PokimuseBuildInfo.parse(Data(Self.buildInfoJSON.utf8)))
        XCTAssertEqual(info.name, "PokiMuse")
        XCTAssertEqual(info.version, "0.1.0-alpha")
        XCTAssertEqual(info.build, "7")
        XCTAssertEqual(info.bundleID, "io.github.stitchcc626.pokimuse")
        XCTAssertEqual(info.displayName, "PokiMuse")
        XCTAssertEqual(info.minimumOS, "18.0")
        XCTAssertEqual(info.arch, "arm64")
        XCTAssertEqual(info.signed, false)
        XCTAssertEqual(info.ipa, "PokiMuse-0.1.0-alpha.ipa")
        XCTAssertEqual(info.sizeBytes, 52_000_000)
        XCTAssertEqual(info.sha256, String(repeating: "b", count: 64))
        XCTAssertEqual(info.launcher, "real")
        XCTAssertEqual(info.codexVoice, "fallback")
        XCTAssertEqual(info.builtAt, "2026-12-18T02:00:00+00:00")
        XCTAssertNil(PokimuseBuildInfo.parse(Data("[]".utf8)))
    }

    // MARK: Version comparison

    func testVersionParsingAndOrdering() throws {
        let alpha = try XCTUnwrap(PokimuseVersion(parsing: "app-0.1.0-alpha"))
        XCTAssertEqual(alpha.description, "0.1.0-alpha")
        XCTAssertEqual(try XCTUnwrap(PokimuseVersion(parsing: "v0.1.0-alpha.10")).description, "0.1.0-alpha.10")
        XCTAssertEqual(try XCTUnwrap(PokimuseVersion(parsing: "ios-alpha-0.1.0")).description, "0.1.0")
        XCTAssertNil(PokimuseVersion(parsing: "nightly"))
        XCTAssertNil(PokimuseVersion(parsing: ""))

        let alpha2 = try XCTUnwrap(PokimuseVersion(parsing: "0.1.0-alpha.2"))
        let alpha10 = try XCTUnwrap(PokimuseVersion(parsing: "0.1.0-alpha.10"))
        let beta = try XCTUnwrap(PokimuseVersion(parsing: "0.1.0-beta"))
        let stable = try XCTUnwrap(PokimuseVersion(parsing: "0.1.0"))
        let nextPatch = try XCTUnwrap(PokimuseVersion(parsing: "0.1.1"))
        XCTAssertLessThan(alpha, alpha2)
        XCTAssertLessThan(alpha2, alpha10, "Numeric prerelease identifiers compare numerically")
        XCTAssertLessThan(alpha10, beta)
        XCTAssertLessThan(beta, stable, "A release outranks its prereleases")
        XCTAssertLessThan(stable, nextPatch)
        XCTAssertGreaterThan(alpha, try XCTUnwrap(PokimuseVersion(parsing: "0.0.1")))
        XCTAssertEqual(try XCTUnwrap(PokimuseVersion(parsing: "1.2.3+build.9")), try XCTUnwrap(PokimuseVersion(parsing: "1.2.3")))
    }

    func testVersionRelationAgainstInstalled() throws {
        let releases = try giteeReleases()
        let release = try XCTUnwrap(releases.first)
        XCTAssertEqual(PokimuseVersionCompare.relation(installedVersion: "0.0.1", installedBuild: "1", release: release), .updateAvailable)
        XCTAssertEqual(PokimuseVersionCompare.relation(installedVersion: "0.1.0-alpha", installedBuild: "7", release: release), .upToDate)
        XCTAssertEqual(PokimuseVersionCompare.relation(installedVersion: "0.1.0-alpha", installedBuild: "7", release: release, releaseBuild: "8"), .updateAvailable)
        XCTAssertEqual(PokimuseVersionCompare.relation(installedVersion: "0.1.0-alpha", installedBuild: "9", release: release, releaseBuild: "8"), .installedNewer)
        XCTAssertEqual(PokimuseVersionCompare.relation(installedVersion: "0.1.0", installedBuild: "1", release: release), .installedNewer)
        XCTAssertEqual(PokimuseVersionCompare.relation(installedVersion: "0.2.0", installedBuild: "1", release: release), .installedNewer)
        XCTAssertEqual(PokimuseVersionCompare.relation(installedVersion: "dev", installedBuild: "1", release: release), .unknown)
        XCTAssertEqual(PokimuseVersionCompare.relation(installedVersion: "0.0.1", installedBuild: "1", release: nil), .noRelease)
    }

    // MARK: Asset selection

    func testAssetSelectionPrefersRealIPAAndFindsBuildInfo() throws {
        let release = try XCTUnwrap(try giteeReleases().first)
        XCTAssertEqual(release.ipaAsset?.name, "PokiMuse-0.1.0-alpha.ipa", "The source IPA never wins over the real one")
        XCTAssertEqual(release.buildInfoAsset?.name, "BUILD-INFO.json")

        let onlySource = PokimuseRelease(tag: "v1.0.0", name: "", body: "", publishedAt: nil, assets: [
            PokimuseReleaseAsset(name: "PokiMuse-1.0.0-source.ipa", downloadURL: URL(string: "https://gitee.com/source.ipa")!, size: nil, contentType: nil, digest: nil)
        ], source: .gitee, isPrerelease: false, htmlURL: nil)
        XCTAssertEqual(PokimuseAssetSelector.ipa(in: onlySource)?.name, "PokiMuse-1.0.0-source.ipa", "A lone IPA is still selected")

        let uppercase = PokimuseRelease(tag: "v1.0.0", name: "", body: "", publishedAt: nil, assets: [
            makeAsset(name: "PokiMuse-1.0.0.IPA", url: "https://gitee.com/a.IPA"),
            makeAsset(name: "PokiMuse-1.0.0.zip", url: "https://gitee.com/a.zip")
        ], source: .gitee, isPrerelease: false, htmlURL: nil)
        XCTAssertEqual(PokimuseAssetSelector.ipa(in: uppercase)?.name, "PokiMuse-1.0.0.IPA", ".IPA extension is recognized case-insensitively")

        let noIPA = PokimuseRelease(tag: "v1.0.0", name: "", body: "", publishedAt: nil, assets: [
            makeAsset(name: "BUILD-INFO.json", url: "https://gitee.com/BUILD-INFO.json"),
            makeAsset(name: "notes.txt", url: "https://gitee.com/notes.txt")
        ], source: .gitee, isPrerelease: false, htmlURL: nil)
        XCTAssertNil(PokimuseAssetSelector.ipa(in: noIPA))

        let variant = PokimuseRelease(tag: "v1.0.0", name: "", body: "", publishedAt: nil, assets: [
            makeAsset(name: "BUILD-INFO-1.0.0.json", url: "https://gitee.com/BUILD-INFO-1.0.0.json")
        ], source: .gitee, isPrerelease: false, htmlURL: nil)
        XCTAssertEqual(PokimuseAssetSelector.buildInfo(in: variant)?.name, "BUILD-INFO-1.0.0.json")
    }

    // MARK: Verification

    func testSHA256KnownVectorsAndFileDigest() throws {
        XCTAssertEqual(PokimuseSHA256.hexDigest(of: Data()), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(PokimuseSHA256.hexDigest(of: Data("abc".utf8)), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        let vector = Data("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8)
        XCTAssertEqual(PokimuseSHA256.hexDigest(of: vector), "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
        let directory = try makeTemporaryDirectory()
        let file = directory.appendingPathComponent("payload.bin")
        let data = Data((0..<100_000).map { UInt8($0 % 251) })
        try data.write(to: file)
        XCTAssertEqual(try PokimuseSHA256.hexDigest(ofFileAt: file), PokimuseSHA256.hexDigest(of: data))
    }

    func testVerificationEnforcesLengthAndDigest() throws {
        let directory = try makeTemporaryDirectory()
        let file = directory.appendingPathComponent("abc.bin")
        try Data("abc".utf8).write(to: file)
        let good = PokimuseDownloadExpectation(byteCounts: [3], sha256Digests: ["ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"])
        XCTAssertEqual(try PokimuseFileVerifier.verify(fileURL: file, expecting: good),
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertThrowsError(try PokimuseFileVerifier.verify(fileURL: file, expecting: .init(byteCounts: [4], sha256Digests: ["ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"]))) { error in
            XCTAssertEqual(error as? PokimuseVerificationError, .sizeMismatch(expected: 4, actual: 3))
        }
        XCTAssertThrowsError(try PokimuseFileVerifier.verify(fileURL: file, expecting: .init(byteCounts: [], sha256Digests: [String(repeating: "0", count: 64)]))) { error in
            guard case .sha256Mismatch = error as? PokimuseVerificationError else { return XCTFail("expected sha mismatch, got \(error)") }
        }
        XCTAssertNil(PokimuseDownloadExpectation.normalizedSHA256("not-a-digest"), "Malformed digests are ignored when building an expectation")
        XCTAssertEqual(PokimuseDownloadExpectation.normalizedSHA256("SHA256:" + String(repeating: "A", count: 64)), String(repeating: "a", count: 64))

        // Empty expectation and size-only expectation are rejected: a size alone is not integrity.
        XCTAssertThrowsError(try PokimuseFileVerifier.verify(fileURL: file, expecting: .none)) { error in
            XCTAssertEqual(error as? PokimuseVerificationError, .missingSHA256)
        }
        XCTAssertThrowsError(try PokimuseFileVerifier.verify(fileURL: file, expecting: .init(byteCounts: [3], sha256Digests: []))) { error in
            XCTAssertEqual(error as? PokimuseVerificationError, .missingSHA256)
        }
        XCTAssertFalse(PokimuseDownloadExpectation.none.hasSHA256)
        XCTAssertFalse(PokimuseDownloadExpectation(byteCounts: [3], sha256Digests: []).hasSHA256)

        // Both the asset and the BUILD-INFO digest/size are enforced when they come from the same release.
        let release = try XCTUnwrap(try giteeReleases().first)
        let asset = try XCTUnwrap(release.ipaAsset)
        let info = try XCTUnwrap(PokimuseBuildInfo.parse(Data(Self.buildInfoJSON.utf8)))
        let expectation = PokimuseDownloadExpectation.make(asset: asset, buildInfo: info)
        XCTAssertEqual(expectation.byteCounts, [52_000_000])
        XCTAssertEqual(expectation.sha256Digests.count, 2)
    }

    func testResumePolicyRejectsChangedValidatorsLengthOrMissingRange() {
        let saved = PokimuseResumeRecord(assetURL: "https://gitee.com/a.ipa", fileName: "a.ipa", etag: "\"abc\"",
                                        lastModified: "Wed, 01 Jan 2026 00:00:00 GMT", totalBytes: 100,
                                        bytesReceived: 40, savedAt: Date())
        let ok = PokimuseProbeResult(statusCode: 200, etag: "abc", lastModified: "Wed, 01 Jan 2026 00:00:00 GMT", totalBytes: 100, supportsRange: true)
        XCTAssertTrue(PokimuseResumePolicy.canResume(saved: saved, probe: ok))
        XCTAssertFalse(PokimuseResumePolicy.canResume(saved: saved, probe: .init(statusCode: 200, etag: "changed", lastModified: ok.lastModified, totalBytes: 100, supportsRange: true)))
        XCTAssertFalse(PokimuseResumePolicy.canResume(saved: saved, probe: .init(statusCode: 200, etag: "abc", lastModified: "Thu, 02 Jan 2026 00:00:00 GMT", totalBytes: 100, supportsRange: true)))
        XCTAssertFalse(PokimuseResumePolicy.canResume(saved: saved, probe: .init(statusCode: 200, etag: "abc", lastModified: ok.lastModified, totalBytes: 200, supportsRange: true)))
        XCTAssertFalse(PokimuseResumePolicy.canResume(saved: saved, probe: .init(statusCode: 200, etag: "abc", lastModified: ok.lastModified, totalBytes: 100, supportsRange: false)))
        XCTAssertFalse(PokimuseResumePolicy.canResume(saved: saved, probe: ok, resumeDataAvailable: false))
        XCTAssertFalse(PokimuseResumePolicy.canResume(saved: saved, probe: .init(statusCode: 404, etag: "abc", lastModified: ok.lastModified, totalBytes: 100, supportsRange: true)))
        XCTAssertTrue(PokimuseResumePolicy.canResume(saved: saved, probe: .init(statusCode: 200, etag: nil, lastModified: nil, totalBytes: 100, supportsRange: nil)), "No validators advertised: let URLSession validate")
    }

    func testDownloadPolicyRequiresTrustedSHA256FromAssetOrBuildInfo() throws {
        let release = try XCTUnwrap(try giteeReleases().first)
        let assetWithDigest = try XCTUnwrap(release.ipaAsset)
        let info = try XCTUnwrap(PokimuseBuildInfo.parse(Data(Self.buildInfoJSON.utf8)))

        // The release asset's own digest (same source) is enough.
        let fromAsset = try PokimuseDownloadPolicy.expectation(asset: assetWithDigest, buildInfo: nil)
        XCTAssertEqual(fromAsset.sha256Digests, [String(repeating: "a", count: 64)])
        XCTAssertEqual(fromAsset.byteCounts, [52_000_000])

        // A legal BUILD-INFO.json from the same release is enough when the asset has no digest.
        let noDigestAsset = PokimuseReleaseAsset(name: "PokiMuse-0.1.0-alpha.ipa", downloadURL: assetWithDigest.downloadURL,
                                                 size: 52_000_000, contentType: nil, digest: nil)
        let fromBuildInfo = try PokimuseDownloadPolicy.expectation(asset: noDigestAsset, buildInfo: info)
        XCTAssertEqual(fromBuildInfo.sha256Digests, [String(repeating: "b", count: 64)])
        XCTAssertEqual(fromBuildInfo.byteCounts, [52_000_000])

        // No digest and no BUILD-INFO: refused with a readable "missing verification" error.
        XCTAssertThrowsError(try PokimuseDownloadPolicy.expectation(asset: noDigestAsset, buildInfo: nil)) { error in
            XCTAssertEqual(error as? PokimuseVerificationError, .missingSHA256)
            XCTAssertTrue((error as? LocalizedError)?.errorDescription?.contains("缺少校验信息") == true)
        }
        // Malformed digests do not count as verification data.
        let malformedAsset = PokimuseReleaseAsset(name: noDigestAsset.name, downloadURL: noDigestAsset.downloadURL,
                                                  size: 3, contentType: nil, digest: "sha256:not-hex")
        XCTAssertThrowsError(try PokimuseDownloadPolicy.expectation(asset: malformedAsset, buildInfo: nil)) { error in
            XCTAssertEqual(error as? PokimuseVerificationError, .missingSHA256)
        }
        let malformedInfo = PokimuseBuildInfo.parse(["name": "PokiMuse", "sha256": "xyz"])
        XCTAssertThrowsError(try PokimuseDownloadPolicy.expectation(asset: noDigestAsset, buildInfo: malformedInfo)) { error in
            XCTAssertEqual(error as? PokimuseVerificationError, .missingSHA256)
        }

        // A legal BUILD-INFO.json lets a digest-less asset pass verification end to end.
        let payload = Data("abc".utf8)
        let digest = PokimuseSHA256.hexDigest(of: payload)
        let goodInfo = PokimuseBuildInfo.parse(["version": "0.1.0-alpha", "build": "7", "size_bytes": 3, "sha256": digest])
        let smallAsset = PokimuseReleaseAsset(name: noDigestAsset.name, downloadURL: noDigestAsset.downloadURL,
                                              size: 3, contentType: nil, digest: nil)
        let goodExpectation = try PokimuseDownloadPolicy.expectation(asset: smallAsset, buildInfo: goodInfo)
        XCTAssertEqual(goodExpectation.sha256Digests, [digest])
        let directory = try makeTemporaryDirectory()
        let file = directory.appendingPathComponent("abc.ipa")
        try payload.write(to: file)
        XCTAssertEqual(try PokimuseFileVerifier.verify(fileURL: file, expecting: goodExpectation), digest)
    }

    // MARK: URL policy

    func testURLPolicyAllowsOnlyHTTPSReleaseHosts() {
        XCTAssertTrue(PokimuseURLPolicy.isAllowed(atomgitURL))
        XCTAssertTrue(PokimuseURLPolicy.isAllowed(giteeURL))
        XCTAssertTrue(PokimuseURLPolicy.isAllowed(githubURL))
        XCTAssertTrue(PokimuseURLPolicy.isAllowed(URL(string: "https://objects.githubusercontent.com/foo.ipa")))
        XCTAssertTrue(PokimuseURLPolicy.isAllowed(URL(string: "https://release-assets.githubusercontent.com/x.ipa")))
        XCTAssertTrue(PokimuseURLPolicy.isAllowed(URL(string: "https://gitee.com/stitchxin/pokimuse/releases/download/v0.1.0-alpha/PokiMuse-0.1.0-alpha.ipa")))
        XCTAssertTrue(PokimuseURLPolicy.isAllowed(URL(string: "https://atomgit.com/stitchxin/pokimuse/releases/download/v0.3.6-alpha/PokiMuse-0.3.6-alpha.ipa")))
        XCTAssertTrue(PokimuseURLPolicy.isAllowed(URL(string: "https://raw.atomgit.com/stitchxin/pokimuse/archive/refs/heads/v0.3.6-alpha.zip")))
        XCTAssertFalse(PokimuseURLPolicy.isAllowed(URL(string: "https://atomgit.com.evil.example/x.ipa")))
        XCTAssertTrue(PokimuseURLPolicy.isAllowed(URL(string: "https://github.com/stitchcc626/pokimuse/releases/download/v0.1.0-alpha/PokiMuse-0.1.0-alpha.ipa")))
        XCTAssertFalse(PokimuseURLPolicy.isAllowed(URL(string: "http://gitee.com/x")))
        XCTAssertFalse(PokimuseURLPolicy.isAllowed(URL(string: "https://gitee.com.evil.example/x")))
        XCTAssertFalse(PokimuseURLPolicy.isAllowed(URL(string: "https://evilgitee.com/x")))
        XCTAssertFalse(PokimuseURLPolicy.isAllowed(URL(string: "https://user:pass@gitee.com/x")))
        XCTAssertFalse(PokimuseURLPolicy.isAllowed(URL(string: "file:///etc/passwd")))
        // A release manifest, release body or any other page can never widen the trusted hosts.
        let manifestWithForeignAsset = PokimuseRelease(tag: "v1.0.0", name: "", body: "mirror https://mirror.example.org/a.ipa",
                                                      publishedAt: nil, assets: [makeAsset(name: "PokiMuse-1.0.0.ipa", url: "https://mirror.example.org/a.ipa")],
                                                      source: .gitee, isPrerelease: false, htmlURL: nil)
        XCTAssertFalse(PokimuseURLPolicy.isAllowed(manifestWithForeignAsset.assets[0].downloadURL))
        XCTAssertFalse(PokimuseURLPolicy.isAllowed(URL(string: "https://mirror.example.org/p.ipa")))
        XCTAssertFalse(PokimuseURLPolicy.isAllowed(URL(string: "https://gitee.com.attacker.example/x.ipa")))
        XCTAssertFalse(PokimuseURLPolicy.isAllowed(URL(string: "https://githubusercontent.com.evil.example/x.ipa")))
    }

    // MARK: Gitee -> GitHub fallback

    private func runService(_ fetcher: StubFetcher) async -> Result<PokimuseReleaseFetchResult, PokimuseUpdateServiceError> {
        let service = PokimuseUpdateService(feeds: [giteeFeed, githubFeed], fetcher: fetcher)
        do {
            return .success(try await service.fetchReleases())
        } catch let error as PokimuseUpdateServiceError {
            return .failure(error)
        } catch {
            XCTFail("Unexpected error: \(error)")
            return .failure(.allFeedsFailed([]))
        }
    }

    func testFeedOrderAndDefaultURLs() {
        XCTAssertEqual(PokimuseReleaseFetchDefaults.feeds.map(\.source), [.atomgit, .gitee, .github])
        XCTAssertEqual(atomgitURL.absoluteString, "https://api.atomgit.com/api/v5/repos/stitchxin/pokimuse/releases?per_page=100")
        XCTAssertEqual(giteeURL.absoluteString, "https://gitee.com/api/v5/repos/stitchxin/pokimuse/releases")
        XCTAssertEqual(githubURL.absoluteString, "https://api.github.com/repos/stitchcc626/pokimuse/releases")
        XCTAssertEqual(PokimuseReleaseFetchDefaults.feeds.map(\.url), [atomgitURL, giteeURL, githubURL])
    }

    func testGiteeWithReleasesNeverRequestsGitHub() async {
        let fetcher = StubFetcher { url in
            if url == self.giteeURL { return Data(Self.giteeJSON.utf8) }
            throw URLError(.badServerResponse)
        }
        let result = await runService(fetcher)
        guard case .success(let fetched) = result else { return XCTFail("expected success") }
        XCTAssertEqual(fetched.sourceUsed, .gitee)
        XCTAssertEqual(fetched.releases.count, 2)
        XCTAssertEqual(fetched.attempts.map(\.source), [.gitee])
        XCTAssertEqual(fetcher.requested, [giteeURL])
        XCTAssertEqual(fetched.releases.first?.source, .gitee)
    }

    func testGiteeEmptyListFallsBackToGitHub() async {
        let fetcher = StubFetcher { url in
            url == self.giteeURL ? Data("[]".utf8) : Data(Self.githubJSON.utf8)
        }
        let result = await runService(fetcher)
        guard case .success(let fetched) = result else { return XCTFail("expected success") }
        XCTAssertEqual(fetched.sourceUsed, .github)
        XCTAssertEqual(fetched.releases.map(\.tag), ["v0.1.0-alpha"])
        XCTAssertEqual(fetched.releases.first?.source, .github)
        XCTAssertEqual(fetched.attempts.map(\.source), [.gitee, .github])
        XCTAssertEqual(fetched.attempts[0].outcome, .empty)
        XCTAssertEqual(fetched.attempts[1].outcome, .succeeded(count: 1))
        XCTAssertTrue(fetched.attempts[0].outcome.shouldFallback)
        XCTAssertFalse(fetched.attempts[1].outcome.shouldFallback)
        XCTAssertEqual(fetcher.requested, [giteeURL, githubURL])
    }

    func testGitee404FallsBackToGitHubAndKeepsHTTPClassification() async {
        let fetcher = StubFetcher { url in
            if url == self.giteeURL { throw PokimuseFetchError.httpStatus(404) }
            return Data(Self.githubJSON.utf8)
        }
        let result = await runService(fetcher)
        guard case .success(let fetched) = result else { return XCTFail("expected success") }
        XCTAssertEqual(fetched.sourceUsed, .github)
        XCTAssertEqual(fetched.attempts[0].outcome, .httpError(statusCode: 404))
        XCTAssertTrue(fetched.attempts[0].outcome.label.contains("404"))
        XCTAssertEqual(fetched.releases.first?.source, .github)
    }

    func testGiteeNetworkErrorFallsBackToGitHub() async {
        let fetcher = StubFetcher { url in
            if url == self.giteeURL { throw URLError(.notConnectedToInternet) }
            return Data(Self.githubJSON.utf8)
        }
        let result = await runService(fetcher)
        guard case .success(let fetched) = result else { return XCTFail("expected success") }
        XCTAssertEqual(fetched.sourceUsed, .github)
        guard case .networkError = fetched.attempts[0].outcome else { return XCTFail("expected network classification, got \(fetched.attempts[0].outcome)") }
        XCTAssertEqual(fetched.attempts[1].outcome, .succeeded(count: 1))
    }

    func testGiteeParseErrorFallsBackToGitHub() async {
        let fetcher = StubFetcher { url in
            url == self.giteeURL ? Data("<html>not json".utf8) : Data(Self.githubJSON.utf8)
        }
        let result = await runService(fetcher)
        guard case .success(let fetched) = result else { return XCTFail("expected success") }
        XCTAssertEqual(fetched.sourceUsed, .github)
        guard case .parseError = fetched.attempts[0].outcome else { return XCTFail("expected parse classification, got \(fetched.attempts[0].outcome)") }
    }

    func testBothFeedsEmptyReturnsEmptyFromLastAnsweredFeed() async {
        let fetcher = StubFetcher { _ in Data("[]".utf8) }
        let result = await runService(fetcher)
        guard case .success(let fetched) = result else { return XCTFail("expected success") }
        XCTAssertTrue(fetched.releases.isEmpty)
        XCTAssertEqual(fetched.sourceUsed, .github)
        XCTAssertEqual(fetched.attempts.map(\.outcome), [.empty, .empty])
        XCTAssertEqual(fetcher.requested, [giteeURL, githubURL])
    }

    func testBothFeedsFailingThrowsWithDistinctOutcomes() async {
        let fetcher = StubFetcher { url in
            if url == self.giteeURL { throw PokimuseFetchError.httpStatus(404) }
            throw URLError(.timedOut)
        }
        let result = await runService(fetcher)
        guard case .failure(let error) = result else { return XCTFail("expected failure") }
        XCTAssertEqual(error.attempts.count, 2)
        XCTAssertEqual(error.attempts[0].outcome, .httpError(statusCode: 404))
        guard case .networkError = error.attempts[1].outcome else { return XCTFail("expected network classification") }
        let message = error.errorDescription ?? ""
        XCTAssertTrue(message.contains("Gitee") && message.contains("GitHub"))
        XCTAssertTrue(message.contains("404"))
    }

    func testFallbackReleaseKeepsGitHubIdentityForVerification() async {
        let fetcher = StubFetcher { url in
            url == self.giteeURL ? Data("[]".utf8) : Data(Self.githubJSON.utf8)
        }
        let result = await runService(fetcher)
        guard case .success(let fetched) = result else { return XCTFail("expected success") }
        guard let release = fetched.releases.first, let asset = release.ipaAsset else { return XCTFail("expected GitHub release with IPA") }
        XCTAssertEqual(release.id, "github://v0.1.0-alpha")
        XCTAssertEqual(release.source, .github)
        XCTAssertTrue(PokimuseURLPolicy.isAllowed(asset.downloadURL))
        do {
            let expectation = try PokimuseDownloadPolicy.expectation(asset: asset, buildInfo: nil)
            XCTAssertEqual(expectation.sha256Digests, [String(repeating: "c", count: 64)], "GitHub digest stays with the GitHub release")
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }

    // MARK: Release notes

    func testNotesParserSplitsMarkdownIntoBlocks() {
        let markdown = """
        # 标题
        第一行
        第二行

        - 条目一
        * 条目二
        1. 第一步
        2. 第二步

        > 引用
        ---
        ```
        code line
        ```
        <!-- hidden -->
        """
        let blocks = PokimuseNotesParser.parse(markdown)
        XCTAssertEqual(blocks, [
            .heading(level: 1, text: "标题"),
            .paragraph("第一行 第二行"),
            .bullet("条目一"),
            .bullet("条目二"),
            .numbered(text: "第一步", marker: "1."),
            .numbered(text: "第二步", marker: "2."),
            .quote("引用"),
            .divider,
            .code("code line"),
        ])
        XCTAssertTrue(PokimuseNotesParser.parse("  \n").isEmpty)
    }

    // MARK: History naming and storage

    func testHistoryFileNameWhitelistAndBuildSuffix() {
        XCTAssertEqual(PokimuseUpdateFileNaming.fileName(version: "0.1.0-alpha", build: "7", tag: "app-0.1.0-alpha"),
                       "PokiMuse-0.1.0-alpha-build7.ipa")
        XCTAssertEqual(PokimuseUpdateFileNaming.fileName(version: "0.1.0-alpha", build: nil, tag: "app-0.1.0-alpha"),
                       "PokiMuse-0.1.0-alpha.ipa")
        XCTAssertEqual(PokimuseUpdateFileNaming.fileName(version: nil, build: nil, tag: "app-0.1.0-alpha"),
                       "PokiMuse-app-0.1.0-alpha.ipa")
        XCTAssertEqual(PokimuseUpdateFileNaming.fileName(version: "0.1.0-alpha.3", build: "3", tag: nil),
                       "PokiMuse-0.1.0-alpha.3.ipa", "Build already present in the version is not repeated")
        XCTAssertEqual(PokimuseUpdateFileNaming.fileName(version: nil, build: nil, tag: nil), "PokiMuse-update.ipa")
        XCTAssertEqual(PokimuseUpdateFileNaming.fileName(version: "   ", build: "  ", tag: "  "), "PokiMuse-update.ipa")
        XCTAssertEqual(PokimuseUpdateFileNaming.uniqueFileName(base: "PokiMuse-0.1.0-alpha.ipa", existing: ["pokimuse-0.1.0-alpha.ipa"]),
                       "PokiMuse-0.1.0-alpha-2.ipa")
        XCTAssertEqual(PokimuseUpdateFileNaming.parse(fileName: "PokiMuse-0.1.0-alpha-build7.ipa")?.version, "0.1.0-alpha")
        XCTAssertEqual(PokimuseUpdateFileNaming.parse(fileName: "PokiMuse-0.1.0-alpha-build7.ipa")?.build, "7")
    }

    func testHistoryFileNameRejectsPathTraversal() {
        let hostileInputs = ["../../etc/passwd", "..", ".", "/absolute/path", "a/b\\c", "名字", "  ", "0.1.0/../../x", "a:b"]
        for input in hostileInputs {
            let name = PokimuseUpdateFileNaming.fileName(version: input, build: nil, tag: nil)
            XCTAssertFalse(name.contains("/"), "no slash in \(name)")
            XCTAssertFalse(name.contains("\\"), "no backslash in \(name)")
            XCTAssertFalse(name.contains(".."), "no parent segment in \(name)")
            XCTAssertFalse(name.hasPrefix("."), "not hidden: \(name)")
            XCTAssertTrue(name.hasPrefix("PokiMuse-"), "fixed prefix: \(name)")
            XCTAssertTrue(name.hasSuffix(".ipa"), "ipa suffix: \(name)")
            XCTAssertTrue(PokimuseUpdateFileNaming.isSafeComponent(name), "whitelisted: \(name)")
            XCTAssertEqual(URL(fileURLWithPath: "/tmp/Updates/\(name)").lastPathComponent, name)
        }
        let tagName = PokimuseUpdateFileNaming.fileName(version: nil, build: nil, tag: "../../escape")
        XCTAssertFalse(tagName.contains("/") || tagName.contains(".."))
        XCTAssertFalse(PokimuseUpdateFileNaming.isSafeComponent("../evil.ipa"))
        XCTAssertFalse(PokimuseUpdateFileNaming.isSafeComponent(".hidden.ipa"))
        XCTAssertTrue(PokimuseUpdateFileNaming.isSafeComponent("PokiMuse-0.1.0-alpha.ipa"))
    }

    func testHistoryLibraryStoresVerifiesListsAndDeletes() throws {
        let directory = try makeTemporaryDirectory()
        let library = PokimuseUpdateLibrary(rootURL: directory.appendingPathComponent("Updates", isDirectory: true))
        let release = try XCTUnwrap(try giteeReleases().first)
        let asset = try XCTUnwrap(release.ipaAsset)
        let info = try XCTUnwrap(PokimuseBuildInfo.parse(Data(Self.buildInfoJSON.utf8)))
        let payload = Data("abc".utf8)
        let staged = directory.appendingPathComponent("staged.ipa")
        try payload.write(to: staged)
        let expectation = PokimuseDownloadExpectation(byteCounts: [3], sha256Digests: [PokimuseSHA256.hexDigest(of: payload)])
        let fixedDate = Date(timeIntervalSince1970: 1_800_000_000)
        let stored = try library.store(downloadedFileAt: staged, release: release, asset: asset, buildInfo: info,
                                       expectation: expectation, now: fixedDate)
        XCTAssertEqual(stored.fileName, "PokiMuse-0.1.0-alpha-build7.ipa")
        XCTAssertEqual(stored.byteCount, 3)
        XCTAssertEqual(stored.version, "0.1.0-alpha")
        XCTAssertEqual(stored.build, "7")
        XCTAssertEqual(stored.metadata.tag, "app-0.1.0-alpha")
        XCTAssertEqual(stored.metadata.source, "gitee")
        XCTAssertEqual(stored.metadata.sha256, PokimuseSHA256.hexDigest(of: payload))
        XCTAssertEqual(stored.metadata.downloadedAt, fixedDate)
        XCTAssertTrue(FileManager.default.fileExists(atPath: stored.fileURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.path), "staged file is moved, not copied")
        XCTAssertTrue(FileManager.default.fileExists(atPath: PokimuseUpdateLibrary.sidecarURL(for: stored.fileURL).path))
        XCTAssertNotNil(library.validatedURL(for: stored))

        let listed = library.storedUpdates()
        XCTAssertEqual(listed.map(\.fileName), ["PokiMuse-0.1.0-alpha-build7.ipa"])
        XCTAssertEqual(listed.first?.metadata.sha256, PokimuseSHA256.hexDigest(of: payload))
        XCTAssertEqual(listed.first?.downloadedAt, fixedDate)

        // Downloading the same version again gets a new name and never overwrites the first file.
        let stagedAgain = directory.appendingPathComponent("staged-again.ipa")
        try payload.write(to: stagedAgain)
        let second = try library.store(downloadedFileAt: stagedAgain, release: release, asset: asset, buildInfo: info,
                                       expectation: expectation, now: fixedDate.addingTimeInterval(60))
        XCTAssertEqual(second.fileName, "PokiMuse-0.1.0-alpha-build7-2.ipa")
        XCTAssertEqual(library.storedUpdates().count, 2)

        try library.delete(stored)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stored.fileURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: PokimuseUpdateLibrary.sidecarURL(for: stored.fileURL).path))
        XCTAssertEqual(library.storedUpdates().map(\.fileName), ["PokiMuse-0.1.0-alpha-build7-2.ipa"])
    }

    func testHistoryLibraryRejectsTamperedDownloadAndOutsidePaths() throws {
        let directory = try makeTemporaryDirectory()
        let updates = directory.appendingPathComponent("Updates", isDirectory: true)
        let library = PokimuseUpdateLibrary(rootURL: updates)
        let release = try XCTUnwrap(try giteeReleases().first)
        let asset = try XCTUnwrap(release.ipaAsset)
        let info = try XCTUnwrap(PokimuseBuildInfo.parse(Data(Self.buildInfoJSON.utf8)))

        // Wrong length: the file stays out of the history folder.
        let staged = directory.appendingPathComponent("bad-length.ipa")
        try Data("abc".utf8).write(to: staged)
        XCTAssertThrowsError(try library.store(downloadedFileAt: staged, release: release, asset: asset, buildInfo: info,
                                               expectation: .init(byteCounts: [4], sha256Digests: [])))
        XCTAssertTrue(FileManager.default.fileExists(atPath: staged.path))
        XCTAssertTrue(library.storedUpdates().isEmpty)

        // No SHA-256 at all: an empty expectation and a digest-less asset are both refused.
        let stagedNoDigest = directory.appendingPathComponent("no-digest.ipa")
        try Data("abc".utf8).write(to: stagedNoDigest)
        XCTAssertThrowsError(try library.store(downloadedFileAt: stagedNoDigest, release: release, asset: asset, buildInfo: nil,
                                               expectation: PokimuseDownloadExpectation(byteCounts: [], sha256Digests: []))) { error in
            XCTAssertEqual(error as? PokimuseVerificationError, .missingSHA256)
        }
        let digestlessAsset = PokimuseReleaseAsset(name: "PokiMuse-0.1.0-alpha.ipa", downloadURL: asset.downloadURL, size: 3, contentType: nil, digest: nil)
        XCTAssertThrowsError(try library.store(downloadedFileAt: stagedNoDigest, release: release, asset: digestlessAsset, buildInfo: nil)) { error in
            XCTAssertEqual(error as? PokimuseVerificationError, .missingSHA256)
        }
        XCTAssertTrue(library.storedUpdates().isEmpty)

        // Wrong SHA-256: rejected even when the length matches.
        let stagedSHA = directory.appendingPathComponent("bad-sha.ipa")
        try Data("abc".utf8).write(to: stagedSHA)
        XCTAssertThrowsError(try library.store(downloadedFileAt: stagedSHA, release: release, asset: asset, buildInfo: info,
                                               expectation: .init(byteCounts: [3], sha256Digests: [String(repeating: "0", count: 64)])))
        XCTAssertTrue(library.storedUpdates().isEmpty)

        // A file outside Updates is never resolved, deleted, or listed.
        let outside = directory.appendingPathComponent("outside.ipa")
        try Data("abc".utf8).write(to: outside)
        let outsideUpdate = PokimuseStoredUpdate(fileURL: outside, fileName: "outside.ipa", byteCount: 3, downloadedAt: Date(),
                                                 metadata: PokimuseStoredUpdateMetadata(version: "0.1.0", build: nil, tag: nil, releaseName: nil, notes: nil, source: nil, assetName: nil, byteCount: 3, sha256: nil, downloadedAt: Date()))
        XCTAssertNil(library.validatedURL(for: outsideUpdate))
        XCTAssertThrowsError(try library.delete(outsideUpdate))
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))

        // Hidden staging files are never listed as history, even if they end in .ipa.
        try FileManager.default.createDirectory(at: library.partialDirectoryURL, withIntermediateDirectories: true)
        try Data("abc".utf8).write(to: library.partialDirectoryURL.appendingPathComponent("staged.ipa"))
        try FileManager.default.createDirectory(at: updates, withIntermediateDirectories: true)
        try Data("abc".utf8).write(to: updates.appendingPathComponent(".hidden.ipa"))
        XCTAssertTrue(library.storedUpdates().isEmpty)
    }

    // MARK: Update model refresh + BUILD-INFO

    private static let newerReleaseJSON = #"""
    [
      {
        "tag_name": "v0.2.1-alpha",
        "name": "PokiMuse 0.2.1-alpha",
        "body": "更新内容",
        "published_at": "2026-12-20T02:00:00Z",
        "prerelease": true,
        "assets": [
          {"name": "PokiMuse-0.2.1-alpha.ipa", "browser_download_url": "https://gitee.com/stitchxin/pokimuse/releases/download/v0.2.1-alpha/PokiMuse-0.2.1-alpha.ipa", "size": 52000000},
          {"name": "BUILD-INFO.json", "browser_download_url": "https://gitee.com/stitchxin/pokimuse/releases/download/v0.2.1-alpha/BUILD-INFO.json", "size": 420}
        ]
      }
    ]
    """#

    private static let sameVersionReleaseJSON = #"""
    [
      {
        "tag_name": "v0.2.0",
        "name": "PokiMuse 0.2.0",
        "body": "",
        "published_at": "2026-12-19T02:00:00Z",
        "assets": [
          {"name": "PokiMuse-0.2.0.ipa", "browser_download_url": "https://gitee.com/stitchxin/pokimuse/releases/download/v0.2.0/PokiMuse-0.2.0.ipa", "size": 52000000},
          {"name": "BUILD-INFO.json", "browser_download_url": "https://gitee.com/stitchxin/pokimuse/releases/download/v0.2.0/BUILD-INFO.json", "size": 420}
        ]
      }
    ]
    """#

    private static let newerBuildInfoJSON = #"{"name":"PokiMuse","version":"0.2.1-alpha","build":"1"}"#
    private static let sameVersionBuildInfoJSON = #"{"name":"PokiMuse","version":"0.2.0","build":"2"}"#

    @MainActor
    private func makeUpdatesModel(installedVersion: String, installedBuild: String, fetcher: StubFetcher) throws -> PokimuseUpdatesModel {
        let directory = try makeTemporaryDirectory()
        let library = PokimuseUpdateLibrary(rootURL: directory.appendingPathComponent("Updates", isDirectory: true))
        let service = PokimuseUpdateService(feeds: [giteeFeed, githubFeed], fetcher: fetcher)
        return PokimuseUpdatesModel(installedVersion: installedVersion, installedBuild: installedBuild,
                                    service: service, library: library, downloader: nil,
                                    buildInfoFetcher: fetcher)
    }

    func testVersionRelationCoversPrereleaseAndBuildBoundaries() throws {
        let newer = try XCTUnwrap(try PokimuseReleaseParser.parse(Data(Self.newerReleaseJSON.utf8), source: .gitee).first)
        XCTAssertEqual(newer.displayVersion, "0.2.1-alpha")
        XCTAssertEqual(PokimuseVersionCompare.relation(installedVersion: "0.2.0", installedBuild: "1", release: newer, releaseBuild: "1"), .updateAvailable)
        XCTAssertEqual(PokimuseVersionCompare.relation(installedVersion: "0.2.1-alpha", installedBuild: "1", release: newer, releaseBuild: "2"), .updateAvailable)
        XCTAssertEqual(PokimuseVersionCompare.relation(installedVersion: "0.2.1-alpha", installedBuild: "2", release: newer, releaseBuild: "2"), .upToDate)
        XCTAssertEqual(PokimuseVersionCompare.relation(installedVersion: "0.2.1-alpha", installedBuild: "3", release: newer, releaseBuild: "2"), .installedNewer)
        XCTAssertEqual(PokimuseVersionCompare.relation(installedVersion: "0.2.1", installedBuild: "1", release: newer, releaseBuild: "2"), .installedNewer,
                       "Stable 0.2.1 outranks 0.2.1-alpha even with a lower build number")
    }

    @MainActor
    func testRefreshAutoLoadsLatestBuildInfoForSameVersionBuildBump() async throws {
        let buildInfoURL = URL(string: "https://gitee.com/stitchxin/pokimuse/releases/download/v0.2.0/BUILD-INFO.json")!
        let fetcher = StubFetcher { url in
            if url == self.giteeURL { return Data(Self.sameVersionReleaseJSON.utf8) }
            if url == buildInfoURL { return Data(Self.sameVersionBuildInfoJSON.utf8) }
            throw URLError(.badServerResponse)
        }
        let model = try makeUpdatesModel(installedVersion: "0.2.0", installedBuild: "1", fetcher: fetcher)
        await model.refresh()
        let latest = try XCTUnwrap(model.latestRelease)
        XCTAssertEqual(latest.buildInfoAsset?.downloadURL, buildInfoURL)
        XCTAssertEqual(model.buildInfos[latest.id]?.build, "2", "refresh() awaited BUILD-INFO before returning")
        XCTAssertTrue(model.buildInfoErrors.isEmpty)
        XCTAssertEqual(model.updateRelation, .updateAvailable)
        XCTAssertTrue(model.hasUpdate)
        XCTAssertTrue(model.hasLoaded)
        XCTAssertNil(model.loadError)
        XCTAssertNotNil(model.lastCheckedAt)
        XCTAssertEqual(fetcher.requested.filter { $0 == buildInfoURL }.count, 1)

        // The same release reuses its cached BUILD-INFO on the next refresh.
        await model.refresh()
        XCTAssertEqual(fetcher.requested.filter { $0 == buildInfoURL }.count, 1)
        XCTAssertEqual(model.updateRelation, .updateAvailable)

        let current = try makeUpdatesModel(installedVersion: "0.2.0", installedBuild: "2", fetcher: fetcher)
        await current.refresh()
        XCTAssertEqual(current.updateRelation, .upToDate)
        XCTAssertFalse(current.hasUpdate)
    }

    @MainActor
    func testRefreshAutoLoadsBuildInfoForNewerReleaseAndKeepsReleasesWhenItFails() async throws {
        let buildInfoURL = URL(string: "https://gitee.com/stitchxin/pokimuse/releases/download/v0.2.1-alpha/BUILD-INFO.json")!
        let successFetcher = StubFetcher { url in
            if url == self.giteeURL { return Data(Self.newerReleaseJSON.utf8) }
            if url == buildInfoURL { return Data(Self.newerBuildInfoJSON.utf8) }
            throw URLError(.badServerResponse)
        }
        let model = try makeUpdatesModel(installedVersion: "0.2.0", installedBuild: "1", fetcher: successFetcher)
        await model.refresh()
        let latest = try XCTUnwrap(model.latestRelease)
        XCTAssertEqual(latest.displayVersion, "0.2.1-alpha")
        XCTAssertEqual(model.buildInfos[latest.id]?.build, "1")
        XCTAssertEqual(model.updateRelation, .updateAvailable)
        XCTAssertTrue(model.hasUpdate)
        XCTAssertEqual(successFetcher.requested.filter { $0 == buildInfoURL }.count, 1)

        // A BUILD-INFO failure is recorded separately and never blocks the release list.
        let failingFetcher = StubFetcher { url in
            if url == self.giteeURL { return Data(Self.newerReleaseJSON.utf8) }
            throw URLError(.notConnectedToInternet)
        }
        let failing = try makeUpdatesModel(installedVersion: "0.2.0", installedBuild: "1", fetcher: failingFetcher)
        await failing.refresh()
        let failedLatest = try XCTUnwrap(failing.latestRelease)
        XCTAssertNil(failing.buildInfos[failedLatest.id])
        XCTAssertNotNil(failing.buildInfoErrors[failedLatest.id])
        XCTAssertNil(failing.loadError)
        XCTAssertTrue(failing.hasLoaded)
        XCTAssertNotNil(failing.lastCheckedAt)
        XCTAssertEqual(failing.updateRelation, .updateAvailable, "Version comparison still works without BUILD-INFO")
    }

    @MainActor
    func testRefreshWithNoReleasesReportsNoRelease() async throws {
        let fetcher = StubFetcher { url in
            if url == self.giteeURL || url == self.githubURL { return Data("[]".utf8) }
            throw URLError(.badServerResponse)
        }
        let model = try makeUpdatesModel(installedVersion: "0.2.0", installedBuild: "1", fetcher: fetcher)
        await model.refresh()
        XCTAssertNil(model.latestRelease)
        XCTAssertEqual(model.updateRelation, .noRelease)
        XCTAssertEqual(model.updateRelation.summary, "暂无发布版本")
        XCTAssertFalse(model.hasUpdate)
        XCTAssertTrue(model.hasLoaded)
        XCTAssertNil(model.loadError)
        XCTAssertNotNil(model.lastCheckedAt)
    }
}

// MARK: - Helpers for tests

private func makeAsset(name: String, url: String) -> PokimuseReleaseAsset {
    PokimuseReleaseAsset(name: name, downloadURL: URL(string: url)!, size: nil, contentType: nil, digest: nil)
}

private final class StubFetcher: PokimuseReleaseFetching, @unchecked Sendable {
    private let lock = NSLock()
    private var _requested: [URL] = []
    private let handler: (URL) throws -> Data

    init(_ handler: @escaping (URL) throws -> Data) {
        self.handler = handler
    }

    var requested: [URL] {
        lock.lock()
        defer { lock.unlock() }
        return _requested
    }

    private func record(_ url: URL) {
        lock.lock()
        defer { lock.unlock() }
        _requested.append(url)
    }

    func data(from url: URL) async throws -> (Data, HTTPURLResponse) {
        record(url)
        let data = try handler(url)
        guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
            throw URLError(.badServerResponse)
        }
        return (data, response)
    }
}
