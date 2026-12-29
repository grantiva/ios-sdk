import XCTest
@testable import Grantiva

final class InstallReporterTests: XCTestCase {
    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var _sent: [String] = []
        private var _isDone = false
        var sent: [String] { lock.withLock { _sent } }
        var isDone: Bool { lock.withLock { _isDone } }
        func send(_ value: String) { lock.withLock { _sent.append(value) } }
        func markDone() { lock.withLock { _isDone = true } }
    }

    private struct Offline: Error {}

    private func reporter(_ log: Log, age: TimeInterval?, fails: Bool = false) -> InstallReporter {
        InstallReporter(
            download: { age.map { .init(signedTransaction: "signed", date: Date().addingTimeInterval(-$0)) } },
            isDone: { log.isDone },
            markDone: { log.markDone() },
            send: { if fails { throw Offline() } else { log.send($0) } }
        )
    }

    func testAFirstDownloadIsReportedOnce() async {
        let log = Log()
        let reporter = reporter(log, age: 60)
        await reporter.report()
        await reporter.report()
        XCTAssertEqual(log.sent, ["signed"])
    }

    func testPeopleWhoHadTheAppSendNothing() async {
        let log = Log()
        await reporter(log, age: 8 * 24 * 3600).report()
        XCTAssertEqual(log.sent, [])
        XCTAssertTrue(log.isDone)
    }

    func testTestBuildsSendNothing() async {
        let log = Log()
        await reporter(log, age: nil).report()
        XCTAssertEqual(log.sent, [])
        XCTAssertFalse(log.isDone)
    }

    func testAFailedReportIsTriedAgain() async {
        let log = Log()
        await reporter(log, age: 60, fails: true).report()
        XCTAssertFalse(log.isDone)
        await reporter(log, age: 60).report()
        XCTAssertEqual(log.sent, ["signed"])
    }

    func testTheRequest() async throws {
        StubURLProtocol.reset()
        defer { StubURLProtocol.reset() }
        StubURLProtocol.enqueue(.json(#"{"isNew":true}"#))
        let configuration = GrantivaConfiguration(baseURL: "https://api.grantiva.io", retryAttempts: 1, retryBaseDelay: 0.01, apiKey: nil)
        let transport = AuthenticatedTransport(
            configuration: configuration, teamId: "TEAM123", getToken: { "jwt-token" }, refreshToken: nil,
            session: StubURLProtocol.makeSession())
        try await InstallAPIClient(configuration: configuration, transport: transport).report("signed")
        let request = try XCTUnwrap(StubURLProtocol.requests.first)
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.url?.path, "/api/v1/installs")
        XCTAssertEqual(request.header("Authorization"), "Bearer jwt-token")
        XCTAssertEqual(request.bodyJSON?["appTransaction"] as? String, "signed")
    }
}
