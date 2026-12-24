import Foundation
import Testing
@testable import ClaudeAccountsUI

/// Answers requests with no network: the path says what comes back.
private final class Answers: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let path = url.lastPathComponent
        let body = Data(repeating: 7, count: path == "big" || path == "lying" ? 5000 : 100)
        let status = path == "missing" ? 404 : path == "broken" ? 500 : 200
        // "lying" sends more than it says, or says nothing.
        let headers = path == "lying" ? [:] : ["Content-Length": "\(body.count)"]
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite struct CappedDownloadTests {
    private func download(_ path: String) async throws -> Data {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Answers.self]
        let url = try #require(URL(string: "https://example.invalid/\(path)"))
        let file = try await CappedDownload(limit: 1000, configuration: configuration).file(at: url)
        defer { try? FileManager.default.removeItem(at: file) }
        return try Data(contentsOf: file)
    }

    @Test func whatIsSmallEnoughIsKept() async throws {
        #expect(try await download("fine") == Data(repeating: 7, count: 100))
    }

    @Test func aMissingPageAndABrokenOneSayWhich() async {
        await #expect(throws: DownloadError.notFound) { _ = try await download("missing") }
        await #expect(throws: DownloadError.failed("GitHub answered with status 500.")) { _ = try await download("broken") }
    }

    @Test func moreThanTheLimitStopsIt() async {
        await #expect(throws: DownloadError.tooLarge) { _ = try await download("big") }
        await #expect(throws: DownloadError.tooLarge) { _ = try await download("lying") }
    }
}
