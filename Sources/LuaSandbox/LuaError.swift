import Foundation

/// Why a script, or a call into one, failed.
public struct LuaError: Error, Sendable, Equatable, LocalizedError {
    public enum Kind: Sendable, Equatable {
        /// The source does not compile.
        case syntax
        /// The script raised an error, or a host function it called threw.
        case runtime
        /// The script asked for more memory than its cap.
        case memory
        /// The script ran more instructions than its budget.
        case budget
        /// The script ran past its deadline.
        case deadline
        /// `LuaState.cancel()` stopped it.
        case cancelled
        /// The host could not make the call: a missing function, or a value that cannot cross.
        case host
    }

    public var kind: Kind
    public var message: String

    public init(kind: Kind, message: String) {
        self.kind = kind
        self.message = message
    }

    public var errorDescription: String? { message }

    /// True when the script was stopped rather than failing by itself.
    public var isStop: Bool { kind == .budget || kind == .deadline || kind == .cancelled }
}

/// The ceilings a state runs under. Each call into the script gets the whole instruction and
/// time allowance again; memory is for the life of the state.
public struct LuaLimits: Sendable, Equatable {
    public var memoryBytes: Int
    public var instructions: Int64
    public var seconds: Double
    /// How deeply nested a value crossing the boundary may be.
    public var maxDepth: Int
    /// How many values one crossing may carry.
    public var maxValues: Int

    public init(
        memoryBytes: Int = 32 << 20,
        instructions: Int64 = 20_000_000,
        seconds: Double = 2,
        maxDepth: Int = 32,
        maxValues: Int = 20_000
    ) {
        self.memoryBytes = memoryBytes
        self.instructions = instructions
        self.seconds = seconds
        self.maxDepth = maxDepth
        self.maxValues = maxValues
    }
}
