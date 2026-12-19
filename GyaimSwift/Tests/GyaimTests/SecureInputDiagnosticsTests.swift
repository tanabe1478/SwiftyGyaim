import XCTest

/// Secure Event Input残留診断（issue #85）の純粋ロジック検証。
/// 実際のIsSecureEventInputEnabled/IORegistry呼び出しはOSセッション状態に
/// 依存するため、メッセージ組み立てと再ログ判定のみをテストする。
final class SecureInputDiagnosticsTests: XCTestCase {

    func testMessageDescribesOwnerState() {
        let alive = SecureInputDiagnostics.message(
            for: SecureInputDiagnostics.OwnerInfo(pid: 415, processName: "loginwindow"))
        XCTAssertTrue(alive.contains("pid=415 (loginwindow)"))
        XCTAssertTrue(alive.contains("Ctrl+Cmd+Q"))

        let terminated = SecureInputDiagnostics.message(
            for: SecureInputDiagnostics.OwnerInfo(pid: 840, processName: nil))
        XCTAssertTrue(terminated.contains("pid=840"))
        XCTAssertTrue(terminated.contains("already terminated"))

        let unknown = SecureInputDiagnostics.message(for: nil)
        XCTAssertTrue(unknown.contains("owner unknown"))
        XCTAssertTrue(unknown.contains("Secure Event Input is active"))
    }

    func testShouldLogOnFirstDetectionOwnerChangeOrAfterInterval() {
        // First detection always logs.
        XCTAssertTrue(SecureInputDiagnostics.shouldLog(
            ownerPID: 415, lastLoggedOwnerPID: nil,
            elapsedSinceLastLog: 0, firstDetection: true))
        // Same owner within the interval stays quiet.
        XCTAssertFalse(SecureInputDiagnostics.shouldLog(
            ownerPID: 415, lastLoggedOwnerPID: 415,
            elapsedSinceLastLog: 5, firstDetection: false))
        // Owner change relogs immediately.
        XCTAssertTrue(SecureInputDiagnostics.shouldLog(
            ownerPID: 999, lastLoggedOwnerPID: 415,
            elapsedSinceLastLog: 5, firstDetection: false))
        // Same owner relogs once the interval has passed.
        XCTAssertTrue(SecureInputDiagnostics.shouldLog(
            ownerPID: 415, lastLoggedOwnerPID: 415,
            elapsedSinceLastLog: SecureInputDiagnostics.relogInterval + 1,
            firstDetection: false))
    }

    /// December 2026: loginwindow held Secure Input for two weeks while the user
    /// converted as usual, and "conversion is unavailable" was logged 361 times.
    func testOwnerThatLetsConversionThroughIsReportedOnceThenLeftAlone() {
        func report(owner: pid_t = 410, last: pid_t? = 410, elapsed: TimeInterval = 5, first: Bool = false,
                    _ conversion: SecureInputDiagnostics.Conversion) -> SecureInputDiagnostics.Report {
            SecureInputDiagnostics.report(ownerPID: owner, lastLoggedOwnerPID: last, elapsedSinceLastLog: elapsed,
                                          firstDetection: first, conversion: conversion)
        }
        let later = SecureInputDiagnostics.relogInterval + 1
        XCTAssertEqual(report(last: nil, first: true, .unseen), .active)
        XCTAssertEqual(report(.seen), .working, "a commit went through after the detection")
        XCTAssertEqual(report(elapsed: later, .reported), .quiet)
        XCTAssertEqual(report(elapsed: later, .unseen), .active, "no commit since the last notice: still blocked")
        XCTAssertEqual(report(.unseen), .quiet)
        XCTAssertEqual(report(owner: 999, .reported), .active, "a new owner starts over")
        XCTAssertTrue(SecureInputDiagnostics.workingMessage(
            for: SecureInputDiagnostics.OwnerInfo(pid: 410, processName: "loginwindow")).contains("pid=410"))
    }
}
