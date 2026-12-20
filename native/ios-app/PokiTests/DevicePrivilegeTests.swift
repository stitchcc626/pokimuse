import XCTest
@testable import Poki

final class DevicePrivilegeTests: XCTestCase {
    private func makeRouter() throws -> PokiFsRouter {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("poki-privilege-\(UUID().uuidString)", isDirectory: true)
        let base = root.appendingPathComponent("sessions", isDirectory: true)
        let app = root.appendingPathComponent("app", isDirectory: true)
        let docs = app.appendingPathComponent("Documents", isDirectory: true)
        let shared = root.appendingPathComponent("shared", isDirectory: true)
        for url in [base, app, docs, shared] {
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
        }
        addTeardownBlock { try? fm.removeItem(at: root) }
        return PokiFsRouter(baseURL: base, appContainerURL: app, filesURL: docs, sharedURL: shared)
    }

    private func basicProbes() -> DevicePrivilegeProbes {
        var probes = DevicePrivilegeProbes()
        probes.jailbreakEvidence = { [] }
        probes.hardwareSummary = { "CPU 8 cores" }
        probes.networkSummary = { "Interfaces en0" }
        return probes
    }

    private func jailbrokenProbes(
        uid: String = "0",
        directories: Bool = true,
        processes: String? = "PID COMMAND\n1 launchd\n",
        tools: [String] = ["sh", "ls", "ps"],
        daemon: Bool = true
    ) -> DevicePrivilegeProbes {
        var probes = DevicePrivilegeProbes()
        probes.jailbreakEvidence = { ["path:/var/jb"] }
        probes.rootCommand = { command, _ in
            if command.contains("id -u") {
                return DevicePrivilegeRootResult(output: uid + "\n", exitCode: 0, timedOut: false, executable: "/var/jb/usr/bin/sudo")
            }
            return DevicePrivilegeRootResult(output: "ok\n", exitCode: 0, timedOut: false, executable: "/var/jb/usr/bin/sudo")
        }
        probes.systemDirectoryAccessible = { directories }
        probes.systemProcessList = { processes }
        probes.systemToolsAvailable = { tools }
        probes.launchDaemonAvailable = { daemon }
        probes.hardwareSummary = { "CPU 8 cores" }
        probes.networkSummary = { "Interfaces en0" }
        return probes
    }

    func testBasicProfileAlwaysAvailableWithoutJailbreak() async throws {
        let router = try makeRouter()
        let privilege = DevicePrivilege(
            probes: basicProbes(),
            configuration: DevicePrivilegeConfiguration(systemRoot: "/opt/poki-test-root"),
            router: router
        )
        let snapshot = await privilege.refresh()
        XCTAssertEqual(snapshot.mode, .basic)
        XCTAssertFalse(snapshot.isElevated)
        XCTAssertFalse(snapshot.jailbreakDetected)
        XCTAssertTrue(snapshot.jailbreakEvidence.isEmpty)
        XCTAssertNil(snapshot.fallbackReason)
        XCTAssertNil(router.currentSystemRoot)
        XCTAssertEqual(snapshot.hardwareSummary, "CPU 8 cores")
        XCTAssertEqual(snapshot.networkSummary, "Interfaces en0")

        for id in DevicePrivilegeSnapshot.CapabilityID.allCases where id.tier == .basic {
            XCTAssertTrue(snapshot.isAvailable(id), "\(id.rawValue) must be available in basic")
            XCTAssertEqual(snapshot.capability(id)?.requiredForElevation, false)
        }
        for id in DevicePrivilegeSnapshot.CapabilityID.allCases where id.tier == .jailbreak {
            XCTAssertFalse(snapshot.isAvailable(id), "\(id.rawValue) must be unavailable without jailbreak")
            XCTAssertTrue(snapshot.capability(id)?.requiredForElevation ?? false)
            XCTAssertNotNil(snapshot.capability(id)?.detail)
        }
        XCTAssertFalse(snapshot.isAvailable(.guestRoot) == false)
        XCTAssertTrue(snapshot.isAvailable(.guestRoot))
        XCTAssertTrue(snapshot.isAvailable(.packageManager))
        XCTAssertTrue(snapshot.isAvailable(.appContainer))
        XCTAssertTrue(snapshot.isAvailable(.filesShared))
        XCTAssertTrue(snapshot.isAvailable(.unlimitedResources))

        let root = await privilege.runRootCommand("id -u")
        XCTAssertFalse(root.supported)
        XCTAssertNotNil(root.reason)
        XCTAssertTrue(root.output.isEmpty)
        let processes = await privilege.systemProcessList()
        XCTAssertFalse(processes.supported)
        let tools = await privilege.systemTools()
        XCTAssertFalse(tools.supported)
        XCTAssertTrue(tools.tools.isEmpty)
        let daemon = await privilege.launchDaemon(.list)
        XCTAssertFalse(daemon.supported)
        XCTAssertNotNil(daemon.reason)
    }

    func testJailbreakWithPassingProbesElevatesAllCapabilities() async throws {
        let router = try makeRouter()
        let config = DevicePrivilegeConfiguration(systemRoot: "/opt/poki-test-root")
        let privilege = DevicePrivilege(probes: jailbrokenProbes(), configuration: config, router: router)
        let snapshot = await privilege.refresh()

        XCTAssertEqual(snapshot.mode, .elevated)
        XCTAssertTrue(snapshot.isElevated)
        XCTAssertTrue(snapshot.jailbreakDetected)
        XCTAssertEqual(snapshot.jailbreakEvidence, ["path:/var/jb"])
        XCTAssertNil(snapshot.fallbackReason)
        XCTAssertEqual(router.currentSystemRoot, "/opt/poki-test-root")
        for id in DevicePrivilegeSnapshot.CapabilityID.allCases {
            XCTAssertTrue(snapshot.isAvailable(id), "\(id.rawValue) should be available when elevated")
        }

        let root = await privilege.runRootCommand("whoami")
        XCTAssertTrue(root.supported)
        XCTAssertEqual(root.output, "ok\n")
        XCTAssertEqual(root.exitCode, 0)

        let processes = await privilege.systemProcessList()
        XCTAssertTrue(processes.supported)
        XCTAssertTrue(processes.output.contains("launchd"))

        let tools = await privilege.systemTools()
        XCTAssertTrue(tools.supported)
        XCTAssertEqual(tools.tools, ["sh", "ls", "ps"])

        let daemon = await privilege.launchDaemon(.list)
        XCTAssertTrue(daemon.supported)
        XCTAssertEqual(daemon.output, "ok\n")

        let badPath = await privilege.launchDaemon(.load, plistPath: "relative.plist")
        XCTAssertFalse(badPath.supported)
        XCTAssertNotNil(badPath.reason)
    }

    func testRootShellProbeFailureFallsBackToBasic() async throws {
        let router = try makeRouter()
        let config = DevicePrivilegeConfiguration(systemRoot: "/opt/poki-test-root")
        let privilege = DevicePrivilege(probes: jailbrokenProbes(uid: "501"), configuration: config, router: router)
        let snapshot = await privilege.refresh()

        XCTAssertEqual(snapshot.mode, .basic)
        XCTAssertTrue(snapshot.jailbreakDetected)
        XCTAssertNotNil(snapshot.fallbackReason)
        XCTAssertTrue(snapshot.fallbackReason?.contains("Root shell") ?? false, snapshot.fallbackReason ?? "")
        XCTAssertNil(router.currentSystemRoot)
        for id in DevicePrivilegeSnapshot.CapabilityID.allCases where id.tier == .jailbreak {
            XCTAssertFalse(snapshot.isAvailable(id))
        }
        let root = await privilege.runRootCommand("id -u")
        XCTAssertFalse(root.supported)
    }

    func testNoRootShellRunnerFallsBackToBasic() async throws {
        let router = try makeRouter()
        var probes = jailbrokenProbes()
        probes.rootCommand = { _, _ in nil }
        let privilege = DevicePrivilege(probes: probes, configuration: DevicePrivilegeConfiguration(systemRoot: "/opt/poki-test-root"), router: router)
        let snapshot = await privilege.refresh()
        XCTAssertEqual(snapshot.mode, .basic)
        XCTAssertTrue(snapshot.jailbreakDetected)
        XCTAssertTrue(snapshot.fallbackReason?.contains("Root shell") ?? false)
        XCTAssertNil(router.currentSystemRoot)
    }

    func testAnyCoreProbeFailureRollsBackEverythingToBasic() async throws {
        let router = try makeRouter()
        let config = DevicePrivilegeConfiguration(systemRoot: "/opt/poki-test-root")
        let failing = [
            ("system processes", jailbrokenProbes(processes: nil)),
            ("system directories", jailbrokenProbes(directories: false)),
            ("system tools", jailbrokenProbes(tools: [])),
            ("launch daemon", jailbrokenProbes(daemon: false))
        ]
        for (label, probes) in failing {
            let privilege = DevicePrivilege(probes: probes, configuration: config, router: router)
            let snapshot = await privilege.refresh()
            XCTAssertEqual(snapshot.mode, .basic, "\(label) failure must roll back to basic")
            XCTAssertTrue(snapshot.jailbreakDetected)
            XCTAssertTrue(snapshot.fallbackReason?.contains(label) ?? false, snapshot.fallbackReason ?? "")
            XCTAssertNil(router.currentSystemRoot, "\(label) failure must clear the system bucket")
            XCTAssertTrue(DevicePrivilegeSnapshot.CapabilityID.allCases
                .filter { $0.tier == .basic }
                .allSatisfy { snapshot.isAvailable($0) })
            XCTAssertTrue(DevicePrivilegeSnapshot.CapabilityID.allCases
                .filter { $0.tier == .jailbreak }
                .allSatisfy { !snapshot.isAvailable($0) })
        }
    }

    func testInitialSnapshotIsBasicAndRefreshAtLaunchPublishes() async throws {
        let router = try makeRouter()
        var probes = basicProbes()
        probes.jailbreakEvidence = {
            try? await Task.sleep(nanoseconds: 100_000_000)
            return []
        }
        let privilege = DevicePrivilege(probes: probes, configuration: DevicePrivilegeConfiguration(), router: router)
        XCTAssertEqual(privilege.snapshot.mode, .basic)

        let expectation = expectation(description: "DevicePrivilege publishes its launch check")
        let token = NotificationCenter.default.addObserver(
            forName: DevicePrivilege.didChangeNotification,
            object: privilege,
            queue: nil
        ) { _ in expectation.fulfill() }
        defer { NotificationCenter.default.removeObserver(token) }

        let started = Date()
        privilege.refreshAtLaunch()
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.05, "refreshAtLaunch must not block the caller")
        await fulfillment(of: [expectation], timeout: 3)
        XCTAssertEqual(privilege.snapshot.mode, .basic)
        XCTAssertFalse(privilege.snapshot.checkedAt == .distantPast)
    }

    func testDefaultJailbreakEvidenceUsesOnlyReadOnlyProbes() async throws {
        let evidence = await DevicePrivilege.detectJailbreakEvidence(
            fileExists: { path in path == "/var/jb" || path == "/Applications/Cydia.app" },
            isWritable: { path in path == "/var/jb" },
            schemeInstalled: { scheme in scheme == "sileo" }
        )
        XCTAssertEqual(Set(evidence), Set(["path:/var/jb", "path:/Applications/Cydia.app", "writable:/var/jb", "scheme:sileo"]))
    }

    func testBasicInfoAndToolParsingAreReal() {
        let hardware = DevicePrivilege.defaultHardwareSummary()
        XCTAssertTrue(hardware.contains("CPU"))
        XCTAssertTrue(hardware.contains("RAM"))
        let network = DevicePrivilege.defaultNetworkSummary()
        XCTAssertTrue(network.contains("Interfaces"))
        XCTAssertTrue(network.contains("DNS"))
        XCTAssertEqual(DevicePrivilege.parseTools("sh=/bin/sh\nls=/bin/ls\n\n"), ["sh", "ls"])
    }
}

extension DevicePrivilegeTests {
    private func useShared(_ privilege: DevicePrivilege) -> DevicePrivilege {
        let original = DevicePrivilege.shared
        DevicePrivilege.shared = privilege
        return original
    }

    func testMuseToolsStayExactlyFourInBasicProfile() async throws {
        let basic = DevicePrivilege(probes: basicProbes(), configuration: DevicePrivilegeConfiguration(systemRoot: "/opt/poki-test-root"), router: try makeRouter())
        _ = await basic.refresh()
        let original = useShared(basic)
        defer { DevicePrivilege.shared = original }

        let expected = MuseSandboxTools.baseSpecs.map(\.name)
        XCTAssertEqual(MuseSandboxTools.specs.map(\.name), expected)
        XCTAssertEqual(MuseSandboxTools.activeToolNames, expected)
        let harness = Harness.toolSpecs(inSplitView: false, includeScreenHistory: false, museOnly: true).map(\.name)
        XCTAssertEqual(harness, expected)
        XCTAssertEqual(harness.count, MuseSandboxTools.baseSpecs.count)
        for name in MuseSandboxTools.elevatedToolNames {
            XCTAssertTrue(MuseSandboxTools.handles(name))
            let answer = await MuseSandboxTools.perform(
                name: name,
                arguments: ["tool_title": "Check unavailable", "command": "id", "action": "list"],
                session: "muse-elevated-tests"
            )
            XCTAssertEqual(answer?.isError, true, "\(name) must report unavailable in basic")
            XCTAssertTrue(answer?.text.contains("unavailable") ?? false, answer?.text ?? "")
            XCTAssertTrue(answer?.text.contains("basic") ?? false, answer?.text ?? "")
        }
    }

    func testElevatedProfileExposesAndRunsHostTools() async throws {
        var probes = jailbrokenProbes()
        probes.rootCommand = { command, _ in
            if command.contains("id -u") {
                return DevicePrivilegeRootResult(output: "0\n", exitCode: 0, timedOut: false, executable: "/var/jb/usr/bin/sudo")
            }
            if command.contains("launchctl list") {
                return DevicePrivilegeRootResult(output: "1\t0\tcom.apple.test\n", exitCode: 0, timedOut: false, executable: "/var/jb/usr/bin/sudo")
            }
            if command.trimmingCharacters(in: .whitespacesAndNewlines) == "id" {
                return DevicePrivilegeRootResult(output: "uid=0(root) gid=0(wheel)\n", exitCode: 0, timedOut: false, executable: "/var/jb/usr/bin/sudo")
            }
            return DevicePrivilegeRootResult(output: "host-ok\n", exitCode: 0, timedOut: false, executable: "/var/jb/usr/bin/sudo")
        }
        let elevated = DevicePrivilege(probes: probes, configuration: DevicePrivilegeConfiguration(systemRoot: "/opt/poki-test-root"), router: try makeRouter())
        let snapshot = await elevated.refresh()
        XCTAssertEqual(snapshot.mode, .elevated)
        let original = useShared(elevated)
        defer { DevicePrivilege.shared = original }

        let names = MuseSandboxTools.specs.map(\.name)
        XCTAssertEqual(names.count, MuseSandboxTools.baseSpecs.count + MuseSandboxTools.elevatedSpecs.count)
        XCTAssertEqual(Set(names), MuseSandboxTools.baseToolNames.union(MuseSandboxTools.elevatedToolNames))
        let harness = Harness.toolSpecs(inSplitView: false, includeScreenHistory: false, museOnly: true).map(\.name)
        XCTAssertEqual(harness, names)
        XCTAssertTrue(MuseSandboxTools.instructions.contains("host_exec"))

        let host = await MuseSandboxTools.perform(name: "host_exec", arguments: ["tool_title": "Run host id", "command": "id"], session: "muse-elevated-tests")
        XCTAssertEqual(host?.isError, false, host?.text ?? "")
        XCTAssertTrue(host?.text.contains("exit_code: 0") ?? false, host?.text ?? "")
        XCTAssertTrue(host?.text.contains("uid=0(root)") ?? false, host?.text ?? "")

        let processes = await MuseSandboxTools.perform(name: "system_processes", arguments: ["tool_title": "List processes"], session: "muse-elevated-tests")
        XCTAssertEqual(processes?.isError, false, processes?.text ?? "")
        XCTAssertTrue(processes?.text.contains("launchd") ?? false)

        let tools = await MuseSandboxTools.perform(name: "system_tools", arguments: ["tool_title": "List tools"], session: "muse-elevated-tests")
        XCTAssertEqual(tools?.isError, false, tools?.text ?? "")
        XCTAssertTrue(tools?.text.contains("sh") ?? false)
        XCTAssertTrue(tools?.text.contains("ps") ?? false)

        let listed = await MuseSandboxTools.perform(name: "system_daemon", arguments: ["tool_title": "List daemons", "action": "list"], session: "muse-elevated-tests")
        XCTAssertEqual(listed?.isError, false, listed?.text ?? "")
        XCTAssertTrue(listed?.text.contains("com.apple.test") ?? false)

        let relative = await MuseSandboxTools.perform(name: "system_daemon", arguments: ["tool_title": "Bad load", "action": "load", "plist_path": "relative.plist"], session: "muse-elevated-tests")
        XCTAssertEqual(relative?.isError, true)

        let loaded = await MuseSandboxTools.perform(name: "system_daemon", arguments: ["tool_title": "Load daemon", "action": "load", "plist_path": "/var/jb/Library/LaunchDaemons/com.example.test.plist"], session: "muse-elevated-tests")
        XCTAssertEqual(loaded?.isError, false, loaded?.text ?? "")
        XCTAssertTrue(loaded?.text.contains("host-ok") ?? false, loaded?.text ?? "")
    }

    func testFallbackRemovesElevatedToolsAndReportsReason() async throws {
        let fallback = DevicePrivilege(probes: jailbrokenProbes(processes: nil), configuration: DevicePrivilegeConfiguration(systemRoot: "/opt/poki-test-root"), router: try makeRouter())
        let snapshot = await fallback.refresh()
        XCTAssertEqual(snapshot.mode, .basic)
        XCTAssertNotNil(snapshot.fallbackReason)
        let original = useShared(fallback)
        defer { DevicePrivilege.shared = original }

        XCTAssertEqual(MuseSandboxTools.specs.map(\.name).count, MuseSandboxTools.baseSpecs.count)
        XCTAssertEqual(MuseSandboxTools.activeToolNames, MuseSandboxTools.baseSpecs.map(\.name))
        let harness = Harness.toolSpecs(inSplitView: false, includeScreenHistory: false, museOnly: true).map(\.name)
        XCTAssertEqual(harness.count, MuseSandboxTools.baseSpecs.count)
        XCTAssertFalse(harness.contains("host_exec"))
        let host = await MuseSandboxTools.perform(name: "host_exec", arguments: ["tool_title": "Run host id", "command": "id"], session: "muse-elevated-tests")
        XCTAssertEqual(host?.isError, true)
        XCTAssertTrue(host?.text.contains("system processes") ?? false, host?.text ?? "")
    }

    func testSystemFileRootMapsHostRootOnlyWhenElevated() async throws {
        let original = DevicePrivilege.shared
        let originalSystemRoot = PokiFsRouter.shared.currentSystemRoot
        defer {
            DevicePrivilege.shared = original
            PokiFsRouter.shared.setSystemRoot(originalSystemRoot)
        }

        let basic = DevicePrivilege(probes: basicProbes(), configuration: DevicePrivilegeConfiguration(systemRoot: "/"), router: try makeRouter())
        _ = await basic.refresh()
        DevicePrivilege.shared = basic
        PokiFsRouter.shared.setSystemRoot("/")
        let rejected = await MuseSandboxTools.perform(name: "file_read", arguments: ["path": "/var/poki/system/etc/hosts"], session: "muse-system-root-tests")
        XCTAssertEqual(rejected?.isError, true, "basic profile must reject /var/poki/system paths")
        XCTAssertTrue(rejected?.text.contains("/var/poki/workspace") ?? false, rejected?.text ?? "")

        let elevated = DevicePrivilege(probes: jailbrokenProbes(), configuration: DevicePrivilegeConfiguration(systemRoot: "/"), router: try makeRouter())
        let snapshot = await elevated.refresh()
        XCTAssertEqual(snapshot.mode, .elevated)
        DevicePrivilege.shared = elevated
        PokiFsRouter.shared.setSystemRoot("/")
        let read = await MuseSandboxTools.perform(name: "file_read", arguments: ["path": "/var/poki/system/etc/hosts"], session: "muse-system-root-tests")
        XCTAssertEqual(read?.isError, false, "elevated /var/poki/system rootPath=/ must not be treated as an escape: \(read?.text ?? "")")
        XCTAssertTrue(read?.text.contains("/var/poki/system/etc/hosts") ?? false, read?.text ?? "")
        XCTAssertFalse(read?.text.contains("escapes the sandbox file roots") ?? true)
    }
}
