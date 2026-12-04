import Foundation
import LuaSandbox

/// What a run produced.
public nonisolated struct AppletRunOutcome: Hashable, Sendable {
    /// Everything the run printed, in the order it was printed.
    public var output: String
    /// Optional text representation of the result.
    public var value: String?
    /// Why the run failed: the execution or startup error.
    public var error: String?
    /// Commands only: the exit status, or 128 plus the signal that ended it.
    public var exitStatus: Int32?
    /// Commands only: whether the command outlived its timeout and was stopped.
    public var timedOut: Bool

    public init(
        output: String = "",
        value: String? = nil,
        error: String? = nil,
        exitStatus: Int32? = nil,
        timedOut: Bool = false
    ) {
        self.output = output
        self.value = value
        self.error = error
        self.exitStatus = exitStatus
        self.timedOut = timedOut
    }

    /// Whether the run went to its end: no error, a zero exit status and no timeout.
    public var succeeded: Bool {
        error == nil && (exitStatus ?? 0) == 0 && !timedOut
    }
}

/// Executes work submitted to a host-defined run function.
public nonisolated protocol AppletRunner: Sendable {
    /// Runs `request`, taking no longer than `timeout`. A run that fails, or cannot start, says why in the outcome
    /// rather than throwing. Cancelling the calling task stops the run.
    func run(_ request: AppletRunRequest, timeout: Duration) async -> AppletRunOutcome
}

/// One run an applet asked for, from the moment a handler asked until it ended.
nonisolated struct AppletRun: Hashable, Sendable {
    enum State: String, Sendable {
        case queued, running, done, failed, cancelled
    }

    static let defaultTimeout: Duration = .seconds(300)
    static let maximumTimeout: Duration = .seconds(3600)
    /// The most runs that may be waiting or running at once.
    static let maxActive = 8
    /// How many finished runs the session remembers.
    static let maxFinished = 50
    /// The most of a run's output the session keeps: the end, where the result and any error are.
    static let maxOutputCharacters = 64 << 10
    /// The longest text argument a script may hand over; longer belongs in a file.
    static let maxSourceBytes = 64 << 10

    var id: Int
    var request: AppletRunRequest
    var timeout: Duration
    var state: State = .queued
    var outcome: AppletRunOutcome?
    var queuedAt = Date()
    var startedAt: Date?
    var finishedAt: Date?

    var isFinished: Bool {
        switch state {
        case .queued, .running: false
        case .done, .failed, .cancelled: true
        }
    }

    /// The run as the script sees it.
    var luaValue: LuaValue {
        var fields: [String: LuaValue] = [
            "id": .integer(Int64(id)),
            "state": .string(state.rawValue),
            "ok": .bool(state == .done),
            "queued": .number(queuedAt.timeIntervalSince1970),
        ]
        fields["kind"] = .string(request.function.kind)
        fields[request.function.argument] = .string(request.value)
        if let startedAt {
            fields["started"] = .number(startedAt.timeIntervalSince1970)
        }
        if let finishedAt {
            fields["finished"] = .number(finishedAt.timeIntervalSince1970)
            fields["seconds"] = .number(finishedAt.timeIntervalSince(startedAt ?? queuedAt))
        }
        if let outcome {
            fields["output"] = .string(outcome.output)
            fields["value"] = outcome.value.map(LuaValue.string) ?? .nil
            fields["error"] = outcome.error.map(LuaValue.string) ?? .nil
            fields["exit_status"] = outcome.exitStatus.map { .integer(Int64($0)) } ?? .nil
            fields["timed_out"] = .bool(outcome.timedOut)
        }
        return .table(LuaTable(fields: fields))
    }

    /// The outcome kept to the end of its output.
    static func trimmed(_ outcome: AppletRunOutcome) -> AppletRunOutcome {
        guard outcome.output.count > maxOutputCharacters else { return outcome }
        var trimmed = outcome
        trimmed.output = "[... earlier output left out ...]\n" + outcome.output.suffix(maxOutputCharacters)
        return trimmed
    }
}

/// The runs an applet's session knows of, as a step into its script is handed them.
nonisolated struct AppletRunSnapshot: Sendable {
    var runs: [Int: AppletRun] = [:]
    /// The id the next run asked for will get.
    var nextID = 1
}
