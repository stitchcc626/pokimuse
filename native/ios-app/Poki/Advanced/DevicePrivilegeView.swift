//
//  DevicePrivilegeView.swift
//  Poki
//
//  Settings page: the device's basic (always-on) capabilities and the elevated
//  (jailbroken) capabilities with their fallback reasons. Copy follows the
//  app's three languages (en, zh-Hans, zh-Hant) without adding catalog keys.
//

import Combine
import SwiftUI

struct DevicePrivilegeView: View {
    @State private var snapshot: DevicePrivilegeSnapshot
    @State private var refreshing = false
    @State private var actionBusy = false
    @State private var actionOutput: String?
    @State private var daemonPlistPath = ""
    private let privilege: DevicePrivilege

    init(privilege: DevicePrivilege = .shared) {
        self.privilege = privilege
        _snapshot = State(initialValue: privilege.snapshot)
    }

    var body: some View {
        Form {
            Section {
                LabeledContent {
                    Text(verbatim: DevicePrivilegeCopy.modeName(snapshot.mode))
                } label: {
                    Text(verbatim: DevicePrivilegeCopy.profileLabel)
                }
                    .accessibilityIdentifier("devicePrivilege.mode")
                LabeledContent {
                    Text(verbatim: snapshot.jailbreakDetected ? DevicePrivilegeCopy.yes : DevicePrivilegeCopy.no)
                } label: {
                    Text(verbatim: DevicePrivilegeCopy.jailbreakLabel)
                }
                    .accessibilityIdentifier("devicePrivilege.jailbreakDetected")
                if !snapshot.jailbreakEvidence.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: DevicePrivilegeCopy.evidenceLabel)
                            .font(.allo(.footnote))
                        Text(verbatim: snapshot.jailbreakEvidence.joined(separator: ", "))
                            .font(.allo(.caption))
                            .foregroundStyle(Color(.secondaryLabel))
                    }
                }
                if let reason = snapshot.fallbackReason {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: DevicePrivilegeCopy.fallbackLabel)
                            .font(.allo(.footnote))
                        Text(verbatim: reason)
                            .font(.allo(.caption))
                            .foregroundStyle(Color(.secondaryLabel))
                            .accessibilityIdentifier("devicePrivilege.fallbackReason")
                    }
                }
                Button {
                    refreshNow()
                } label: {
                    HStack {
                        Text(verbatim: DevicePrivilegeCopy.refreshTitle)
                        if refreshing {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(refreshing)
                .accessibilityIdentifier("devicePrivilege.refresh")
            } header: {
                header(DevicePrivilegeCopy.statusSectionTitle)
            } footer: {
                Text(verbatim: DevicePrivilegeCopy.statusFooter)
                    .settingsFooter()
            }

            Section {
                ForEach(snapshot.capabilities.filter { $0.tier == .basic }) { capability in
                    capabilityRow(capability)
                }
            } header: {
                header(DevicePrivilegeCopy.basicSectionTitle)
            } footer: {
                Text(verbatim: DevicePrivilegeCopy.basicFooter)
                    .settingsFooter()
            }

            Section {
                ForEach(snapshot.capabilities.filter { $0.tier == .jailbreak }) { capability in
                    capabilityRow(capability)
                }
            } header: {
                header(DevicePrivilegeCopy.elevatedSectionTitle)
            } footer: {
                Text(verbatim: DevicePrivilegeCopy.elevatedFooter)
                    .settingsFooter()
            }

            Section {
                actionButton(DevicePrivilegeCopy.actionRootID, identifier: "devicePrivilege.action.rootID") {
                    let outcome = await privilege.runRootCommand("id")
                    return DevicePrivilegeCopy.commandText(outcome)
                }
                actionButton(DevicePrivilegeCopy.actionProcesses, identifier: "devicePrivilege.action.processes") {
                    let outcome = await privilege.systemProcessList()
                    return DevicePrivilegeCopy.commandText(outcome)
                }
                actionButton(DevicePrivilegeCopy.actionTools, identifier: "devicePrivilege.action.tools") {
                    let outcome = await privilege.systemTools()
                    if outcome.supported {
                        return outcome.tools.isEmpty ? DevicePrivilegeCopy.noOutput : outcome.tools.joined(separator: "\n")
                    }
                    return DevicePrivilegeCopy.unsupported(outcome.reason)
                }
                actionButton(DevicePrivilegeCopy.actionDaemons, identifier: "devicePrivilege.action.daemons") {
                    let outcome = await privilege.launchDaemon(.list)
                    return DevicePrivilegeCopy.commandText(outcome)
                }
                TextField(DevicePrivilegeCopy.plistPlaceholder, text: $daemonPlistPath)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("devicePrivilege.daemon.path")
                HStack {
                    Button(DevicePrivilegeCopy.actionLoadDaemon) {
                        let path = daemonPlistPath.trimmingCharacters(in: .whitespacesAndNewlines)
                        performAction(DevicePrivilegeCopy.actionLoadDaemon) {
                            let outcome = await privilege.launchDaemon(.load, plistPath: path)
                            return DevicePrivilegeCopy.commandText(outcome)
                        }
                    }
                    .disabled(daemonPlistPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("devicePrivilege.action.loadDaemon")
                    Spacer()
                    Button(DevicePrivilegeCopy.actionUnloadDaemon) {
                        let path = daemonPlistPath.trimmingCharacters(in: .whitespacesAndNewlines)
                        performAction(DevicePrivilegeCopy.actionUnloadDaemon) {
                            let outcome = await privilege.launchDaemon(.unload, plistPath: path)
                            return DevicePrivilegeCopy.commandText(outcome)
                        }
                    }
                    .disabled(daemonPlistPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("devicePrivilege.action.unloadDaemon")
                }
            } header: {
                header(DevicePrivilegeCopy.actionsSectionTitle)
            } footer: {
                Text(verbatim: DevicePrivilegeCopy.actionsFooter)
                    .settingsFooter()
            }

            if let actionOutput {
                Section {
                    Text(verbatim: actionOutput)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("devicePrivilege.action.output")
                } header: {
                    header(DevicePrivilegeCopy.outputSectionTitle)
                }
            }

            if let hardware = snapshot.hardwareSummary {
                Section {
                    Text(verbatim: hardware)
                        .font(.allo(.footnote))
                        .foregroundStyle(Color(.secondaryLabel))
                        .accessibilityIdentifier("devicePrivilege.hardware")
                    if let network = snapshot.networkSummary {
                        Text(verbatim: network)
                            .font(.allo(.footnote))
                            .foregroundStyle(Color(.secondaryLabel))
                            .accessibilityIdentifier("devicePrivilege.network")
                    }
                } header: {
                    header(DevicePrivilegeCopy.infoSectionTitle)
                }
            }
        }
        .settingsPage()
        .navigationTitle(Text(verbatim: DevicePrivilegeCopy.title))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            snapshot = await privilege.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: DevicePrivilege.didChangeNotification)) { _ in
            snapshot = privilege.snapshot
        }
    }

    private func refreshNow() {
        guard !refreshing else { return }
        refreshing = true
        Task {
            let next = await privilege.refresh()
            await MainActor.run {
                snapshot = next
                refreshing = false
            }
        }
    }

    private func actionButton(_ title: String, identifier: String, _ work: @escaping @Sendable () async -> String) -> some View {
        Button {
            performAction(title, work)
        } label: {
            HStack {
                Text(verbatim: title)
                if actionBusy {
                    Spacer()
                    ProgressView()
                }
            }
        }
        .disabled(actionBusy)
        .accessibilityIdentifier(identifier)
    }

    /// Runs a production DevicePrivilege API off the main thread and shows its real result
    /// (or the explicit unsupported/fallback reason).
    private func performAction(_ title: String, _ work: @escaping @Sendable () async -> String) {
        guard !actionBusy else { return }
        actionBusy = true
        Task {
            let text = await work()
            await MainActor.run {
                actionOutput = title + "\n" + text
                actionBusy = false
            }
        }
    }

    private func capabilityRow(_ capability: DevicePrivilegeSnapshot.Capability) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: capability.available ? "checkmark.circle.fill" : "xmark.circle")
                .foregroundStyle(capability.available ? Color.green : Color(.tertiaryLabel))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: DevicePrivilegeCopy.capabilityTitle(capability.id))
                if let detail = capability.detail, !detail.isEmpty {
                    Text(verbatim: detail)
                        .font(.allo(.caption))
                        .foregroundStyle(Color(.secondaryLabel))
                }
            }
            Spacer(minLength: 0)
            Text(verbatim: capability.available ? DevicePrivilegeCopy.available : DevicePrivilegeCopy.unavailable)
                .font(.allo(.caption))
                .foregroundStyle(capability.available ? Color.green : Color(.secondaryLabel))
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("devicePrivilege.capability.\(capability.id.rawValue)")
    }

    private func header(_ text: String) -> some View {
        Text(verbatim: text).textCase(nil).settingsHeader()
    }
}

/// Copy for the Device Capabilities page and its row in the Jailbreak page.
/// Follows the app's three languages.
enum DevicePrivilegeCopy {
    private static func pick(_ zhHans: String, _ zhHant: String, _ en: String) -> String {
        let language = AppLocalization.language
        if language.hasPrefix("zh-Hant") { return zhHant }
        if language.hasPrefix("zh") { return zhHans }
        return en
    }

    static var title: String { pick("能力与权限", "能力與權限", "Device Capabilities") }
    static var rowTitle: String { pick("能力与权限", "能力與權限", "Device Capabilities") }
    static var rowCaption: String {
        pick("基础沙箱能力与越狱增强状态", "基礎沙箱能力與越獄增強狀態", "Basic sandbox capabilities and jailbreak enhancements")
    }
    static var profileLabel: String { pick("当前配置", "目前設定檔", "Profile") }
    static var jailbreakLabel: String { pick("越狱检测", "越獄偵測", "Jailbreak detected") }
    static var yes: String { pick("是", "是", "Yes") }
    static var no: String { pick("否", "否", "No") }
    static var evidenceLabel: String { pick("检测依据", "偵測依據", "Evidence") }
    static var fallbackLabel: String { pick("回退原因", "回退原因", "Fallback reason") }
    static var refreshTitle: String { pick("重新检测", "重新偵測", "Check Again") }
    static var statusSectionTitle: String { pick("权限状态", "權限狀態", "Privilege Status") }
    static var statusFooter: String {
        pick(
            "基础能力始终开启；越狱增强只在检测到越狱且所有核心探测通过时启用，任一探测失败都会自动回退到基础能力，应用不会崩溃。",
            "基礎能力始終開啟；越獄增強只在偵測到越獄且所有核心探測通過時啟用，任一探測失敗都會自動回退到基礎能力，應用不會崩潰。",
            "Basic capabilities are always on. Jailbreak enhancements turn on only when a jailbreak is detected and every core probe passes; any failure falls back to basic automatically without crashing."
        )
    }
    static var basicSectionTitle: String { pick("基础能力", "基礎能力", "Basic Capabilities") }
    static var basicFooter: String {
        pick(
            "无论是否越狱都开启：guest root、apk 与软件源、按需编译工具、后台常驻、本地端口、App 容器与 Files 共享目录读写、网络与硬件信息探测，且不设应用层进程数/内存/磁盘上限。",
            "無論是否越獄都開啟：guest root、apk 與軟體源、按需編譯工具、背景常駐、本機連接埠、App 容器與 Files 共享目錄讀寫、網路與硬體資訊探測，且不設應用層程序數/記憶體/磁碟上限。",
            "Always on, jailbroken or not: guest root, apk and repositories, on-demand build tools, background execution, local ports, app container and Files-shared Documents read/write, network and hardware probing, with no app-level process, memory or disk caps."
        )
    }
    static var elevatedSectionTitle: String { pick("越狱增强", "越獄增強", "Jailbreak Enhancements") }
    static var elevatedFooter: String {
        pick(
            "需要设备越狱并取得宿主 root；任一项不可用时明确显示为不可用，系统目录路由会完整回退，只保留基础能力。",
            "需要裝置越獄並取得宿主 root；任一項不可用時明確顯示為不可用，系統目錄路由會完整回退，只保留基礎能力。",
            "Requires a jailbroken device with host root. Anything unavailable is reported as unavailable, and system-directory routing falls back completely to the basic profile."
        )
    }
    static var infoSectionTitle: String { pick("设备信息", "裝置資訊", "Device Info") }
    static var actionsSectionTitle: String { pick("高权限操作", "高權限操作", "Elevated Actions") }
    static var actionsFooter: String {
        pick(
            "这些按钮直接调用生产接口：执行宿主 root id、列系统进程、列系统工具、列/加载/卸载 launchd 守护进程。基础模式下会明确返回不可用原因，不会伪造结果。",
            "這些按鈕直接呼叫正式介面：執行宿主 root id、列出系統程序、列出系統工具、列出/載入/卸載 launchd 守護程序。基礎模式下會明確回傳不可用原因，不會偽造結果。",
            "These buttons call the production APIs directly: run host root id, list host processes, list host tools, and list/load/unload launchd daemons. In the basic profile they return an explicit unavailable reason rather than fabricated output."
        )
    }
    static var actionRootID: String { pick("执行 root id", "執行 root id", "Run root id") }
    static var actionProcesses: String { pick("列出系统进程", "列出系統程序", "List system processes") }
    static var actionTools: String { pick("列出系统工具", "列出系統工具", "List system tools") }
    static var actionDaemons: String { pick("列出守护进程", "列出守護程序", "List launch daemons") }
    static var actionLoadDaemon: String { pick("加载守护进程", "載入守護程序", "Load daemon") }
    static var actionUnloadDaemon: String { pick("卸载守护进程", "卸載守護程序", "Unload daemon") }
    static var plistPlaceholder: String { pick("launchd plist 绝对路径", "launchd plist 絕對路徑", "Absolute path to launchd plist") }
    static var outputSectionTitle: String { pick("执行结果", "執行結果", "Result") }
    static var noOutput: String { pick("(无输出)", "(無輸出)", "(no output)") }
    static func unsupported(_ reason: String?) -> String {
        pick("不可用：\(reason ?? "需要越狱高权限")", "不可用：\(reason ?? "需要越獄高權限")", "Unsupported: \(reason ?? "requires elevated jailbroken access")")
    }
    static func commandText(_ outcome: DevicePrivilegeCommandOutcome) -> String {
        guard outcome.supported else { return unsupported(outcome.reason) }
        let body = outcome.output.trimmingCharacters(in: .whitespacesAndNewlines)
        return "exit_code: \(outcome.exitCode)\n" + (body.isEmpty ? noOutput : outcome.output)
    }
    static var available: String { pick("可用", "可用", "Available") }
    static var unavailable: String { pick("不可用", "不可用", "Unavailable") }

    static func modeName(_ mode: DevicePrivilegeSnapshot.Mode) -> String {
        switch mode {
        case .basic: return pick("基础模式", "基礎模式", "Basic")
        case .elevated: return pick("越狱增强", "越獄增強", "Elevated")
        }
    }

    static func capabilityTitle(_ id: DevicePrivilegeSnapshot.CapabilityID) -> String {
        switch id {
        case .guestRoot: return pick("Guest root (uid 0)", "Guest root (uid 0)", "Guest root (uid 0)")
        case .packageManager: return pick("apk 包管理", "apk 套件管理", "apk package manager")
        case .buildTools: return pick("编译工具（build-base/git）", "編譯工具（build-base/git）", "Build tools (build-base/git)")
        case .backgroundExecution: return pick("后台常驻", "背景常駐", "Background execution")
        case .localPorts: return pick("本地端口与 socket", "本機連接埠與 socket", "Local ports and sockets")
        case .appContainer: return pick("App 容器读写", "App 容器讀寫", "App container read/write")
        case .filesShared: return pick("Files 共享目录读写", "Files 共享目錄讀寫", "Files-shared Documents read/write")
        case .networkInfo: return pick("网络接口与 DNS", "網路介面與 DNS", "Network interfaces and DNS")
        case .hardwareInfo: return pick("硬件信息（CPU/内存/磁盘）", "硬體資訊（CPU/記憶體/磁碟）", "Hardware info (CPU/memory/disk)")
        case .unlimitedResources: return pick("无应用层资源上限", "無應用層資源上限", "No app-level resource caps")
        case .rootShell: return pick("宿主 root Shell", "宿主 root Shell", "Host root shell")
        case .systemDirectories: return pick("系统目录读写", "系統目錄讀寫", "System directories read/write")
        case .systemProcesses: return pick("系统进程列表", "系統程序列表", "System process list")
        case .systemTools: return pick("系统工具", "系統工具", "System tools")
        case .launchDaemon: return pick("launchd 守护进程", "launchd 守護程序", "Launch daemons")
        }
    }
}
