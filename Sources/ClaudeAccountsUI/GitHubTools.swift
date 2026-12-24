import Foundation
import ClaudeAccountsCore

/// What a download can come to, in words for the person.
public enum DownloadError: LocalizedError, Equatable, Sendable {
    case notFound
    case tooLarge
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .notFound: "GitHub has nothing at that link. A private repository cannot be read."
        case .tooLarge: "That repository is too large to look inside."
        case .failed(let why): "It could not be downloaded. \(why)"
        }
    }
}

/// How "Add from GitHub" reaches the network and Claude Code. Tests pass their own; only the real app passes `.system`.
public struct GitHubTools: Sendable {
    /// Downloads an archive into a file the caller then owns.
    public var download: @Sendable (_ url: URL) async throws -> URL
    public var findClaude: @Sendable (_ home: URL) -> String?
    public var runClaude: @Sendable (_ program: String, _ arguments: [String], _ environment: [String: String]) async -> ClaudeAnswer

    public init(
        download: @escaping @Sendable (URL) async throws -> URL,
        findClaude: @escaping @Sendable (URL) -> String?,
        runClaude: @escaping @Sendable (String, [String], [String: String]) async -> ClaudeAnswer
    ) {
        self.download = download
        self.findClaude = findClaude
        self.runClaude = runClaude
    }

    /// No network and no Claude Code.
    public static let none = GitHubTools(
        download: { _ in throw DownloadError.failed("Downloads are off here.") },
        findClaude: { _ in nil },
        runClaude: { _, _, _ in ClaudeAnswer(ok: false, message: "Claude Code is not run here.") }
    )

    public static let system = GitHubTools(
        download: { try await CappedDownload(limit: 50_000_000).file(at: $0) },
        findClaude: { ClaudeAccountsCore.findClaude(home: $0) },
        runClaude: { program, arguments, environment in
            // It waits for the program, so it gets a thread of its own.
            await withCheckedContinuation { next in
                DispatchQueue.global(qos: .userInitiated).async {
                    next.resume(returning: runClaudeProgram(program, arguments, environment: environment))
                }
            }
        }
    )
}

/// One download that stops as soon as it is larger than `limit`. Its own session, with nothing kept between uses.
/// The delegate calls arrive one after another, so the state needs no lock.
final class CappedDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let limit: Int
    private let configuration: URLSessionConfiguration
    private let to = FileManager.default.temporaryDirectory.appendingPathComponent("claudock-download-\(UUID().uuidString).tar.gz")
    private var handle: FileHandle?
    private var count = 0
    private var failure: DownloadError?
    private var continuation: CheckedContinuation<URL, Error>?

    init(limit: Int, configuration: URLSessionConfiguration = .ephemeral) {
        self.limit = limit
        self.configuration = configuration
    }

    func file(at url: URL) async throws -> URL {
        guard FileManager.default.createFile(atPath: to.path, contents: nil), let handle = try? FileHandle(forWritingTo: to) else {
            throw DownloadError.failed("There was nowhere to put it.")
        }
        self.handle = handle
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        let task = session.dataTask(with: URLRequest(url: url, timeoutInterval: 30))
        defer { session.finishTasksAndInvalidate() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { next in
                continuation = next
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 {
            failure = .notFound
        } else if status != 200 {
            failure = .failed("GitHub answered with status \(status).")
        } else if response.expectedContentLength > Int64(limit) {
            failure = .tooLarge
        }
        completionHandler(failure == nil ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        count += data.count
        if count > limit {
            failure = .tooLarge
        } else {
            do { try handle?.write(contentsOf: data) } catch { failure = .failed(error.localizedDescription) }
        }
        if failure != nil { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        try? handle?.close()
        let next = continuation
        continuation = nil
        if let failure = failure ?? error.map({ .failed($0.localizedDescription) }) {
            try? FileManager.default.removeItem(at: to)
            next?.resume(throwing: failure)
        } else {
            next?.resume(returning: to)
        }
    }
}
