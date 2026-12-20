@testable import Poki
import XCTest

/// GA-017: Auto routing keeps ordinary messages (the product name "poki", a bare "var") on
/// Poki Automation and still sends real sandbox/terminal requests to Muse Sandbox.
final class B1BRouterTests: XCTestCase {
    private func routed(_ text: String, active: PokiMode = .poki) -> PokiMode {
        ModeRouting.resolve(preference: .auto, active: active, text: text).mode
    }

    /// The product name and a bare `var` are not sandbox intent; they used to route to Muse.
    func testProductNameAndBareVarStayOnPoki() {
        for text in [
            "poki 打开设置",
            "Poki 帮我记到备忘录",
            "what is var in Swift",
            "解释一下 var 和 let 的区别",
        ] {
            XCTAssertEqual(routed(text), .poki, text)
        }
    }

    /// Real terminal/Linux/file-work intent still routes to Muse.
    func testSandboxIntentStillRoutesToMuse() {
        for text in [
            "在沙箱里 ls",
            "打开终端",
            "运行命令 ls",
            "写个脚本",
            "在 linux 里看看",
            "run python",
            "git status",
            "编译一下",
        ] {
            XCTAssertEqual(routed(text), .muse, text)
        }
    }

    /// Explicit guest paths still count, while the bare words do not.
    func testExplicitVarPathsStillCountAsSandbox() {
        for text in ["ls /var/log", "cat /var/poki/workspace/notes.txt", "cd /var"] {
            XCTAssertTrue(ModeRouting.requestsSandbox(text), text)
        }
        for text in ["poki", "var is a Swift keyword", "/various things"] {
            XCTAssertFalse(ModeRouting.requestsSandbox(text), text)
        }
    }

    /// Fixed modes ignore keywords entirely; only Auto routes by them.
    func testFixedModesIgnoreSandboxKeywords() {
        XCTAssertEqual(ModeRouting.resolve(preference: .poki, active: .poki, text: "在终端运行脚本").mode, .poki)
        XCTAssertEqual(ModeRouting.resolve(preference: .muse, active: .muse, text: "poki 打开设置").mode, .muse)
    }
}