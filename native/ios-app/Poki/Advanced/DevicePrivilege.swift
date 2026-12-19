//
//  DevicePrivilege.swift
//  Poki
//
//  Device capability model with two profiles:
//
//  - basic (always on): guest Linux sandbox runs as root (uid 0) with apk and
//    Alpine repositories, on-demand build tools, background execution, local
//    ports/sockets, read/write access to the app container and the Documents
//    folder shared with Files, unrestricted network/hardware probing, and no
//    app-level process, memory or disk caps.
//  - elevated (jailbroken devices only): a host root shell, read/write system
//    directories, system process list, system tools and launch daemons.
//
//  At launch (and on demand) the device is checked read-only (stat/access and
//  URL scheme queries). If jailbreak evidence is found, elevated access is
//  attempted with strictly bounded, timeout-protected probes. If any core
//  probe fails, every elevated capability is rolled back to the basic profile
//  and the reason is recorded; nothing here crashes or blocks the main thread.
//

import Darwin
import Foundation
import UIKit

/// Result of one host command run with root privileges.
struct DevicePrivilegeRootResult: Equatable, Sendable {
    let output: String
    let exitCode: Int32
    let timedOut: Bool
    let executable: String
}

/// Outcome of an elevated API call. `supported == false` means the basic
/// profile is active (or the probe failed); no output is fabricated.
struct DevicePrivilegeCommandOutcome: Equatable, Sendable {
    let supported: Bool
    let output: String
    let exitCode: Int32
    let timedOut: Bool
    let reason: String?

    static func unsupported(_ reason: String) -> DevicePrivilegeCommandOutcome {
        DevicePrivilegeCommandOutcome(supported: false, output: "", exitCode: -1, timedOut: false, reason: reason)
    }

    static func success(_ output: String, exitCode: Int32 = 0, timedOut: Bool = false, reason: String? = nil) -> DevicePrivilegeCommandOutcome {
        DevicePrivilegeCommandOutcome(supported: true, output: output, exitCode: exitCode, timedOut: timedOut, reason: reason)
    }
}

/// Outcome of the system tools query.
struct DevicePrivilegeToolsOutcome: Equatable, Sendable {
    let supported: Bool
    let tools: [String]
    let reason: String?
}

/// Snapshot of the device's capabilities for the UI and callers.
struct DevicePrivilegeSnapshot: Equatable, Sendable {
    enum Mode: String, Sendable {
        case basic
        case elevated
    }

    enum Tier: String, Sendable {
        case basic
        case jailbreak
    }

    enum CapabilityID: String, CaseIterable, Sendable {
        // Basic profile (always available)
        case guestRoot
        case packageManager
        case buildTools
        case backgroundExecution
        case localPorts
        case appContainer
        case filesShared
        case networkInfo
        case hardwareInfo
        case unlimitedResources
        // Elevated (jailbroken) profile
        case rootShell
        case systemDirectories
        case systemProcesses
        case systemTools
        case launchDaemon

        var tier: Tier {
            switch self {
            case .guestRoot, .packageManager, .buildTools, .backgroundExecution, .localPorts,
                 .appContainer, .filesShared, .networkInfo, .hardwareInfo, .unlimitedResources:
                return .basic
            case .rootShell, .systemDirectories, .systemProcesses, .systemTools, .launchDaemon:
                return .jailbreak
            }
        }
    }

    struct Capability: Equatable, Identifiable, Sendable {
        let id: CapabilityID
        let tier: Tier
        let available: Bool
        let detail: String?
        /// True for the elevated capabilities that must all pass before the
        /// device may leave the basic profile.
        let requiredForElevation: Bool
    }

    let mode: Mode
    let jailbreakDetected: Bool
    let jailbreakEvidence: [String]
    let capabilities: [Capability]
    let fallbackReason: String?
    let hardwareSummary: String?
    let networkSummary: String?
    let checkedAt: Date

    var isElevated: Bool { mode == .elevated }

    func capability(_ id: CapabilityID) -> Capability? {
        capabilities.first { $0.id == id }
    }

    func isAvailable(_ id: CapabilityID) -> Bool {
        capability(id)?.available ?? false
    }

    static let notCheckedReason = "Not checked yet"

    static let initial = DevicePrivilegeSnapshot(
        mode: .basic,
        jailbreakDetected: false,
        jailbreakEvidence: [],
        capabilities: DevicePrivilegeSnapshot.makeCapabilities(
            mode: .basic,
            unavailableReason: notCheckedReason,
            hardwareSummary: nil,
            networkSummary: nil,
            elevatedDetails: [:]
        ),
        fallbackReason: nil,
        hardwareSummary: nil,
        networkSummary: nil,
        checkedAt: .distantPast
    )

    /// Builds the full capability list for a mode. Basic capabilities are
    /// always available; elevated ones are available only in elevated mode and
    /// otherwise explain why they are off (fallback reason or "needs jailbreak").
    static func makeCapabilities(
        mode: Mode,
        unavailableReason: String?,
        hardwareSummary: String?,
        networkSummary: String?,
        elevatedDetails: [CapabilityID: String]
    ) -> [Capability] {
        CapabilityID.allCases.map { id in
            let tier = id.tier
            if tier == .basic {
                return Capability(id: id, tier: tier, available: true,
                                  detail: basicDetail(for: id, hardwareSummary: hardwareSummary, networkSummary: networkSummary),
                                  requiredForElevation: false)
            }
            let available = mode == .elevated
            let detail = available
                ? (elevatedDetails[id] ?? defaultElevatedDetail(for: id))
                : (unavailableReason ?? "Requires a jailbroken device with elevated access")
            return Capability(id: id, tier: tier, available: available, detail: detail, requiredForElevation: true)
        }
    }

    static func basicDetail(for id: CapabilityID, hardwareSummary: String?, networkSummary: String?) -> String {
        switch id {
        case .guestRoot:
            return "Guest Linux uid 0 (root), HOME=/root, standard PATH"
        case .packageManager:
            return "/sbin/apk with /etc/apk/repositories (\(LinuxSandbox.alpineRelease) main + community) and writable cache"
        case .buildTools:
            return "apk add \(LinuxSandbox.buildToolPackages) on demand (LinuxSandbox.ensureBuildTools)"
        case .backgroundExecution:
            return "UIBackgroundModes (location, audio, fetch, screen-capture) + background keeper"
        case .localPorts:
            return "Guest loopback sockets and local ports are unrestricted"
        case .appContainer:
            return "Guest /var/poki/app <-> app container (read/write)"
        case .filesShared:
            return "Guest /var/poki/files <-> Documents, shared with Files (read/write)"
        case .networkInfo:
            return networkSummary ?? "Network interfaces and DNS"
        case .hardwareInfo:
            return hardwareSummary ?? "CPU, memory, disk and device information"
        case .unlimitedResources:
            return "No app-level process, memory or disk caps; device Jetsam and physical storage remain"
        default:
            return ""
        }
    }

    static func defaultElevatedDetail(for id: CapabilityID) -> String {
        switch id {
        case .rootShell:
            return "Host root shell (uid 0) through /var/jb sh/sudo/su"
        case .systemDirectories:
            return "Guest /var/poki/system <-> system root (read/write)"
        case .systemProcesses:
            return "Host ps process list"
        case .systemTools:
            return "Host system tools"
        case .launchDaemon:
            return "launchctl system daemons"
        default:
            return ""
        }
    }
}

/// Configuration for elevated probing. Tests can point the system root and
/// write-probe directory at temporary locations.
struct DevicePrivilegeConfiguration: Equatable, Sendable {
    var systemRoot: String = "/"
    var systemWriteProbeDirectory: String = "/var/tmp"
    /// Timeout for each probe command (seconds).
    var probeTimeout: TimeInterval = 2.5
    /// Command timeout used by runRootCommand when the caller passes nil.
    var commandTimeout: TimeInterval = 30
    var systemToolNames: [String] = [
        "sh", "bash", "ls", "ps", "id", "cp", "mv", "rm", "chmod",
        "mkdir", "grep", "curl", "ssh", "python3", "apk", "gcc", "git"
    ]
}

/// Injectable probes. Every field has a live default; tests override only
/// what they need (for example a fake root command or failing system probes).
struct DevicePrivilegeProbes: Sendable {
    /// Read-only existence check (stat/access) for jailbreak paths.
    var fileExists: @Sendable (String) -> Bool = { DevicePrivilege.defaultFileExists($0) }
    /// Read-only access(W_OK) check; never writes.
    var isWritable: @Sendable (String) -> Bool = { access($0, W_OK) == 0 }
    /// URL scheme query (cydia/sileo/zebra).
    var schemeInstalled: @Sendable (String) async -> Bool = { await DevicePrivilege.defaultSchemeInstalled($0) }
    /// Complete jailbreak evidence override; nil uses the read-only probes above.
    var jailbreakEvidence: (@Sendable () async -> [String])? = nil
    /// Runs a shell command through the host root shell candidates.
    var rootCommand: @Sendable (String, TimeInterval) -> DevicePrivilegeRootResult? = {
        DevicePrivilege.defaultRootCommand($0, timeout: $1)
    }
    /// Elevated probes. nil derives the result from rootCommand.
    var systemDirectoryAccessible: (@Sendable () async -> Bool)? = nil
    var systemProcessList: (@Sendable () async -> String?)? = nil
    var systemToolsAvailable: (@Sendable () async -> [String])? = nil
    var launchDaemonAvailable: (@Sendable () async -> Bool)? = nil
    /// Basic info overrides; nil computes real device information.
    var hardwareSummary: (@Sendable () -> String)? = nil
    var networkSummary: (@Sendable () -> String)? = nil
}

/// Device capability detection and elevated access.
final class DevicePrivilege: @unchecked Sendable {
    /// Process-wide instance. var is an internal seam: tests may replace it
    /// with an injected instance (and must restore the original afterwards).
    static var shared = DevicePrivilege()
    static let didChangeNotification = Notification.Name("DevicePrivilegeDidChange")

    let probes: DevicePrivilegeProbes
    let configuration: DevicePrivilegeConfiguration
    private let router: PokiFsRouter
    private let lock = NSLock()
    private var _snapshot: DevicePrivilegeSnapshot = .initial
    private var launchRefreshScheduled = false

    init(
        probes: DevicePrivilegeProbes = DevicePrivilegeProbes(),
        configuration: DevicePrivilegeConfiguration = DevicePrivilegeConfiguration(),
        router: PokiFsRouter = .shared
    ) {
        self.probes = probes
        self.configuration = configuration
        self.router = router
    }

    /// Latest snapshot. Thread-safe; before the first refresh it is the basic
    /// profile with an empty evidence list.
    var snapshot: DevicePrivilegeSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return _snapshot
    }

    var isElevated: Bool { snapshot.mode == .elevated }

    var capabilities: [DevicePrivilegeSnapshot.Capability] { snapshot.capabilities }

    // MARK: - Launch integration

    /// Schedules one background refresh at app launch. Must never block the
    /// main thread; the result is observable through `snapshot` and
    /// `DevicePrivilege.didChangeNotification`.
    func refreshAtLaunch() {
        lock.lock()
        if launchRefreshScheduled {
            lock.unlock()
            return
        }
        launchRefreshScheduled = true
        lock.unlock()
        let privilege = self
        Task.detached(priority: .utility) {
            _ = await privilege.refresh()
        }
    }

    // MARK: - Refresh

    /// Runs the read-only jailbreak check and, when evidence is found, the
    /// elevated probes. Any core probe failure rolls back to the basic profile
    /// and records the reason. Always runs off the main actor so probes (which
    /// may spawn timeout-bounded root shells) never block the UI.
    @discardableResult
    func refresh() async -> DevicePrivilegeSnapshot {
        await Task.detached(priority: .utility) { [self] in
            await self.performRefresh()
        }.value
    }

    private func performRefresh() async -> DevicePrivilegeSnapshot {
        let probes = self.probes
        let configuration = self.configuration

        let hardware = probes.hardwareSummary?() ?? Self.defaultHardwareSummary()
        let network = probes.networkSummary?() ?? Self.defaultNetworkSummary()

        let evidence: [String]
        if let override = probes.jailbreakEvidence {
            evidence = await override()
        } else {
            evidence = await Self.detectJailbreakEvidence(
                fileExists: probes.fileExists,
                isWritable: probes.isWritable,
                schemeInstalled: probes.schemeInstalled
            )
        }

        var mode: DevicePrivilegeSnapshot.Mode = .basic
        var fallbackReason: String?
        var elevatedDetails: [DevicePrivilegeSnapshot.CapabilityID: String] = [:]
        var unavailableReason: String? = evidence.isEmpty ? nil : "Jailbreak detected but not elevated"
        var toolsFound: [String] = []
        var processOutput = ""

        if !evidence.isEmpty {
            let rootResult = probes.rootCommand("id -u", configuration.probeTimeout)
            let uidOutput = rootResult?.output.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let rootOK = rootResult != nil && rootResult?.exitCode == 0 && rootResult?.timedOut == false && uidOutput == "0"
            if !rootOK {
                if let rootResult {
                    fallbackReason = "Root shell probe failed: id -u returned '\(uidOutput)' (exit \(rootResult.exitCode))"
                } else {
                    fallbackReason = "Root shell probe failed: no usable root shell (sh/sudo/su)"
                }
            } else {
                var failures: [String] = []

                let directoriesOK: Bool
                if let override = probes.systemDirectoryAccessible {
                    directoriesOK = await override()
                } else {
                    directoriesOK = await Self.defaultSystemDirectoryAccessible(rootCommand: probes.rootCommand, configuration: configuration)
                }
                if !directoriesOK { failures.append("system directories") }

                let processes: String?
                if let override = probes.systemProcessList {
                    processes = await override()
                } else {
                    processes = await Self.defaultSystemProcessList(rootCommand: probes.rootCommand, configuration: configuration)
                }
                let processesOK = !(processes ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if processesOK { processOutput = processes ?? "" }
                if !processesOK { failures.append("system processes") }

                let tools: [String]
                if let override = probes.systemToolsAvailable {
                    tools = await override()
                } else {
                    tools = await Self.defaultSystemTools(rootCommand: probes.rootCommand, configuration: configuration)
                }
                let toolsOK = !tools.isEmpty
                if toolsOK { toolsFound = tools }
                if !toolsOK { failures.append("system tools") }

                let daemonOK: Bool
                if let override = probes.launchDaemonAvailable {
                    daemonOK = await override()
                } else {
                    daemonOK = await Self.defaultLaunchDaemonAvailable(rootCommand: probes.rootCommand, configuration: configuration)
                }
                if !daemonOK { failures.append("launch daemon") }

                if failures.isEmpty {
                    mode = .elevated
                    elevatedDetails[.rootShell] = "Root shell uid 0 via \(rootResult?.executable ?? "/var/jb")"
                    elevatedDetails[.systemDirectories] = "Guest /var/poki/system <-> \(configuration.systemRoot) (read/write)"
                    elevatedDetails[.systemProcesses] = "Host process list (\(processOutput.split(separator: "\n").count) lines)"
                    elevatedDetails[.systemTools] = "System tools: " + tools.joined(separator: ", ")
                    elevatedDetails[.launchDaemon] = "launchctl system daemons available"
                } else {
                    fallbackReason = "Elevated probes failed: " + failures.joined(separator: ", ")
                }
            }
            if mode == .basic {
                unavailableReason = fallbackReason ?? "Elevated access unavailable"
            }
        } else {
            unavailableReason = "Requires a jailbroken device with elevated access"
        }

        // The system bucket only exists while elevated; falling back clears it.
        router.setSystemRoot(mode == .elevated ? configuration.systemRoot : nil)

        let capabilities = DevicePrivilegeSnapshot.makeCapabilities(
            mode: mode,
            unavailableReason: unavailableReason,
            hardwareSummary: hardware,
            networkSummary: network,
            elevatedDetails: elevatedDetails
        )
        let next = DevicePrivilegeSnapshot(
            mode: mode,
            jailbreakDetected: !evidence.isEmpty,
            jailbreakEvidence: evidence,
            capabilities: capabilities,
            fallbackReason: fallbackReason,
            hardwareSummary: hardware,
            networkSummary: network,
            checkedAt: Date()
        )

        lock.lock()
        _snapshot = next
        lock.unlock()

        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        NSLog("[PokiPrivilege] mode=%@ jailbreak=%@ evidence=%ld fallback=%@",
              mode.rawValue, evidence.isEmpty ? "no" : "yes", evidence.count, fallbackReason ?? "-")
        return next
    }

    // MARK: - Elevated APIs

    /// Runs a shell command through the host root shell while elevated.
    /// Returns `.unsupported` (never fabricated output) in the basic profile.
    func runRootCommand(_ command: String, timeout: TimeInterval? = nil) async -> DevicePrivilegeCommandOutcome {
        guard snapshot.mode == .elevated else {
            return .unsupported(Self.basicUnavailableReason(snapshot))
        }
        let probes = self.probes
        let limit = timeout ?? configuration.commandTimeout
        let result = await Task.detached(priority: .userInitiated) {
            probes.rootCommand(command, limit)
        }.value
        guard let result else {
            return .unsupported("Root command runner is no longer available")
        }
        return .success(result.output, exitCode: result.exitCode, timedOut: result.timedOut)
    }

    /// Host process list (ps), or `.unsupported` in the basic profile.
    func systemProcessList() async -> DevicePrivilegeCommandOutcome {
        guard snapshot.mode == .elevated else {
            return .unsupported(Self.basicUnavailableReason(snapshot))
        }
        let probes = self.probes
        if let override = probes.systemProcessList {
            let output = await override()
            guard let output, !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return .unsupported("System process list is unavailable")
            }
            return .success(output)
        }
        let result = await runRootCommand(Self.processListCommand)
        if result.supported, result.exitCode == 0, !result.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return result
        }
        return .unsupported("System process list is unavailable")
    }

    /// Host system tools available through the elevated shell.
    func systemTools() async -> DevicePrivilegeToolsOutcome {
        guard snapshot.mode == .elevated else {
            return DevicePrivilegeToolsOutcome(supported: false, tools: [], reason: Self.basicUnavailableReason(snapshot))
        }
        let probes = self.probes
        if let override = probes.systemToolsAvailable {
            let tools = await override()
            guard !tools.isEmpty else {
                return DevicePrivilegeToolsOutcome(supported: false, tools: [], reason: "System tools are unavailable")
            }
            return DevicePrivilegeToolsOutcome(supported: true, tools: tools, reason: nil)
        }
        let result = await runRootCommand(Self.systemToolsCommand(configuration.systemToolNames))
        guard result.supported, result.exitCode == 0 else {
            return DevicePrivilegeToolsOutcome(supported: false, tools: [], reason: "System tools are unavailable")
        }
        let tools = Self.parseTools(result.output)
        guard !tools.isEmpty else {
            return DevicePrivilegeToolsOutcome(supported: false, tools: [], reason: "System tools are unavailable")
        }
        return DevicePrivilegeToolsOutcome(supported: true, tools: tools, reason: nil)
    }

    enum LaunchDaemonAction: String, Sendable {
        case list
        case load
        case unload
    }

    /// Manages system launch daemons through launchctl while elevated.
    /// `load`/`unload` require a plist path; `list` needs none.
    func launchDaemon(_ action: LaunchDaemonAction, plistPath: String? = nil) async -> DevicePrivilegeCommandOutcome {
        guard snapshot.mode == .elevated else {
            return .unsupported(Self.basicUnavailableReason(snapshot))
        }
        let command: String
        switch action {
        case .list:
            command = "launchctl list"
        case .load:
            guard let plistPath, plistPath.hasPrefix("/"), !plistPath.contains("\0") else {
                return .unsupported("A launch daemon plist path is required (absolute path)")
            }
            let quoted = Self.shellQuote(plistPath)
            command = "launchctl bootstrap system \(quoted) 2>/dev/null || launchctl load -w \(quoted)"
        case .unload:
            guard let plistPath, plistPath.hasPrefix("/"), !plistPath.contains("\0") else {
                return .unsupported("A launch daemon plist path is required (absolute path)")
            }
            let quoted = Self.shellQuote(plistPath)
            command = "launchctl bootout system \(quoted) 2>/dev/null || launchctl unload -w \(quoted)"
        }
        return await runRootCommand(command, timeout: configuration.probeTimeout * 4)
    }

    private static func basicUnavailableReason(_ snapshot: DevicePrivilegeSnapshot) -> String {
        if let reason = snapshot.fallbackReason { return "\(reason); using basic profile" }
        return "Elevated privileges unavailable in the basic profile"
    }

    // MARK: - Default probes (live device)

    static let jailbreakPaths = [
        "/var/jb",
        "/Applications/Cydia.app",
        "/usr/sbin/sshd",
        "/Library/MobileSubstrate",
        "/var/jb/usr/bin/sileo",
        "/var/jb/Applications/Sileo.app",
        "/var/jb/usr/bin/sshd",
        "/usr/lib/libsubstrate.dylib"
    ]
    static let jailbreakWritablePaths = ["/var/jb", "/Applications", "/usr/bin", "/usr/sbin", "/Library", "/etc"]
    static let jailbreakSchemes = ["cydia", "sileo", "zebra"]

    static func defaultFileExists(_ path: String) -> Bool {
        access(path, F_OK) == 0
    }

    static func defaultSchemeInstalled(_ scheme: String) async -> Bool {
        guard let url = URL(string: "\(scheme)://") else { return false }
        return await MainActor.run {
            UIApplication.shared.canOpenURL(url)
        }
    }

    /// Read-only jailbreak check: stat/access and URL scheme queries only.
    static func detectJailbreakEvidence(
        fileExists: @Sendable (String) -> Bool,
        isWritable: @Sendable (String) -> Bool,
        schemeInstalled: @Sendable (String) async -> Bool
    ) async -> [String] {
        var evidence: [String] = []
        #if targetEnvironment(simulator)
        // The simulator shares the Mac host filesystem, where /bin/bash and
        // /usr/sbin/sshd exist in every ordinary install; skip them so a normal
        // simulator run is never misreported as jailbroken.
        let paths = jailbreakPaths.filter { $0 != "/usr/sbin/sshd" }
        #else
        var paths = jailbreakPaths
        paths.append("/bin/bash")
        #endif
        for path in paths where fileExists(path) {
            evidence.append("path:\(path)")
        }
        for path in jailbreakWritablePaths where isWritable(path) {
            evidence.append("writable:\(path)")
        }
        for scheme in jailbreakSchemes {
            if await schemeInstalled(scheme) {
                evidence.append("scheme:\(scheme)")
            }
        }
        return evidence
    }

    /// Shell command executed to verify root; output must be "0".
    static let uidCommand = "id -u"
    static let processListCommand = "export PATH=/var/jb/usr/bin:/var/jb/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin; ps -ax 2>/dev/null || ps aux 2>/dev/null || ps 2>/dev/null"
    static func systemToolsCommand(_ names: [String]) -> String {
        let list = names.map(shellQuote).joined(separator: " ")
        return "export PATH=/var/jb/usr/bin:/var/jb/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin; for t in \(list); do p=$(command -v \"$t\" 2>/dev/null) && [ -n \"$p\" ] && printf '%s=%s\\n' \"$t\" \"$p\"; done; exit 0"
    }
    static let launchDaemonCommand = "export PATH=/var/jb/usr/bin:/var/jb/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin; launchctl print system >/dev/null 2>&1 || launchctl list >/dev/null 2>&1"

    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func parseTools(_ output: String) -> [String] {
        var tools: [String] = []
        for line in output.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let name = line.split(separator: "=", maxSplits: 1).first.map(String.init) ?? ""
            if !name.isEmpty, !tools.contains(name) { tools.append(name) }
        }
        return tools
    }

    static func defaultSystemDirectoryAccessible(
        rootCommand: @Sendable (String, TimeInterval) -> DevicePrivilegeRootResult?,
        configuration: DevicePrivilegeConfiguration
    ) async -> Bool {
        let root = configuration.systemRoot
        let readCommand: String
        if root == "/" {
            readCommand = "test -r /etc/hosts || test -r /etc/passwd"
        } else {
            readCommand = "test -d \(shellQuote(root)) && test -r \(shellQuote(root + "/etc/hosts"))"
        }
        guard let read = rootCommand(readCommand, configuration.probeTimeout),
              read.exitCode == 0, !read.timedOut else { return false }
        let dir = shellQuote(configuration.systemWriteProbeDirectory)
        let writeCommand = "d=\(dir); f=\"$d/.poki-privilege-probe-$$\"; ( : > \"$f\" ) 2>/dev/null && rm -f \"$f\""
        guard let write = rootCommand(writeCommand, configuration.probeTimeout),
              write.exitCode == 0, !write.timedOut else { return false }
        return true
    }

    static func defaultSystemProcessList(
        rootCommand: @Sendable (String, TimeInterval) -> DevicePrivilegeRootResult?,
        configuration: DevicePrivilegeConfiguration
    ) async -> String? {
        guard let result = rootCommand(processListCommand, configuration.probeTimeout),
              result.exitCode == 0, !result.timedOut else { return nil }
        let output = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        return output.isEmpty ? nil : output
    }

    static func defaultSystemTools(
        rootCommand: @Sendable (String, TimeInterval) -> DevicePrivilegeRootResult?,
        configuration: DevicePrivilegeConfiguration
    ) async -> [String] {
        guard let result = rootCommand(systemToolsCommand(configuration.systemToolNames), configuration.probeTimeout),
              result.exitCode == 0, !result.timedOut else { return [] }
        return parseTools(result.output)
    }

    static func defaultLaunchDaemonAvailable(
        rootCommand: @Sendable (String, TimeInterval) -> DevicePrivilegeRootResult?,
        configuration: DevicePrivilegeConfiguration
    ) async -> Bool {
        guard let result = rootCommand(launchDaemonCommand, configuration.probeTimeout) else { return false }
        return result.exitCode == 0 && !result.timedOut
    }

    // MARK: - Host root shell (posix_spawn with timeout)

    /// Candidate argv prefixes for running a shell command as host root.
    /// geteuid() == 0 runs /bin/sh directly; otherwise /var/jb sh/sudo/su are
    /// tried, then system sudo as a last resort.
    static func rootCommandCandidates() -> [[String]] {
        if geteuid() == 0 {
            return [["/bin/sh", "-c"]]
        }
        return [
            ["/var/jb/usr/bin/sudo", "-n", "/bin/sh", "-c"],
            ["/var/jb/usr/bin/su", "-c"],
            ["/var/jb/usr/bin/sh", "-c"],
            ["/var/jb/bin/sh", "-c"],
            ["/usr/bin/sudo", "-n", "/bin/sh", "-c"]
        ]
    }

    static func defaultRootCommand(_ command: String, timeout: TimeInterval) -> DevicePrivilegeRootResult? {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        var last: DevicePrivilegeRootResult?
        for prefix in rootCommandCandidates() {
            guard let executable = prefix.first, access(executable, X_OK) == 0 else { continue }
            let argv = prefix + [command]
            guard let result = spawnAndWait(argv: argv, timeout: timeout) else { continue }
            last = result
            if trimmed == uidCommand {
                let uid = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
                if result.exitCode == 0 && !result.timedOut && uid == "0" { return result }
                continue
            }
            if result.exitCode == 0 && !result.timedOut { return result }
        }
        return last
    }

    /// Runs argv through posix_spawn, redirecting stdin from /dev/null and
    /// stdout/stderr to a private temp file (no pipe deadlock). The process is
    /// polled until exit or the timeout, then killed with SIGKILL.
    static func spawnAndWait(argv: [String], timeout: TimeInterval) -> DevicePrivilegeRootResult? {
        guard let executable = argv.first else { return nil }
        let outURL = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("poki-privilege-\(UUID().uuidString).log")
        let outPath = outURL.path

        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { return nil }
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, outPath, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        posix_spawn_file_actions_adddup2(&actions, STDOUT_FILENO, STDERR_FILENO)

        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else { return nil }
        defer { posix_spawnattr_destroy(&attributes) }

        let duplicated = argv.map { strdup($0) }
        defer { duplicated.forEach { free($0) } }
        var pointers: [UnsafeMutablePointer<CChar>?] = duplicated.map { $0 }
        pointers.append(nil)

        var pid: pid_t = 0
        let spawnResult = posix_spawn(&pid, executable, &actions, &attributes, &pointers, environ)
        guard spawnResult == 0 else {
            try? FileManager.default.removeItem(at: outURL)
            return nil
        }

        let deadline = Date().addingTimeInterval(max(0.05, timeout))
        var status: Int32 = 0
        var timedOut = false
        var exited = false
        while !exited {
            let waited = waitpid(pid, &status, WNOHANG)
            if waited == pid {
                exited = true
                break
            }
            if waited < 0 {
                exited = true
                break
            }
            if Date() >= deadline {
                timedOut = true
                kill(pid, SIGKILL)
                _ = waitpid(pid, &status, 0)
                exited = true
                break
            }
            usleep(10_000)
        }

        let output = (try? String(contentsOf: outURL, encoding: .utf8)) ?? ""
        try? FileManager.default.removeItem(at: outURL)
        let exitCode: Int32
        if timedOut {
            exitCode = -1
        } else if (status & 0x7f) == 0 {
            exitCode = (status >> 8) & 0xff
        } else {
            exitCode = -1
        }
        return DevicePrivilegeRootResult(output: output, exitCode: exitCode, timedOut: timedOut, executable: executable)
    }

    // MARK: - Basic info probes

    /// CPU, memory, disk and OS description (real device values, no caps).
    static func defaultHardwareSummary() -> String {
        let info = ProcessInfo.processInfo
        let cpu = info.activeProcessorCount
        let memory = ByteCountFormatter.string(fromByteCount: Int64(info.physicalMemory), countStyle: .memory)
        var diskTotal = "unknown"
        var diskFree = "unknown"
        if let values = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]) {
            if let total = values.volumeTotalCapacity {
                diskTotal = ByteCountFormatter.string(fromByteCount: Int64(total), countStyle: .file)
            }
            if let free = values.volumeAvailableCapacityForImportantUsage {
                diskFree = ByteCountFormatter.string(fromByteCount: Int64(free), countStyle: .file)
            }
        }
        return "CPU \(cpu) cores · RAM \(memory) · Disk \(diskTotal) (\(diskFree) free) · \(info.operatingSystemVersionString)"
    }

    /// Network interfaces (non-loopback, up), DNS servers and host name.
    static func defaultNetworkSummary() -> String {
        var names: [String] = []
        var addresses: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&addresses) == 0, let first = addresses {
            defer { freeifaddrs(addresses) }
            for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
                guard let addr = pointer.pointee.ifa_addr else { continue }
                let family = Int32(addr.pointee.sa_family)
                guard family == AF_INET || family == AF_INET6 else { continue }
                let flags = Int32(pointer.pointee.ifa_flags)
                guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0 else { continue }
                let name = String(cString: pointer.pointee.ifa_name)
                if !names.contains(name) { names.append(name) }
            }
        }
        var dns: [String] = []
        if let contents = try? String(contentsOfFile: "/etc/resolv.conf", encoding: .utf8) {
            for line in contents.split(separator: "\n") {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("nameserver") {
                    let parts = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" })
                    if parts.count >= 2, !dns.contains(String(parts[1])) { dns.append(String(parts[1])) }
                }
            }
        }
        let interfaces = names.isEmpty ? "none" : names.joined(separator: ", ")
        let servers = dns.isEmpty ? "system resolver" : dns.joined(separator: ", ")
        return "Interfaces \(interfaces) · DNS \(servers) · Host \(ProcessInfo.processInfo.hostName)"
    }
}
