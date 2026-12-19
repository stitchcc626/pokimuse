// verify-updates-model-live.swift — run the app's real PokimuseUpdatesModel (the model behind
// Settings/About's update sections) against the live Gitee/GitHub release feeds on Linux/WSL.
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@main
struct VerifyUpdatesModelLive {
    @MainActor static func main() async {
        let env = ProcessInfo.processInfo.environment
        let installedVersion = env["INSTALLED_VERSION"] ?? "0.2.0"
        let installedBuild = env["INSTALLED_BUILD"] ?? "1"
        let expected = env["EXPECT_RELATION"] ?? "updateAvailable"

        let model = PokimuseUpdatesModel(installedVersion: installedVersion, installedBuild: installedBuild)
        await model.refresh()
        print("SOURCE=\(model.sourceUsed?.rawValue ?? "nil") HAS_LOADED=\(model.hasLoaded) LOADING=\(model.isLoading)")
        print("LATEST=\(model.latestRelease?.tag ?? "nil") NAME=\(model.latestRelease?.name ?? "nil") VERSION=\(model.latestRelease?.displayVersion ?? "nil")")
        print("IPA_ASSET=\(model.latestRelease?.ipaAsset?.name ?? "nil") BUILD_INFO_ASSETS=\(model.latestRelease.map { $0.assets.filter(\.isBuildInfo).map(\.name) } ?? [])")
        print("BUILD_INFOS=\(model.buildInfos.values.map { "\($0.version ?? "nil") build \($0.build ?? "nil")" }.sorted()) ERRORS=\(model.buildInfoErrors.count)")
        print("RELATION=\(model.updateRelation) SUMMARY=\(model.updateRelation.summary) HAS_UPDATE=\(model.hasUpdate)")
        print("LOAD_ERROR=\(model.loadError ?? "nil") LAST_CHECKED=\(model.lastCheckedAt.map { ISO8601DateFormatter().string(from: $0) } ?? "nil")")
        print("ATTEMPTS=\(model.attempts.map { "\($0.source.rawValue):\($0.outcome.label)" }.joined(separator: " | "))")
        guard String(describing: model.updateRelation) == expected else {
            print("EXPECTED_RELATION=\(expected)")
            exit(6)
        }
        guard model.hasUpdate == (expected == "updateAvailable") else {
            print("HAS_UPDATE_MISMATCH")
            exit(7)
        }
        if expected == "updateAvailable" {
            print("MODEL_UPDATE_OK")
        } else {
            print("MODEL_STATE_OK")
        }
    }
}
