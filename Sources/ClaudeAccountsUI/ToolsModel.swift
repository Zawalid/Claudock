import Foundation
import Observation
import ClaudeAccountsCore

/// The two tools of the Settings page: the health check (the engine's `doctor`, read only) and installing the command
/// line tool (the engine's `install-cli`, shown as a dry run first). The model runs the engine; the views only show it.
@MainActor
@Observable
public final class ToolsModel {
    /// What the open dialog shows.
    public enum Report: Equatable, Sendable {
        case health(lines: [String])
        case installPreview(lines: [String], refused: Bool)
        case installed(lines: [String])
    }

    public private(set) var report: Report?
    public private(set) var isWorking = false

    @ObservationIgnored private let dependencies: AppDependencies
    /// `<app>/Contents/Helpers/claude-accounts`, the file the link must point to. Nil when this build is not a
    /// packaged app (a development build), where there is nothing to link to.
    @ObservationIgnored public let helper: URL?

    public init(dependencies: AppDependencies, helper: URL? = ToolsModel.bundledHelper()) {
        self.dependencies = dependencies
        self.helper = helper
    }

    public nonisolated static func bundledHelper(bundle: Bundle = .main) -> URL? {
        let url = bundle.bundleURL.appendingPathComponent("Contents/Helpers/claude-accounts")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    /// Why Install is off, or nil when it can run.
    public var installDisabledReason: String? {
        if helper == nil { return "Installing runs from the packaged app. This build is not packaged." }
        if let busy = dependencies.writeGate.busyReason { return busy }
        return nil
    }

    // MARK: Health check

    /// Runs the read-only checks and shows what they found.
    public func runHealthCheck() async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        let context = dependencies.context
        let lines = await Self.run(.doctor, context: context).lines
        report = .health(lines: lines)
    }

    // MARK: Install

    /// Shows what installing would do, without writing anything.
    public func previewInstall() async {
        guard !isWorking, let helper else { return }
        isWorking = true
        defer { isWorking = false }
        var context = dependencies.context
        context.ownExecutable = helper
        let result = await Self.run(.installCLI(binDir: nil, force: false, dryRun: true), context: context)
        report = .installPreview(lines: result.lines, refused: result.status != 0)
    }

    /// Makes the link, under the write gate.
    public func confirmInstall() async {
        guard case .installPreview(_, let refused) = report, !refused, let helper else { return }
        var context = dependencies.context
        context.ownExecutable = helper
        isWorking = true
        defer { isWorking = false }
        var lines: [String] = []
        let refusal = await dependencies.writeGate.perform("Installing the command line tool", allowReadOnly: true) {
            lines = await Self.run(.installCLI(binDir: nil, force: false, dryRun: false), context: context).lines
        }
        report = .installed(lines: refusal.map { [$0] } ?? lines)
    }

    public func dismiss() {
        guard !isWorking else { return }
        report = nil
    }

    // MARK: Engine

    private struct Result: Sendable {
        var status: Int32
        var lines: [String]
    }

    private final class Collector: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String] = []
        func add(_ line: String) { lock.lock(); items.append(line); lock.unlock() }
        var lines: [String] { lock.lock(); defer { lock.unlock() }; return items }
    }

    @concurrent
    private nonisolated static func run(_ command: Command, context: RunnerContext) async -> Result {
        let collector = Collector()
        let output = RunnerOutput(out: { collector.add($0) }, err: { collector.add($0) })
        let status = runCommand(command, context: context, output: output)
        return Result(status: status, lines: collector.lines)
    }
}
