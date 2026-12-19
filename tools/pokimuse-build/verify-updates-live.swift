// verify-updates-live.swift — compile with the app's own update sources to check the live
// Gitee/GitHub release feed, BUILD-INFO manifest and version comparison exactly as the app does.
//
// swiftc -O tools/pokimuse-build/verify-updates-live.swift \
//   native/ios-app/Poki/Updates/PokimuseRelease.swift \
//   native/ios-app/Poki/Updates/PokimuseUpdateService.swift \
//   native/ios-app/Poki/Updates/PokimuseUpdateVerification.swift \
//   -o /tmp/verify-updates-live && /tmp/verify-updates-live
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@main
struct VerifyUpdatesLive {
    static func main() async {
        let env = ProcessInfo.processInfo.environment
        let installedVersion = env["INSTALLED_VERSION"] ?? "0.2.0"
        let installedBuild = env["INSTALLED_BUILD"] ?? "1"
        let expected = env["EXPECT_RELATION"] ?? "updateAvailable"

        do {
            let service = PokimuseUpdateService()
            let result = try await service.fetchReleases()
            print("SOURCE=\(result.sourceUsed?.rawValue ?? "nil") COUNT=\(result.releases.count)")
            for attempt in result.attempts {
                print("ATTEMPT \(attempt.source.rawValue): \(attempt.outcome.label)")
            }
            guard let latest = result.latest else {
                print("LATEST=none")
                exit(2)
            }
            print("LATEST_TAG=\(latest.tag) NAME=\(latest.name) VERSION=\(latest.displayVersion) PRERELEASE=\(latest.isPrerelease)")
            guard let ipa = latest.ipaAsset else {
                print("IPA_ASSET=none")
                exit(3)
            }
            print("IPA_ASSET=\(ipa.name) SIZE=\(ipa.size.map(String.init) ?? "nil") URL=\(ipa.downloadURL.absoluteString)")
            print("IPA_URL_ALLOWED=\(PokimuseURLPolicy.isAllowed(ipa.downloadURL))")
            guard PokimuseURLPolicy.isAllowed(ipa.downloadURL) else { exit(4) }

            var releaseBuild: String? = nil
            var manifestVersion: String? = nil
            if let manifest = latest.buildInfoAsset {
                guard PokimuseURLPolicy.isAllowed(manifest.downloadURL) else {
                    print("BUILD_INFO_URL_ALLOWED=false URL=\(manifest.downloadURL.absoluteString)")
                    exit(4)
                }
                let (data, _) = try await PokimuseURLSessionFetcher().data(from: manifest.downloadURL)
                guard let info = PokimuseBuildInfo.parse(data) else {
                    print("BUILD_INFO=parse_failed")
                    exit(5)
                }
                releaseBuild = info.build
                manifestVersion = info.version
                print("BUILD_INFO_ASSET=\(manifest.name) VERSION=\(info.version ?? "nil") BUILD=\(info.build ?? "nil") SIZE=\(info.sizeBytes.map(String.init) ?? "nil") SHA256=\(info.sha256 ?? "nil")")
            } else {
                print("BUILD_INFO_ASSET=none")
            }

            let relation = PokimuseVersionCompare.relation(
                installedVersion: installedVersion,
                installedBuild: installedBuild,
                release: latest,
                releaseBuild: releaseBuild
            )
            print("INSTALLED=\(installedVersion) (\(installedBuild)) RELATION=\(relation) SUMMARY=\(relation.summary)")
            print("HAS_UPDATE=\(relation == .updateAvailable)")
            guard String(describing: relation) == expected else {
                print("EXPECTED_RELATION=\(expected)")
                exit(6)
            }

            // After installing the published build, the same release must read as up to date.
            if let manifestVersion, let releaseBuild {
                let updated = PokimuseVersionCompare.relation(
                    installedVersion: manifestVersion,
                    installedBuild: releaseBuild,
                    release: latest,
                    releaseBuild: releaseBuild
                )
                print("AFTER_INSTALL=\(manifestVersion) (\(releaseBuild)) RELATION=\(updated) SUMMARY=\(updated.summary)")
                guard updated == .upToDate else { exit(7) }
            }
            print("UPDATE_LIVE_OK")
        } catch {
            print("ERROR \(error)")
            exit(1)
        }
    }
}
