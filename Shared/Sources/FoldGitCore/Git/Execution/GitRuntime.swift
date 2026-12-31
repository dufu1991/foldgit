import Foundation
internal import Subprocess

public struct GitExecutionError: Error, LocalizedError, Sendable {
    public let description: String
    public let commandLogID: UUID?
    public let directory: URL?
    public var errorDescription: String? { description }

    public init(description: String, commandLogID: UUID? = nil, directory: URL? = nil) {
        self.description = description
        self.commandLogID = commandLogID
        self.directory = directory
    }
    public init(error: any Error) { self.init(description: error.localizedDescription) }
}

private struct GitExecutionTimeout: Error {}

public struct CommandOutput: Sendable {
    public init(standardOutput: String, standardError: String) {
        self.standardOutput = standardOutput
        self.standardError = standardError
    }

    public let standardOutput: String
    public let standardError: String
}

private struct BinaryCommandOutput: Sendable {
    let standardOutput: Data
    let standardError: String

    /// Files in other encodings must not fail a whole refresh. Invalid bytes become U+FFFD, and
    /// `requireLosslessPatch` keeps such lossy text from ever being applied as a patch.
    func textOutput() -> CommandOutput {
        CommandOutput(standardOutput: String(decoding: standardOutput, as: UTF8.self), standardError: standardError)
    }
}

/// A fetch may coexist only with the local file listing. Other readers can depend
/// on remote refs, and writes such as checkout still require exclusive access.
actor RepositoryCommandQueue {
    static let shared = RepositoryCommandQueue()

    enum Access { case read, listing, fetch, write }

    private struct Waiter {
        let id: UUID
        let access: Access
        let continuation: CheckedContinuation<Void, any Error>
    }

    private struct Lane {
        var readers = 0
        var listings = 0
        var writer: Access?
        var waiting: [Waiter] = []
        var isIdle: Bool { readers == 0 && listings == 0 && writer == nil && waiting.isEmpty }

        mutating func start(_ access: Access) -> Bool {
            switch access {
            case .listing where writer != .write: listings += 1
            case .read where writer == nil: readers += 1
            case .fetch where writer == nil && readers == 0: writer = .fetch
            case .write where writer == nil && readers == 0 && listings == 0: writer = .write
            default: return false
            }
            return true
        }
    }

    private var lanes: [String: Lane] = [:]

    func execute<Value: Sendable>(at directory: URL?, access: Access,
                                  operation: @Sendable () async throws -> Value) async throws -> Value {
        let key = directory.map(RepositoryLocation.key) ?? "global"
        try await acquire(key, access: access)
        defer { release(key, access: access) }
        try Task.checkCancellation()
        return try await operation()
    }

    private func acquire(_ key: String, access: Access) async throws {
        var lane = lanes[key, default: Lane()]
        // Waiters keep their order, so a queued write is not starved by later reads.
        let duringFetch = access == .listing && lane.writer == .fetch && !lane.waiting.contains { $0.access == .write }
        if (lane.waiting.isEmpty || duringFetch) && lane.start(access) {
            lanes[key] = lane
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation(isolation: self) { (continuation: CheckedContinuation<Void, any Error>) in
                enqueue(Waiter(id: id, access: access, continuation: continuation), key: key)
            }
        } onCancel: {
            Task { await self.cancel(id, key: key) }
        }
    }

    private func enqueue(_ waiter: Waiter, key: String) {
        guard !Task.isCancelled else { return waiter.continuation.resume(throwing: CancellationError()) }
        lanes[key, default: Lane()].waiting.append(waiter)
    }

    private func release(_ key: String, access: Access) {
        guard var lane = lanes[key] else { return }
        switch access {
        case .read: lane.readers -= 1
        case .listing: lane.listings -= 1
        case .fetch, .write: lane.writer = nil
        }
        grant(&lane)
        lanes[key] = lane.isIdle ? nil : lane
    }

    private func cancel(_ id: UUID, key: String) {
        guard var lane = lanes[key], let index = lane.waiting.firstIndex(where: { $0.id == id }) else { return }
        lane.waiting.remove(at: index).continuation.resume(throwing: CancellationError())
        grant(&lane)
        lanes[key] = lane.isIdle ? nil : lane
    }

    private func grant(_ lane: inout Lane) {
        while let next = lane.waiting.first, lane.start(next.access) {
            lane.waiting.removeFirst().continuation.resume()
        }
        if lane.writer == .fetch {
            let prefix = lane.waiting.prefix { $0.access != .write }
            for index in prefix.indices.reversed() where prefix[index].access == .listing {
                lane.listings += 1
                lane.waiting.remove(at: index).continuation.resume()
            }
        }
    }
}

public enum GitRuntime: Sendable {
    public static let outputLimit = 64 * 1024 * 1024
    public static let repositoryDidChange = Notification.Name("FoldGit.RepositoryDidChange")

    public struct Session: Sendable {
        public let directory: URL

        public func run<Command: RepositoryCommand>(_ command: Command) async throws -> Command.OutputModel {
            precondition(command.directory == directory)
            let inputs = (command as? any InteractiveRepositoryCommand)?.inputs ?? []
            let output = try await GitRuntime.collect(arguments: command.arguments, directory: directory, inputs: inputs,
                                                      environment: command.environment, readOnly: command.isReadOnly,
                                                      acceptedExitCodes: command.acceptedExitCodes, timeout: .seconds(180))
            return try command.parse(for: output.textOutput().standardOutput)
        }
    }

    /// Runs several commands in one queue slot. Pass `readOnly` only when every command in it reads.
    public static func read<Value: Sendable>(at directory: URL, readOnly: Bool = false,
                                             operation: @Sendable (Session) async throws -> Value) async throws -> Value {
        try await RepositoryCommandQueue.shared.execute(at: directory, access: readOnly ? .read : .write) {
            try await operation(Session(directory: directory))
        }
    }

    public static func run(_ command: GitFetch) async throws {
        try await RepositoryCommandQueue.shared.execute(at: command.directory, access: .fetch) {
            try await Session(directory: command.directory).run(command)
        }
    }

    static func fileListing(in directory: URL) async throws -> ([String], String) {
        try await RepositoryCommandQueue.shared.execute(at: directory, access: .listing) {
            let session = Session(directory: directory)
            async let paths = session.run(GitRepositoryFiles(directory: directory))
            async let head = session.run(GitHeadRevision(directory: directory))
            return try await (paths, head)
        }
    }

    public static func run<Command: RepositoryCommand>(_ command: Command) async throws -> Command.OutputModel {
        let output = try await run(arguments: command.arguments, currentDirectoryURL: command.directory,
                                   environment: command.environment, readOnly: command.isReadOnly,
                                   acceptedExitCodes: command.acceptedExitCodes)
        return try command.parse(for: output.standardOutput)
    }

    public static func run<Command: InteractiveRepositoryCommand>(_ command: Command) async throws -> Command.OutputModel {
        let output = try await run(arguments: command.arguments, currentDirectoryURL: command.directory, inputs: command.inputs,
                                   environment: command.environment, readOnly: command.isReadOnly,
                                   acceptedExitCodes: command.acceptedExitCodes)
        return try command.parse(for: output.standardOutput)
    }

    public static func run(arguments: [String], currentDirectoryURL: URL?, inputs: [String] = [], environment: [String: String] = [:],
                           readOnly: Bool = false, acceptedExitCodes: Set<Int> = [0],
                           timeout: Duration = .seconds(180)) async throws -> CommandOutput {
        try await RepositoryCommandQueue.shared.execute(at: currentDirectoryURL, access: readOnly ? .read : .write) {
            try await collect(arguments: arguments, directory: currentDirectoryURL, inputs: inputs, environment: environment,
                              readOnly: readOnly, acceptedExitCodes: acceptedExitCodes, timeout: timeout).textOutput()
        }
    }

    /// Collect bytes without a UTF-8 conversion, preserving image and other blob contents.
    public static func runData(arguments: [String], currentDirectoryURL: URL?, timeout: Duration = .seconds(180),
                               maximumBytes: Int = outputLimit) async throws -> Data {
        try await RepositoryCommandQueue.shared.execute(at: currentDirectoryURL, access: .read) {
            try await collect(arguments: arguments, directory: currentDirectoryURL, inputs: [], environment: [:], readOnly: true, timeout: timeout, binaryOutput: true,
                              maximumBytes: min(maximumBytes, outputLimit)).standardOutput
        }
    }

    private static func collect(arguments: [String], directory: URL?, inputs: [String], environment: [String: String], readOnly: Bool,
                                acceptedExitCodes: Set<Int> = [0], timeout: Duration, binaryOutput: Bool = false,
                                maximumBytes: Int = outputLimit) async throws -> BinaryCommandOutput {
        let logID = await GitCommandLog.shared.begin(arguments: preparedArguments(arguments), directory: directory, readOnly: readOnly)
        let clock = ContinuousClock()
        let start = clock.now
        let elapsed = {
            let duration = start.duration(to: clock.now).components
            return Double(duration.seconds) + Double(duration.attoseconds) / 1e18
        }
        do {
            let output = try await withThrowingTaskGroup(of: BinaryCommandOutput.self) { group in
                group.addTask {
                    try await launch(arguments: arguments, directory: directory, inputs: inputs, environment: environment,
                                     readOnly: readOnly, logID: logID, acceptedExitCodes: acceptedExitCodes,
                                     binaryOutput: binaryOutput, maximumBytes: maximumBytes)
                }
                group.addTask {
                    try await Task.sleep(for: timeout)
                    throw GitExecutionTimeout()
                }
                defer { group.cancelAll() }
                return try await group.next()!
            }
            await GitCommandLog.shared.finish(logID, status: .succeeded, duration: elapsed())
            if !readOnly, let directory {
                NotificationCenter.default.post(name: repositoryDidChange, object: RepositoryLocation.canonical(directory))
            }
            return output
        } catch {
            let timedOut = error is GitExecutionTimeout
            let failure = timedOut
                ? GitExecutionError(description: NSLocalizedString("The Git operation timed out.", comment: "")) : error
            let cancelled = Task.isCancelled || error is CancellationError
            await GitCommandLog.shared.finish(logID, status: timedOut ? .timedOut : cancelled ? .cancelled : .failed,
                                              duration: elapsed(), failure: cancelled ? nil : failure.localizedDescription)
            if !readOnly, let directory {
                NotificationCenter.default.post(name: repositoryDidChange, object: RepositoryLocation.canonical(directory))
            }
            if !cancelled, let logID {
                throw GitExecutionError(description: failure.localizedDescription, commandLogID: logID, directory: directory)
            }
            throw failure
        }
    }

    private static func preparedArguments(_ arguments: [String]) -> [String] {
        arguments.first == "git"
            ? ["git", "-c", "core.quotepath=false", "-c", "color.ui=false"] + arguments.dropFirst()
            : arguments
    }

    private static func launch(arguments: [String], directory: URL?, inputs: [String], environment overrides: [String: String],
                               readOnly: Bool, logID: UUID?, acceptedExitCodes: Set<Int>, binaryOutput: Bool, maximumBytes: Int) async throws -> BinaryCommandOutput {
        try Task.checkCancellation()
        guard let executable = arguments.first else {
            throw GitExecutionError(description: NSLocalizedString("The Git command is empty.", comment: ""))
        }
        // Keep machine output stable and preserve readable Unicode paths in patch headers.
        // Prevent read-only Git commands from taking optional locks and rewriting .git/index.
        var environmentValues = overrides
        if readOnly && arguments.first == "git" && environmentValues["GIT_OPTIONAL_LOCKS"] == nil {
            environmentValues["GIT_OPTIONAL_LOCKS"] = "0"
        }
        let base: Subprocess.Environment = .inherit.updating([
            "LC_ALL": "en_US.UTF-8", "LANG": "en_US.UTF-8", "GIT_PAGER": "cat",
        ])
        let environment = base.updating(Dictionary(uniqueKeysWithValues: environmentValues.map {
            (Subprocess.Environment.Key(stringLiteral: $0.key), Optional($0.value))
        }))
        let result = try await Subprocess.run(
            (executable.contains("/") || executable.contains("\\")) ? .path(.init(executable)) : .name(executable),
            arguments: .init(Array(preparedArguments(arguments).dropFirst())), environment: environment,
            workingDirectory: directory.map { .init($0.path) },
            input: .string(inputs.isEmpty ? "" : inputs.joined(separator: "\n") + "\n"),
            output: .bytes(limit: maximumBytes), error: .bytes(limit: 4 * 1024 * 1024)
        )
        let exitCode: Int?
        switch result.terminationStatus {
        case .exited(let code): exitCode = Int(code)
        #if !os(Windows)
        case .signaled: exitCode = nil
        #endif
        }
        await GitCommandLog.shared.capture(logID, output: result.standardOutput, error: result.standardError,
                                           exitCode: exitCode, binaryOutput: binaryOutput)
        try Task.checkCancellation()
        guard let stderr = String(bytes: result.standardError, encoding: .utf8) else {
            throw GitExecutionError(description: NSLocalizedString("Git returned invalid UTF-8 output.", comment: ""))
        }
        guard let code = exitCode, acceptedExitCodes.contains(code) else {
            throw GitExecutionError(description:
                String(format: NSLocalizedString("An error occurred while executing %@.", comment: "Git command failure"), arguments.joined(separator: " "))
                + "\n\n" + String(decoding: result.standardOutput, as: UTF8.self) + "\n" + stderr)
        }
        return BinaryCommandOutput(standardOutput: Data(result.standardOutput), standardError: stderr)
    }
}
