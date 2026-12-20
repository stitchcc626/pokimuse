import XCTest
@testable import Poki

/// Batch 0 regression tests for GA-013: command output has to stay bounded
/// while it is still being produced, not only after the command finished.
final class B0HTests: XCTestCase {

    // MARK: - LinuxOutputCollector (LinuxShellExecutor.swift)

    func testCollectorKeepsShortOutputIntact() {
        var collector = LinuxOutputCollector()
        collector.append("hello\n")
        collector.append("world\n")
        XCTAssertEqual(collector.joined(), "hello\nworld\n")
        XCTAssertEqual(collector.keptBytes, 12)
        XCTAssertEqual(collector.omittedBytes, 0)
    }

    func testCollectorIgnoresEmptyChunks() {
        var collector = LinuxOutputCollector(budget: 16)
        collector.append("")
        XCTAssertEqual(collector.joined(), "")
        XCTAssertEqual(collector.keptBytes, 0)
    }

    func testCollectorBoundsAFloodAndKeepsHeadAndTail() {
        var collector = LinuxOutputCollector(budget: 1024)
        let chunk = String(repeating: "x", count: 99) + "\n" // 100 bytes
        for _ in 0..<100 { collector.append(chunk) }          // 10 000 bytes

        XCTAssertLessThanOrEqual(collector.keptBytes, 1024)
        XCTAssertEqual(collector.omittedBytes, 10_000 - collector.keptBytes)

        let joined = collector.joined()
        XCTAssertTrue(joined.hasPrefix("xxx"), "the head of the output survives")
        XCTAssertTrue(joined.hasSuffix(chunk), "the tail of the output survives")
        XCTAssertTrue(joined.contains("truncated"))
    }

    func testCollectorBoundsOneHugeChunk() {
        var collector = LinuxOutputCollector(budget: 4096)
        collector.append(String(repeating: "ab", count: 500_000)) // 1 MB

        XCTAssertLessThanOrEqual(collector.keptBytes, 4096)
        XCTAssertGreaterThan(collector.omittedBytes, 0)
        XCTAssertTrue(collector.joined().hasSuffix(String(repeating: "ab", count: 100)))
        XCTAssertLessThanOrEqual(collector.joined().utf8.count, 4096 + 64)
    }

    func testCollectorNeverSplitsAUTF8Scalar() {
        for budget in [7, 8, 64, 65, 129] {
            var collector = LinuxOutputCollector(budget: budget)
            collector.append(String(repeating: "中🙂é", count: 500))
            let joined = collector.joined()
            XCTAssertLessThanOrEqual(collector.keptBytes, budget, "budget \(budget)")
            XCTAssertFalse(joined.unicodeScalars.contains { $0.value == 0xFFFD },
                           "no replacement character at budget \(budget)")
        }
    }

    func testCollectorKeepsEverythingAtExactlyTheBudget() {
        var collector = LinuxOutputCollector(budget: 32)
        let text = String(repeating: "a", count: 32)
        collector.append(text)
        XCTAssertEqual(collector.joined(), text)
        XCTAssertEqual(collector.omittedBytes, 0)
    }

    func testDefaultBudgetMatchesTheSandboxOutputLimit() {
        XCTAssertEqual(LinuxOutputCollector.defaultBudget, 64 * 1024)
    }
}
