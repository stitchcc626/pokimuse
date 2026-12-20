// MuseSandboxStatusBarTests.swift — pokimuse
// Unit tests for the Muse status strip's pure presenter/summary: idle and running copy, the
// runtime-live over legacy fallback priority, readiness states, the elapsed accessibility
// value, and returning to idle after finishActivity. No SwiftUI rendering is required.
import XCTest
@testable import Poki

@MainActor
final class MuseSandboxStatusBarTests: XCTestCase {
    private func copy(_ en: String, _ zhHans: String, _ zhHant: String) -> String {
        ModeCopy.text(en: en, zhHans: zhHans, zhHant: zhHant)
    }

    private var idleHeadline: String {
        copy("Muse Sandbox · iSH Linux", "Muse 沙箱 · iSH Linux", "Muse 沙箱 · iSH Linux")
    }

    private var readyDetail: String {
        copy("Alpine Linux ready · /var/poki/workspace",
             "Alpine Linux 已就绪 · /var/poki/workspace",
             "Alpine Linux 已就緒 · /var/poki/workspace")
    }

    // MARK: Idle / readiness

    func testReadyIdleSummaryShowsSandboxNameReadinessAndWorkspace() {
        let runtime = MuseSandboxRuntime(readiness: .ready)
        let summary = MuseSandboxStatusPresenter.summary(
            runtime: runtime, fallbackTitle: nil, now: Date(timeIntervalSince1970: 1_000))

        XCTAssertFalse(summary.isRunning)
        XCTAssertNil(summary.toolTitle)
        XCTAssertNil(summary.startedAt)
        XCTAssertEqual(summary.headline, idleHeadline)
        XCTAssertEqual(summary.detail, readyDetail)
        XCTAssertTrue(summary.detail.contains("/var/poki/workspace"))
        XCTAssertEqual(MuseSandboxRuntime.workspacePath, "/var/poki/workspace")
        XCTAssertTrue(summary.accessibilityValue.contains("/var/poki/workspace"))
        if AppLocalization.language.hasPrefix("zh") {
            XCTAssertTrue(summary.headline.contains("Muse 沙箱"))
            XCTAssertTrue(summary.detail.contains("Alpine Linux 已就绪"))
        }
    }

    func testRootfsInstalledDetailNamesInstalledRootfs() {
        let runtime = MuseSandboxRuntime(readiness: .rootfsInstalled)
        let summary = MuseSandboxStatusPresenter.summary(runtime: runtime, fallbackTitle: nil)

        XCTAssertFalse(summary.isRunning)
        XCTAssertEqual(summary.detail, copy("Alpine rootfs installed · /var/poki/workspace",
                                             "Alpine rootfs 已安装 · /var/poki/workspace",
                                             "Alpine rootfs 已安裝 · /var/poki/workspace"))
        XCTAssertTrue(summary.detail.contains("/var/poki/workspace"))
        if AppLocalization.language.hasPrefix("zh-Hans") {
            XCTAssertTrue(summary.detail.contains("Alpine rootfs 已安装"))
        }
    }

    func testNotInstalledDetailSaysFirstUsePreparesAlpineLinux() {
        let runtime = MuseSandboxRuntime(readiness: .notInstalled)
        let summary = MuseSandboxStatusPresenter.summary(runtime: runtime, fallbackTitle: nil)

        XCTAssertFalse(summary.isRunning)
        XCTAssertEqual(summary.detail, copy("First use prepares Alpine Linux · /var/poki/workspace",
                                             "首次使用会准备 Alpine Linux · /var/poki/workspace",
                                             "首次使用會準備 Alpine Linux · /var/poki/workspace"))
        XCTAssertTrue(summary.detail.contains("/var/poki/workspace"))
        if AppLocalization.language.hasPrefix("zh-Hans") {
            XCTAssertTrue(summary.detail.contains("首次使用会准备 Alpine Linux"))
        }
    }

    // MARK: Running activity

    func testRunningSummaryShowsToolTitleSpinnerStateElapsedAndKeepsReadinessDetail() {
        let start = Date(timeIntervalSince1970: 10_000)
        let runtime = MuseSandboxRuntime(readiness: .ready)
        runtime.startActivity(title: "运行测试并收集输出", toolName: "shell_execute", at: start)
        let summary = MuseSandboxStatusPresenter.summary(
            runtime: runtime, fallbackTitle: nil, now: start.addingTimeInterval(24.4))

        XCTAssertTrue(summary.isRunning)
        XCTAssertEqual(summary.headline, "运行测试并收集输出")
        XCTAssertEqual(summary.toolTitle, "运行测试并收集输出")
        XCTAssertEqual(summary.startedAt, start)
        XCTAssertEqual(summary.detail, readyDetail)
        XCTAssertTrue(summary.detail.contains("/var/poki/workspace"))
        XCTAssertTrue(summary.accessibilityValue.contains("运行测试并收集输出"))
        XCTAssertTrue(summary.accessibilityValue.contains("/var/poki/workspace"))
        XCTAssertTrue(summary.accessibilityValue.contains("24s"))
    }

    func testRunningSummaryKeepsReadinessWhenRootfsNotReady() {
        let start = Date(timeIntervalSince1970: 20_000)
        let runtime = MuseSandboxRuntime(readiness: .notInstalled)
        runtime.startActivity(title: "读取文件", toolName: "file_read", at: start)
        let summary = MuseSandboxStatusPresenter.summary(runtime: runtime, fallbackTitle: nil, now: start)

        XCTAssertTrue(summary.isRunning)
        XCTAssertEqual(summary.headline, "读取文件")
        XCTAssertEqual(summary.detail, copy("First use prepares Alpine Linux · /var/poki/workspace",
                                             "首次使用会准备 Alpine Linux · /var/poki/workspace",
                                             "首次使用會準備 Alpine Linux · /var/poki/workspace"))
        XCTAssertTrue(summary.accessibilityValue.contains("/var/poki/workspace"))
        XCTAssertTrue(summary.accessibilityValue.contains("0s"))
    }

    func testLiveRuntimeActivityTakesPrecedenceOverLegacyFallbackTitle() {
        let start = Date(timeIntervalSince1970: 30_000)
        let runtime = MuseSandboxRuntime(readiness: .ready)
        runtime.startActivity(title: "实时标题", toolName: "file_write", at: start)
        let summary = MuseSandboxStatusPresenter.summary(
            runtime: runtime, fallbackTitle: "旧版标题", now: start.addingTimeInterval(3))

        XCTAssertEqual(summary.headline, "实时标题")
        XCTAssertEqual(summary.toolTitle, "实时标题")
        XCTAssertEqual(summary.startedAt, start)
        XCTAssertFalse(summary.headline.contains("旧版标题"))
        XCTAssertTrue(summary.accessibilityValue.contains("实时标题"))
        XCTAssertTrue(summary.accessibilityValue.contains("3s"))
    }

    func testLegacyFallbackTitleRunsWithoutStartedAtTimer() {
        let runtime = MuseSandboxRuntime(readiness: .rootfsInstalled)
        let summary = MuseSandboxStatusPresenter.summary(runtime: runtime, fallbackTitle: "  整理工作区文件  ")

        XCTAssertTrue(summary.isRunning)
        XCTAssertEqual(summary.headline, "整理工作区文件")
        XCTAssertEqual(summary.toolTitle, "整理工作区文件")
        XCTAssertNil(summary.startedAt, "Legacy fallback has no start time, so the timer is hidden")
        XCTAssertEqual(summary.detail, copy("Alpine rootfs installed · /var/poki/workspace",
                                             "Alpine rootfs 已安装 · /var/poki/workspace",
                                             "Alpine rootfs 已安裝 · /var/poki/workspace"))
        XCTAssertTrue(summary.accessibilityValue.contains("整理工作区文件"))
        XCTAssertTrue(summary.accessibilityValue.contains("/var/poki/workspace"))
    }

    func testBlankLegacyFallbackTitleIsTreatedAsIdle() {
        let runtime = MuseSandboxRuntime(readiness: .ready)
        let blanks: [String?] = [nil, "", "   \n  "]
        for blank in blanks {
            let summary = MuseSandboxStatusPresenter.summary(runtime: runtime, fallbackTitle: blank)
            XCTAssertFalse(summary.isRunning)
            XCTAssertNil(summary.toolTitle)
            XCTAssertNil(summary.startedAt)
            XCTAssertEqual(summary.headline, idleHeadline)
        }
    }

    // MARK: Activity lifecycle

    func testFinishActivityReturnsSummaryToIdle() {
        let start = Date(timeIntervalSince1970: 40_000)
        let runtime = MuseSandboxRuntime(readiness: .ready)
        let token = runtime.startActivity(title: "构建项目", toolName: "shell_execute", at: start)
        let running = MuseSandboxStatusPresenter.summary(runtime: runtime, fallbackTitle: nil, now: start.addingTimeInterval(5))
        XCTAssertTrue(running.isRunning)
        XCTAssertEqual(running.headline, "构建项目")

        runtime.finishActivity(token: token, at: start.addingTimeInterval(6))
        let idle = MuseSandboxStatusPresenter.summary(runtime: runtime, fallbackTitle: nil, now: start.addingTimeInterval(7))
        XCTAssertFalse(idle.isRunning)
        XCTAssertNil(idle.toolTitle)
        XCTAssertNil(idle.startedAt)
        XCTAssertEqual(idle.headline, idleHeadline)
        XCTAssertEqual(idle.detail, readyDetail)
        XCTAssertFalse(idle.accessibilityValue.contains("构建项目"))
        XCTAssertTrue(idle.accessibilityValue.contains("/var/poki/workspace"))
    }

    func testFinishActivityFallsBackToLegacyTitleWhileStillPresent() {
        let start = Date(timeIntervalSince1970: 50_000)
        let runtime = MuseSandboxRuntime(readiness: .ready)
        let token = runtime.startActivity(title: "执行命令", toolName: "shell_execute", at: start)
        runtime.finishActivity(token: token, at: start.addingTimeInterval(1))
        let summary = MuseSandboxStatusPresenter.summary(runtime: runtime, fallbackTitle: "残留标题", now: start.addingTimeInterval(2))

        XCTAssertTrue(summary.isRunning)
        XCTAssertEqual(summary.headline, "残留标题")
        XCTAssertNil(summary.startedAt)
    }

    // MARK: On-demand idle strip

    func testIdleStripStartsCollapsedExpandsOnFirstTapAndOpensTerminalOnSecondTap() {
        let runtime = MuseSandboxRuntime(readiness: .ready)
        // Idle + collapsed: one thin line, no readiness detail, no trailing terminal capsule.
        XCTAssertFalse(MuseSandboxStatusPresenter.showsFullStrip(isRunning: false, idleExpanded: false))
        XCTAssertFalse(MuseSandboxStatusPresenter.showsTerminalButton(isRunning: false, idleExpanded: false))
        XCTAssertFalse(MuseSandboxStatusPresenter.idleTapOpensTerminal(isRunning: false, idleExpanded: false),
                       "First tap expands the card instead of opening the terminal")
        // Idle + expanded: full card with readiness/workspace detail and a terminal button;
        // tapping the main status area again opens the live terminal.
        XCTAssertTrue(MuseSandboxStatusPresenter.showsFullStrip(isRunning: false, idleExpanded: true))
        XCTAssertTrue(MuseSandboxStatusPresenter.showsTerminalButton(isRunning: false, idleExpanded: true))
        XCTAssertTrue(MuseSandboxStatusPresenter.idleTapOpensTerminal(isRunning: false, idleExpanded: true))
        // Running: always the full card with the terminal button and terminal-opening tap.
        XCTAssertTrue(MuseSandboxStatusPresenter.showsFullStrip(isRunning: true, idleExpanded: false))
        XCTAssertTrue(MuseSandboxStatusPresenter.showsTerminalButton(isRunning: true, idleExpanded: false))
        XCTAssertTrue(MuseSandboxStatusPresenter.idleTapOpensTerminal(isRunning: true, idleExpanded: false))
        XCTAssertEqual(MuseSandboxStatusPresenter.idleShortHeadline(),
                       copy("Muse Sandbox", "Muse 沙箱", "Muse 沙箱"))
        XCTAssertEqual(MuseSandboxStatusPresenter.collapseTitle(),
                       copy("Collapse", "收起", "收起"))
        // The collapsed strip still announces the full idle readiness to VoiceOver.
        let summary = MuseSandboxStatusPresenter.summary(runtime: runtime, fallbackTitle: nil)
        XCTAssertTrue(summary.accessibilityValue.contains("/var/poki/workspace"))
        XCTAssertFalse(summary.isRunning)
    }
}
