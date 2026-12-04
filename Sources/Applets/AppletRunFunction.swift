/// A host-defined Lua function that submits work to an applet runner.
public nonisolated struct AppletRunFunction: Hashable, Sendable {
    public let module: String
    public let name: String
    public let kind: String
    public let argument: String
    public let requiresFile: Bool

    /// The script calls `module.name(value, options)`. Run summaries expose `kind`
    /// and store the submitted value under `argument`. A file argument must exist under the file root.
    public init(module: String, name: String, kind: String, argument: String, requiresFile: Bool = false) {
        self.module = module
        self.name = name
        self.kind = kind
        self.argument = argument
        self.requiresFile = requiresFile
    }
}

/// The run functions available to one script.
public typealias AppletCapabilities = [AppletRunFunction]

/// A validated argument submitted to a host-defined function.
public nonisolated struct AppletRunRequest: Hashable, Sendable {
    public let function: AppletRunFunction
    public let value: String

    public init(function: AppletRunFunction, value: String) {
        self.function = function
        self.value = value
    }
}
