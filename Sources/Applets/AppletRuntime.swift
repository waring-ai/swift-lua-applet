import CoreImage
import Foundation
import LuaMetal
import LuaSandbox

/// What one round trip into an applet's script produced.
nonisolated struct AppletStep: Sendable {
    /// The interface `render()` described, or nil when it failed.
    var tree: AppletNode?
    var frameRevision = 0
    /// Values for controls drawn for the first time. They never replace what a control holds.
    var initialValues: [String: AppletValue] = [:]
    /// Values the script set with `ui.set`, or by rendering a control with a new `value`.
    /// `.null` resets a control.
    var writes: [String: AppletValue] = [:]
    var log: [AppletLogLine] = []
    var problem: AppletProblem?
    /// Runs a handler asked for, in the order it asked.
    var queuedRuns: [AppletRun] = []
    /// Runs a handler asked to stop, by id.
    var cancelledRuns: [Int] = []
    /// The interpreter is gone: nothing more can run until the script is loaded again.
    var isDead = false
    /// The files `require` looked at during this step, found or not.
    var moduleLookups: [AppletModules.Lookup] = []
    /// Every timer the script keeps, by id, with how many seconds apart it fires, when the step started or
    /// stopped one; nil when the timers are as they were.
    var timers: [Int: Double]?
    /// Where a handler last asked to scroll with `ui.scroll_to`, if it did.
    var scrollTarget: AppletScrollTarget?
    /// The message a handler raised with `ui.alert`, the last one when it raised several.
    var alert: AppletAlert?
    /// The text field or editor a handler asked to focus with `ui.focus`.
    var focus: String?
}

/// One applet's Lua interpreter, on a thread of its own.
///
/// It holds no interface state between steps. The session hands it the controls' current values
/// with every step and gets back the new tree and whatever the script changed, so the main
/// actor never waits on a script and a script never touches a view.
nonisolated final class AppletRuntime: @unchecked Sendable {
    static let limits = LuaLimits(memoryBytes: 32 << 20, instructions: 20_000_000, seconds: 2, maxDepth: 80, maxValues: 60_000)
    /// How long a step may take before its caller gives up. Lua's own limits stop a script in
    /// about two seconds; this is for the C library calls the instruction hook cannot interrupt.
    static let watchdogSeconds = 10.0
    /// How long the host's functions may wait on something outside the script in one step, on top of the limits above.
    static let hostWaitSeconds = 30.0
    static let maxLogLines = 200
    static let maxLogLineLength = 2_000
    static let maxTimers = 16
    /// The shortest and longest gap between a timer's ticks, in seconds. Each tick renders the applet again.
    static let timerIntervals = 1.0...86_400.0
    static let maxLaneLength = 32

    /// Where `State` is kept; nil when the script has no `State`.
    private var stateStore: AppletStateStore?
    /// The folder `fs` and `require` reach; nil when the script has neither.
    private let files: AppletFiles?
    private let modules: AppletModules?
    private let capabilities: AppletCapabilities
    private let configure: AppletConfiguration
    private let limits: LuaLimits
    private let watchdog: Double
    private let hostWait: AppletHostWait
    private let thread: LuaThread
    private let lock = NSLock()
    // Guarded by `lock`: read off the thread to cancel.
    private var running: LuaState?
    private var abandoned = false
    // Confined to `thread`.
    private var lua: LuaState?
    private var values: [String: AppletValue] = [:]
    private var writes: [String: AppletValue] = [:]
    private var log: [AppletLogLine] = []
    private var kinds: [String: AppletNode.Kind] = [:]
    /// The tables of the last render that take several rows, so `ui.set` can refuse a list for one that takes one.
    private var multipleTables: Set<String> = []
    private var chartCameraIDs: Set<String> = []
    private var chartSelectionInputs: [String: AppletChartSelection.Input] = [:]
    private var given: [String: AppletValue] = [:]
    private var rendering = false
    private var drawingFrame = false
    /// What the host's own functions ask about the step under way.
    private lazy var hostContext = AppletHostContext(runtime: self)
    private var frameRevision = 0
    private weak var lastLiveCommand: MTLCommandBuffer?
    @MainActor private var framesInFlight = 0
    @MainActor private var waitingSurfaces: [CheckedContinuation<Void, Never>] = []
    /// True while a handler or a run's `on_done` runs: the only times a script may start or stop a run.
    private var handling = false
    private var snapshot = AppletRunSnapshot()
    private var queuedRuns: [AppletRun] = []
    private var cancelledRuns: [Int] = []
    private var moduleLookups: [AppletModules.Lookup] = []
    /// The script's timers, by id, with their gaps in seconds. They live as long as the interpreter.
    private var timers: [Int: Double] = [:]
    private var nextTimerID = 1
    private var timersChanged = false
    /// What `ui.scroll_to` asked for during the step under way.
    private var scrollTarget: AppletScrollTarget?
    /// What the running handler asked to show with `ui.alert` and to focus with `ui.focus`, handed over with its step.
    private var alert: AppletAlert?
    private var focus: String?

    /// `capabilities` decides what the script may run, and so which run functions it has.
    /// `scriptFolder`, the script's folder as a path from the files' root, is where `require` looks first.
    /// Without `files` the script has no `fs` and no `require`; without `stateStore` it has no `State`.
    init(
        files: AppletFiles?,
        scriptFolder: String? = nil,
        stateStore: AppletStateStore?,
        capabilities: AppletCapabilities = [],
        configure: @escaping AppletConfiguration = { _, _ in },
        limits: LuaLimits = AppletRuntime.limits,
        watchdogSeconds: Double = AppletRuntime.watchdogSeconds,
        hostWaitSeconds: Double = AppletRuntime.hostWaitSeconds
    ) {
        self.stateStore = stateStore
        self.configure = configure
        self.files = files
        modules = files.map { AppletModules(files: $0, scriptFolder: scriptFolder) }
        self.capabilities = capabilities
        self.limits = limits
        watchdog = watchdogSeconds
        hostWait = AppletHostWait(allowance: hostWaitSeconds)
        thread = LuaThread(name: "Lua applet")
    }

    // MARK: - Steps

    /// Starts a fresh interpreter, runs the script's top level, and renders.
    func load(script: String, values: [String: AppletValue], runs: AppletRunSnapshot) async -> AppletStep {
        await perform { $0.loadOnThread(script, values: values, runs: runs) }
    }

    /// Runs the handler for `event`, if there is one, then renders.
    func step(_ event: AppletEvent?, values: [String: AppletValue], runs: AppletRunSnapshot) async -> AppletStep {
        await perform { $0.stepOnThread(event, values: values, runs: runs) }
    }

    /// Runs the `on_done` the script gave the run `id`, if it gave one, then renders.
    func finish(run id: Int, values: [String: AppletValue], runs: AppletRunSnapshot) async -> AppletStep {
        await perform { $0.finishOnThread(id, values: values, runs: runs) }
    }

    /// Hands what running runs printed since the last time to the `on_output` each was given, then renders.
    func output(
        _ chunks: [Int: String],
        values: [String: AppletValue],
        runs: AppletRunSnapshot
    ) async -> AppletStep {
        await perform { runtime in
            runtime.handleOnThread(values: values, runs: runs) { lua in
                for (id, text) in chunks.sorted(by: { $0.key < $1.key }) {
                    _ = try lua.call("__applet_run_output", [.integer(Int64(id)), .string(text)])
                }
            }
        }
    }

    /// Runs the function the script gave timer `id`, then renders.
    func tick(timer id: Int, values: [String: AppletValue], runs: AppletRunSnapshot) async -> AppletStep {
        await perform { runtime in
            runtime.handleOnThread(values: values, runs: runs) { lua in
                _ = try lua.call("__applet_tick", [.integer(Int64(id))])
            }
        }
    }

    /// Each surface holds at most one tick. Give simultaneous canvases turns in arrival order.
    @MainActor
    func drawFrame(
        _ frame: LiveCanvasFrame,
        id: String,
        revision: Int,
        elapsed: Double,
        values: [String: AppletValue] = [:],
        runs: AppletRunSnapshot = AppletRunSnapshot(),
        report: (AppletStep) -> Void = { _ in }
    ) async -> String? {
        guard !Task.isCancelled else { return nil }
        if framesInFlight < 3 {
            framesInFlight += 1
        } else {
            await withCheckedContinuation { waitingSurfaces.append($0) }
        }
        defer {
            if waitingSurfaces.isEmpty { framesInFlight -= 1 }
            else { waitingSurfaces.removeFirst().resume() }
        }
        guard !Task.isCancelled else { return nil }
        return await withTaskCancellationHandler {
            let step = await perform { runtime in
                guard revision == runtime.frameRevision, let lua = runtime.lua, !runtime.isCancelled else {
                    return AppletStep()
                }
                runtime.begin(values, runs: runs)
                runtime.rendering = true
                runtime.drawingFrame = true
                defer {
                    runtime.rendering = false
                    runtime.drawingFrame = false
                }
                do {
                    if let command = try frame.encode(id: id, elapsed: elapsed, lua: lua, thread: runtime.thread) {
                        runtime.lastLiveCommand = command
                    }
                    return AppletStep(frameRevision: revision, log: runtime.log, moduleLookups: runtime.moduleLookups)
                } catch {
                    return AppletStep(
                        log: runtime.log,
                        problem: runtime.problem(error, .render),
                        moduleLookups: runtime.moduleLookups
                    )
                }
            }
            if step.isDead || !step.log.isEmpty || !step.moduleLookups.isEmpty { report(step) }
            if let problem = step.problem {
                frame.cancel()
                return problem.message
            }
            guard step.frameRevision == revision, revision > 0 else { return nil }
            return await frame.gpuError()
        } onCancel: {
            frame.cancel()
        }
    }

    /// Stops whatever is running and lets the interpreter go.
    func shutdown() {
        abandon()
        thread.async { [self] in
            lua = nil
            setRunning(nil)
        }
    }

    /// The compile error in `script`, or nil. Runs nothing.
    static func syntaxProblem(in script: String) async -> String? {
        await syntaxThread.run { LuaState.syntaxError(in: script, name: "applet")?.message }
    }

    private static let syntaxThread = LuaThread(name: "Lua applet syntax")

    private func perform(_ work: @escaping @Sendable (AppletRuntime) -> AppletStep) async -> AppletStep {
        let stopped = AppletStep(
            problem: AppletProblem(kind: .stopped, message: "The applet stopped responding and was shut down. Reload it to run it again."),
            isDead: true
        )
        guard !lock.withLock({ abandoned }) else { return stopped }
        return await withCheckedContinuation { continuation in
            let once = Once(continuation)
            thread.async { [self] in
                var step = work(self)
                if timersChanged {
                    step.timers = timers
                    timersChanged = false
                }
                step.scrollTarget = scrollTarget
                scrollTarget = nil
                step.alert = alert
                step.focus = focus
                alert = nil
                focus = nil
                _ = once.resume(step)
            }
            watch(once, for: watchdog, waited: hostWait.seconds, orAnswer: stopped)
        }
    }

    /// Answers the caller with `stopped` when its step is still running after `seconds`, which means a C library call
    /// the hook cannot reach, and leaves the thread to finish on its own. Time the host has waited since `waited` was
    /// read is given back first.
    private func watch(_ once: Once, for seconds: Double, waited: Double, orAnswer stopped: AppletStep) {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard once.isWaiting else { return }
            if let self {
                let waitedNow = hostWait.seconds
                if waitedNow > waited {
                    return watch(once, for: waitedNow - waited, waited: waitedNow, orAnswer: stopped)
                }
            }
            if once.resume(stopped) { self?.abandon() }
        }
    }

    /// Runs `body` on the interpreter thread without counting its time as the script's.
    func waitOnHost<T>(_ body: () throws -> T) rethrows -> T {
        hostWait.begin()
        defer { lua?.extendDeadline(by: hostWait.end()) }
        return try body()
    }

    private func abandon() {
        lock.withLock { abandoned = true }
        cancel()
    }

    private func cancel() {
        lock.withLock { running }?.cancel()
    }

    private func setRunning(_ state: LuaState?) {
        lock.withLock { running = state }
    }

    /// Resumes a continuation for whichever of the step and the watchdog gets there first.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<AppletStep, Never>?

        init(_ continuation: CheckedContinuation<AppletStep, Never>) {
            self.continuation = continuation
        }

        var isWaiting: Bool { lock.withLock { continuation != nil } }

        func resume(_ step: AppletStep) -> Bool {
            let waiting = lock.withLock {
                defer { continuation = nil }
                return continuation
            }
            waiting?.resume(returning: step)
            return waiting != nil
        }
    }

    // MARK: - On the thread

    private func loadOnThread(_ script: String, values: [String: AppletValue], runs: AppletRunSnapshot) -> AppletStep {
        begin(values, runs: runs)
        lua = nil
        kinds = [:]
        given = [:]
        timers = [:]
        timersChanged = true
        do {
            let state = try LuaState(limits: limits)
            try state.installModule("metal", open: luaopen_metal)
            register(on: state)
            let chartBudget = "local chartValueBudget = \(limits.maxValues)\n"
            try state.run(chartBudget + AppletPrelude.source, name: "applets")
            if let withdrawn = withdrawnGlobals {
                try state.run(withdrawn, name: "applets")
            }
            setRunning(state)
            try configure(state, hostContext)
            lua = state
            try state.run(script, name: "applet")
        } catch {
            lua = nil
            setRunning(nil)
            return AppletStep(
                writes: writes,
                log: log,
                problem: problem(error, .load),
                isDead: true,
                moduleLookups: moduleLookups
            )
        }
        // `on_load` is a handler, so it may start runs the interface needs from the start.
        var failure: AppletProblem?
        handling = true
        do {
            _ = try lua?.call("__applet_load")
        } catch {
            failure = problem(error, .handler)
        }
        handling = false
        return renderOnThread(after: failure)
    }

    private func stepOnThread(
        _ event: AppletEvent?,
        values: [String: AppletValue],
        runs: AppletRunSnapshot
    ) -> AppletStep {
        handleOnThread(values: values, runs: runs) { lua in
            guard let event else { return }
            try lua.call("__applet_dispatch", [
                .string(event.elementID), .string(event.name), self.luaValue(event.value, for: event.elementID),
            ])
        }
    }

    private func finishOnThread(_ id: Int, values: [String: AppletValue], runs: AppletRunSnapshot) -> AppletStep {
        handleOnThread(values: values, runs: runs) { lua in
            try lua.call("__applet_run_finished", [.integer(Int64(id))])
        }
    }

    /// Runs `handler` as a handler, which may write files and start runs, then renders.
    private func handleOnThread(
        values: [String: AppletValue],
        runs: AppletRunSnapshot,
        _ handler: (LuaState) throws -> Void
    ) -> AppletStep {
        guard let lua else {
            return AppletStep(problem: AppletProblem(kind: .load, message: "The applet is not loaded."), isDead: true)
        }
        begin(values, runs: runs)
        var failure: AppletProblem?
        handling = true
        do {
            try handler(lua)
        } catch {
            failure = problem(error, .handler)
        }
        handling = false
        return renderOnThread(after: failure)
    }

    private func begin(_ values: [String: AppletValue], runs: AppletRunSnapshot) {
        hostWait.beginStep()
        self.values = values
        snapshot = runs
        writes = [:]
        log = []
        queuedRuns = []
        cancelledRuns = []
        moduleLookups = []
    }

    private func renderOnThread(after failure: AppletProblem?) -> AppletStep {
        guard let lua else { return AppletStep(problem: failure, isDead: true) }
        frameRevision += 1
        rendering = true
        defer { rendering = false }
        do {
            var snapshots: [ObjectIdentifier: CGImage] = [:]
            let tree = try Self.node(from: try lua.call("__applet_render").first ?? .nil) { name in
                guard let texture = lua.withNativeField(in: "__applet_textures", key: name, lm_texture) ?? nil else {
                    throw LuaError(kind: .host, message: "Expected a Metal texture for canvas '\(name)'.")
                }
                guard texture.textureType == .type2D else {
                    throw LuaError(kind: .host, message: "Canvas '\(name)' requires a single-sample 2D Metal texture.")
                }
                let identity = ObjectIdentifier(texture)
                if let image = snapshots[identity] { return image }
                // Core Image uses its own queue. Finish earlier live writes before taking a static snapshot.
                self.lastLiveCommand?.waitUntilCompleted()
                self.lastLiveCommand = nil
                // Metal addresses row zero at the top. Core Image starts at the bottom.
                guard let input = CIImage(mtlTexture: texture, options: nil)?.oriented(.downMirrored),
                      let image = Self.imageContext.createCGImage(input, from: input.extent) else {
                    throw LuaError(kind: .host, message: "Could not display the Metal texture for canvas '\(name)'.")
                }
                snapshots[identity] = image
                return image
            }
            var initial: [String: AppletValue] = [:]
            var kinds: [String: AppletNode.Kind] = [:]
            var multipleTables: Set<String> = []
            var cameraIDs: Set<String> = []
            var selectionInputs: [String: AppletChartSelection.Input] = [:]
            var given: [String: AppletValue] = [:]
            let nodes = tree.flattened
            var ids = Set(nodes.map(\.id))
            for node in nodes {
                kinds[node.id] = node.kind
                if node.kind == .table, AppletTableSelection(node).mode == .multiple { multipleTables.insert(node.id) }
                if node.kind == .chart { selectionInputs[node.id] = AppletChartSelection.Input(node) }
                if let id = AppletChartCamera.bindingID(of: node) {
                    guard ids.insert(id).inserted else {
                        throw AppletChart.Failure(message: "chart '\(node.id)': camera pose id '\(id)' is already in use")
                    }
                    cameraIDs.insert(id)
                    let start = AppletChartCamera(node).initial
                    given[id] = start
                    if values[id] == nil {
                        initial[id] = start
                        values[id] = start
                    } else if let before = self.given[id], before != start, writes[id] == nil {
                        writes[id] = start
                        values[id] = start
                    }
                }
                for axis in AppletChartAxisOptions.axes(of: node) {
                    guard let id = axis.scrollID else { continue }
                    guard ids.insert(id).inserted else {
                        throw AppletChart.Failure(message: "chart '\(node.id)': scroll position id '\(id)' is already in use")
                    }
                    if let start = axis.scrollStart.map(AppletChartAxisOptions.controlValue) {
                        given[id] = start
                        if let before = self.given[id], before != start, writes[id] == nil {
                            writes[id] = start
                            values[id] = start
                        }
                    }
                    if values[id] == nil {
                        let start = axis.scrollDefault
                        initial[id] = start
                        values[id] = start
                    }
                }
                guard let start = Self.initialValue(for: node) else { continue }
                given[node.id] = start
                if values[node.id] == nil {
                    initial[node.id] = start
                    values[node.id] = start
                } else if let before = self.given[node.id], before != start, writes[node.id] == nil {
                    // The script drew this control with a different value than last time: the
                    // data behind it changed, so the control follows.
                    writes[node.id] = start
                    values[node.id] = start
                }
                if node.kind == .table, let current = values[node.id] {
                    let fitted = AppletTableSelection(node).fitted(current)
                    if fitted != current {
                        writes[node.id] = fitted
                        values[node.id] = fitted
                    }
                }
            }
            self.kinds = kinds
            self.multipleTables = multipleTables
            chartCameraIDs = cameraIDs
            chartSelectionInputs = selectionInputs
            self.given = given
            return AppletStep(
                tree: tree,
                frameRevision: frameRevision,
                initialValues: initial,
                writes: writes,
                log: log,
                problem: failure,
                queuedRuns: queuedRuns,
                cancelledRuns: cancelledRuns,
                isDead: isCancelled,
                moduleLookups: moduleLookups
            )
        } catch {
            return AppletStep(
                writes: writes,
                log: log,
                problem: failure ?? problem(error, .render),
                queuedRuns: queuedRuns,
                cancelledRuns: cancelledRuns,
                isDead: isCancelled,
                moduleLookups: moduleLookups
            )
        }
    }

    private var isCancelled: Bool { lock.withLock { abandoned } }

    private func problem(_ error: Error, _ kind: AppletProblem.Kind) -> AppletProblem {
        guard let error = error as? LuaError else {
            return AppletProblem(kind: kind, message: error.localizedDescription)
        }
        return AppletProblem(kind: error.isStop || error.kind == .memory ? .stopped : kind, message: error.message)
    }

    // MARK: - Host functions

    private func register(on lua: LuaState) {
        AppletChartBins.register(on: lua)
        lua.register("get", in: "__host") { [unowned self] arguments in
            guard let id = arguments.first?.stringValue, let value = self.values[id] else { return [.nil] }
            return [self.luaValue(value, for: id)]
        }
        lua.register("set", in: "__host") { [unowned self] arguments in
            guard !self.drawingFrame else {
                throw LuaError(kind: .host, message: "Use ui.set in a control handler or render().")
            }
            guard let id = arguments.first?.stringValue else {
                throw LuaError(kind: .host, message: "ui.set needs an element id")
            }
            let raw = arguments.count > 1 ? arguments[1] : .nil
            let value: AppletValue
            if self.chartCameraIDs.contains(id), raw != .nil {
                guard let table = raw.tableValue, let pose = AppletChartCamera.value(table) else {
                    throw LuaError(kind: .host, message: "ui.set needs finite azimuth and inclination for camera pose '\(id)'")
                }
                value = pose
            } else if let table = raw.tableValue, let input = self.chartSelectionInputs[id] {
                guard let selection = input.value(table) else {
                    throw LuaError(kind: .host, message: "ui.set got an invalid selection for chart '\(id)'")
                }
                value = selection
            } else if let table = raw.tableValue {
                value = try self.selectionKeys(table, for: id)
            } else if let plain = AppletValue(lua: raw) {
                value = plain
            } else {
                throw LuaError(kind: .host, message: "ui.set takes text, a number, true, false or nil")
            }
            self.values[id] = value == .null ? nil : value
            self.writes[id] = value
            return []
        }
        lua.register("log", in: "__host") { [unowned self] arguments in
            self.record(arguments.first?.stringValue ?? "")
            return []
        }
        if stateStore != nil {
            registerState(on: lua)
        }
        registerJSON(on: lua)
        if let files {
            registerFiles(files, on: lua)
        }
        if let modules {
            registerModules(modules, on: lua)
        }
        registerRuns(on: lua)
        registerTimers(on: lua)
        lua.register("scroll_to", in: "__host") { [unowned self] arguments in
            guard !self.rendering else {
                throw LuaError(kind: .host, message: "ui.scroll_to works in a handler such as on_tap, not in render()")
            }
            guard let id = arguments.first?.stringValue, !id.isEmpty else {
                throw LuaError(kind: .host, message: "ui.scroll_to needs an element id")
            }
            let given = arguments.count > 1 ? arguments[1] : .nil
            let anchor = given.stringValue
            guard given.isNil || anchor.map(AppletScrollTarget.anchors.contains) == true else {
                let names = AppletScrollTarget.anchors.joined(separator: ", ")
                throw LuaError(kind: .host, message: "ui.scroll_to's anchor must be one of \(names), or nil")
            }
            self.scrollTarget = AppletScrollTarget(id: id, anchor: anchor)
            return []
        }
        registerInteractions(on: lua)
    }

    /// `State`: values kept for the script between interpreters, readable anywhere, written outside `render()`.
    private func registerState(on lua: LuaState) {
        lua.register("state_read", in: "__host") { [unowned self] arguments in
            [try self.stateStore?.read(Self.stateKey(arguments)) ?? .nil]
        }
        lua.register("state_write", in: "__host") { [unowned self] arguments in
            guard !self.rendering else {
                throw LuaError(kind: .host, message: "Set State during load or in a handler, outside render().")
            }
            let key = try Self.stateKey(arguments)
            try self.stateStore?.write(arguments[1], for: key)
            return []
        }
    }

    /// Lua that takes away the globals the prelude built over what this script was not given, so that a script
    /// without files finds no `fs` rather than functions that fail, and `require` says why it cannot load.
    private var withdrawnGlobals: String? {
        var lines: [String] = []
        if files == nil {
            lines.append("fs = nil")
            lines.append(
                #"function require() error("require is not available: this applet has no files to load modules from", 2) end"#
            )
        }
        if stateStore == nil {
            lines.append("State = nil")
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// What `require` compiles: a Lua file of the applet's files, found as `AppletModules` says. The prelude keeps
    /// what each module returned, so a module runs once per interpreter.
    private func registerModules(_ modules: AppletModules, on lua: LuaState) {
        lua.registerChunkLoader("load_module", in: "__host") { [unowned self] arguments in
            guard let name = arguments.first?.stringValue else {
                throw LuaError(kind: .host, message: "require needs a module name, such as require(\"lib.stats\")")
            }
            let module = try modules.resolve(name) { self.moduleLookups.append($0) }
            return (module.source, module.path)
        }
    }

    private static func stateKey(_ arguments: [LuaValue]) throws -> String {
        guard let key = arguments.first?.stringValue, !key.isEmpty else {
            throw LuaError(kind: .host, message: "A State key must be a nonempty string.")
        }
        return key
    }

    /// The `fs` functions. Reading is allowed anywhere a script runs; writing only from a handler, so that drawing
    /// the interface never changes the project.
    private func registerFiles(_ files: AppletFiles, on lua: LuaState) {
        lua.register("read", in: "__host") { arguments in
            let path = try Self.path(arguments, function: "fs.read")
            return [try files.read(path).map(LuaValue.string) ?? .nil]
        }
        lua.register("read_json", in: "__host") { arguments in
            let path = try Self.path(arguments, function: "fs.read_json")
            guard let text = try files.read(path) else { return [.nil] }
            return [try Self.naming(path) { try AppletData.decodeJSON(text) }]
        }
        lua.register("read_csv", in: "__host") { arguments in
            let path = try Self.path(arguments, function: "fs.read_csv")
            guard let text = try files.read(path) else { return [.nil] }
            let separator = arguments.count > 1 ? arguments[1].stringValue?.first : nil
            return [try Self.naming(path) {
                try AppletData.decodeCSV(text, separator: separator ?? ",", maxCells: AppletFiles.maxCells)
            }]
        }
        lua.register("exists", in: "__host") { arguments in
            [.bool(try files.exists(try Self.path(arguments, function: "fs.exists")))]
        }
        lua.register("list", in: "__host") { arguments in
            let entries = try files.list(arguments.first?.stringValue ?? "")
            return [.table(LuaTable(array: entries.map { entry in
                .table(LuaTable(fields: [
                    "name": .string(entry.name),
                    "path": .string(entry.path),
                    "is_dir": .bool(entry.isDirectory),
                    "size": .integer(Int64(entry.size)),
                    "modified": .integer(Int64(entry.modified)),
                ]))
            }))]
        }
        lua.register("write", in: "__host") { [unowned self] arguments in
            try self.refuseWhileRendering("fs.write")
            let path = try Self.path(arguments, function: "fs.write")
            guard arguments.count > 1, let text = arguments[1].stringValue else {
                throw LuaError(kind: .host, message: "fs.write needs the text to write after the path")
            }
            try files.write(text, to: path)
            return []
        }
        lua.register("write_json", in: "__host") { [unowned self] arguments in
            try self.refuseWhileRendering("fs.write_json")
            let path = try Self.path(arguments, function: "fs.write_json")
            let text = try AppletData.encodeJSON(arguments.count > 1 ? arguments[1] : .nil, pretty: true)
            try files.write(text + "\n", to: path)
            return []
        }
    }

    /// `json.decode` and `json.encode`, which touch no file and so are there for every script.
    private func registerJSON(on lua: LuaState) {
        lua.register("json_decode", in: "__host") { arguments in
            guard let text = arguments.first?.stringValue else {
                throw LuaError(kind: .host, message: "json.decode needs JSON text")
            }
            return [try AppletData.decodeJSON(text)]
        }
        lua.register("json_encode", in: "__host") { arguments in
            [.string(try AppletData.encodeJSON(arguments.first ?? .nil, pretty: false))]
        }
    }

    /// Exposes only the functions granted by the host. Their closures enforce handler-only execution.
    private func registerRuns(on lua: LuaState) {
        lua.register("functions", in: "__host") { [capabilities] _ in
            [.table(LuaTable(array: capabilities.map { function in
                .table(LuaTable(fields: ["module": .string(function.module), "name": .string(function.name)]))
            }))]
        }
        for (index, function) in capabilities.enumerated() {
            let name = "\(function.module).\(function.name)"
            lua.register("start_\(index + 1)", in: "__host") { [unowned self] arguments in
                try self.refuseOutsideHandlers(name)
                let value = try Self.source(arguments, function: name, what: function.argument)
                if function.requiresFile {
                    guard let files = self.files else {
                        throw LuaError(kind: .host, message: "\(name) needs a file, and this applet has no files")
                    }
                    guard try files.exists(value) else {
                        throw LuaError(kind: .host, message: "\(name): there is no \(value) in the project's files")
                    }
                }
                let request = AppletRunRequest(function: function, value: value)
                let id = try self.queue(request, options: arguments, function: name)
                return [.integer(Int64(id))]
            }
        }
        lua.register("run_get", in: "__host") { [unowned self] arguments in
            guard let id = arguments.first?.doubleValue, let run = self.snapshot.runs[Int(id)] else { return [.nil] }
            return [run.luaValue]
        }
        lua.register("run_list", in: "__host") { [unowned self] _ in
            let newestFirst = self.snapshot.runs.values.sorted { $0.id > $1.id }
            return [.table(LuaTable(array: newestFirst.map(\.luaValue)))]
        }
        lua.register("run_busy", in: "__host") { [unowned self] arguments in
            let lane = arguments.first?.stringValue
            return [.bool(self.snapshot.runs.values.contains { !$0.isFinished && (lane == nil || $0.lane == lane) })]
        }
        lua.register("run_cancel", in: "__host") { [unowned self] arguments in
            try self.refuseOutsideHandlers("runs.cancel")
            guard let id = arguments.first?.doubleValue else {
                throw LuaError(kind: .host, message: "runs.cancel needs the id a run was started with")
            }
            guard let run = self.snapshot.runs[Int(id)], !run.isFinished else { return [.bool(false)] }
            self.cancelledRuns.append(run.id)
            self.snapshot.runs[run.id]?.state = .cancelled
            return [.bool(true)]
        }
    }

    /// Adds a run to those the session will start, and returns its id. After what it runs come the timeout in
    /// seconds and the lane, either of them nil.
    private func queue(_ request: AppletRunRequest, options arguments: [LuaValue], function: String) throws -> Int {
        let active = snapshot.runs.values.filter { !$0.isFinished }.count
        guard active < AppletRun.maxActive else {
            throw LuaError(
                kind: .host,
                message: "\(function): \(active) runs are already waiting or running; wait for one to finish"
            )
        }
        var timeout = AppletRun.defaultTimeout
        if arguments.count > 1, !arguments[1].isNil {
            guard let seconds = arguments[1].doubleValue, seconds.isFinite, seconds > 0 else {
                throw LuaError(kind: .host, message: "\(function): timeout must be a number of seconds")
            }
            timeout = min(max(.seconds(1), .seconds(seconds)), AppletRun.maximumTimeout)
        }
        var lane = AppletRun.defaultLane
        if arguments.count > 2, !arguments[2].isNil {
            guard let name = arguments[2].stringValue, (1...Self.maxLaneLength).contains(name.count) else {
                throw LuaError(kind: .host, message: "\(function): lane must be a name of 1 to \(Self.maxLaneLength) characters")
            }
            lane = name
        }
        let run = AppletRun(id: snapshot.nextID, request: request, timeout: timeout, lane: lane)
        snapshot.nextID += 1
        snapshot.runs[run.id] = run
        queuedRuns.append(run)
        return run.id
    }

    private func registerTimers(on lua: LuaState) {
        lua.register("timer_start", in: "__host") { [unowned self] arguments in
            guard !self.rendering, !self.drawingFrame else {
                throw LuaError(kind: .host, message: "timer.every cannot start inside render(); start it in on_load or a handler")
            }
            guard let seconds = arguments.first?.doubleValue, seconds.isFinite else {
                throw LuaError(kind: .host, message: "timer.every needs a number of seconds first")
            }
            guard self.timers.count < Self.maxTimers else {
                throw LuaError(kind: .host, message: "a script may keep at most \(Self.maxTimers) timers; cancel one first")
            }
            let id = self.nextTimerID
            self.nextTimerID += 1
            self.timers[id] = min(max(seconds, Self.timerIntervals.lowerBound), Self.timerIntervals.upperBound)
            self.timersChanged = true
            return [.integer(Int64(id))]
        }
        lua.register("timer_cancel", in: "__host") { [unowned self] arguments in
            guard let id = arguments.first?.doubleValue, self.timers.removeValue(forKey: Int(id)) != nil else { return [] }
            self.timersChanged = true
            return []
        }
    }

    /// `ui.alert` and `ui.focus`, which only a handler may call: drawing the interface never interrupts the person.
    private func registerInteractions(on lua: LuaState) {
        lua.register("alert", in: "__host") { [unowned self] arguments in
            try self.refuseOutsideHandlers("ui.alert")
            guard let title = arguments.first?.stringValue, !title.isEmpty else {
                throw LuaError(kind: .host, message: "ui.alert needs title = the text to show")
            }
            let message = arguments.count > 1 ? arguments[1].stringValue : nil
            self.alert = AppletAlert(title: title, message: message)
            return []
        }
        lua.register("focus", in: "__host") { [unowned self] arguments in
            try self.refuseOutsideHandlers("ui.focus")
            guard let id = arguments.first?.stringValue else {
                throw LuaError(kind: .host, message: "ui.focus needs the id of a textfield or texteditor")
            }
            // An element not drawn yet may be drawn by the render after this handler, as in a popover it opens.
            if let kind = self.kinds[id], kind != .textfield, kind != .texteditor {
                throw LuaError(
                    kind: .host,
                    message: "ui.focus: '\(id)' is a ui.\(kind.rawValue); only a textfield or texteditor takes focus"
                )
            }
            self.focus = id
            return []
        }
    }

    /// The keys `ui.set` gives a table that takes several rows. A table the last render did not draw, such as one
    /// on another tab or one render() has yet to draw, may take them too; the render that draws it fits them to the
    /// table.
    private func selectionKeys(_ table: LuaTable, for id: String) throws -> AppletValue {
        if let kind = kinds[id], kind != .table || !multipleTables.contains(id) {
            throw LuaError(
                kind: .host,
                message: "ui.set takes a list of keys only for a ui.table with selectable = \"multiple\"; "
                    + "'\(id)' is not one"
            )
        }
        guard table.fields.isEmpty else {
            throw LuaError(kind: .host, message: "ui.set needs a list of row keys for table '\(id)'")
        }
        let keys = table.array.compactMap(AppletValue.init(lua:))
        guard keys.count == table.array.count, !keys.contains(.null) else {
            throw LuaError(kind: .host, message: "ui.set needs a list of row keys for table '\(id)': text or numbers")
        }
        return .list(keys)
    }

    private func refuseOutsideHandlers(_ function: String) throws {
        guard handling else {
            throw LuaError(
                kind: .host,
                message: "\(function) works only in a handler such as on_tap, not in render() or as the script loads"
            )
        }
    }

    /// The text argument a function was handed first.
    private static func source(_ arguments: [LuaValue], function: String, what: String) throws -> String {
        guard let source = arguments.first?.stringValue, !source.isEmpty else {
            throw LuaError(kind: .host, message: "\(function) needs \(what) first")
        }
        guard source.utf8.count <= AppletRun.maxSourceBytes else {
            throw LuaError(
                kind: .host,
                message: "\(function) takes at most \(AppletRun.maxSourceBytes >> 10) KB; put longer ones in a script"
            )
        }
        return source
    }

    private func refuseWhileRendering(_ function: String) throws {
        guard !rendering else {
            throw LuaError(kind: .host, message: "\(function) cannot run inside render(); write files from a handler such as on_tap")
        }
    }

    /// Whether `render()` is running, for the host's functions. Read on the interpreter thread.
    var isRendering: Bool { rendering }

    /// Whether a handler is running, for the host's functions. Read on the interpreter thread.
    var isHandling: Bool { handling }

    /// A line the host's functions add to the log of the step under way.
    func hostLog(_ text: String) {
        record(text)
    }

    private func record(_ text: String) {
        guard log.count < Self.maxLogLines else { return }
        log.append(AppletLogLine(date: Date(), text: String(text.prefix(Self.maxLogLineLength))))
    }

    /// A control's value as the script should see it: a stepper's whole numbers are integers,
    /// so they print as `3`, while a slider is always a float.
    private func luaValue(_ value: AppletValue, for id: String) -> LuaValue {
        switch value {
        case .null: .nil
        case .bool(let value): .bool(value)
        case .string(let value): .string(value)
        case .number(let value):
            kinds[id] != .slider && value == value.rounded() && abs(value) < 1e15 ? .integer(Int64(value)) : .number(value)
        case .chartPose(let azimuth, let inclination):
            .table(LuaTable(fields: ["azimuth": .number(azimuth), "inclination": .number(inclination)]))
        case .chartRange(let lower, let upper):
            .table(LuaTable(fields: ["lower": .number(lower), "upper": .number(upper)]))
        case .chartBrush(let x, let y, let points):
            .table(LuaTable(fields: [
                "x_lower": .number(x.lowerBound), "x_upper": .number(x.upperBound),
                "y_lower": .number(y.lowerBound), "y_upper": .number(y.upperBound),
                "points": .table(LuaTable(array: points.map { luaValue($0, for: id) })),
            ]))
        case .chartPoints(let points), .list(let points):
            .table(LuaTable(array: points.map { luaValue($0, for: id) }))
        case .chartGesture(let fields):
            .table(LuaTable(fields: fields.mapValues { luaValue($0, for: id) }))
        case .chartPoint(let mark, let row, let x, let y, let z):
            .table(LuaTable(fields: [
                "mark": .string(mark), "row": .integer(Int64(row) + 1),
                "x": chartCoordinate(x), "y": chartCoordinate(y), "z": z.map(chartCoordinate) ?? .nil,
            ]))
        }
    }

    private func chartCoordinate(_ value: AppletChartValue) -> LuaValue {
        switch value {
        case .category(let label): .string(label)
        case .number(let number): .number(number)
        case .date(let date): .number(date.timeIntervalSince1970)
        }
    }

    // MARK: - Conversions

    private static func path(_ arguments: [LuaValue], function: String) throws -> String {
        guard let path = arguments.first?.stringValue else {
            throw LuaError(kind: .host, message: "\(function) needs a file path first")
        }
        return path
    }

    /// Runs `work`, putting the file's path in front of what it throws.
    private static func naming<T>(_ path: String, _ work: () throws -> T) throws -> T {
        do {
            return try work()
        } catch let error as LuaError {
            throw LuaError(kind: error.kind, message: "\(path): \(error.message)")
        }
    }

    /// The tree the prelude handed back, as the view's model. Unknown settings are kept: the
    /// view ignores what it does not understand.
    private static let imageContext = CIContext()

    static func node(from value: LuaValue, resolveTexture: (String) throws -> CGImage) throws -> AppletNode {
        guard let table = value.tableValue,
              let id = table.fields["id"]?.stringValue,
              let kind = table.fields["kind"]?.stringValue.flatMap(AppletNode.Kind.init(rawValue:)) else {
            throw LuaError(kind: .host, message: "render() must return an element made with ui.*")
        }
        var node = AppletNode(id: id, kind: kind)
        for (key, raw) in table.fields["props"]?.tableValue?.fields ?? [:] {
            if let value = AppletValue(lua: raw) { node.props[key] = value }
        }
        node.handlers = Set(table.fields["handlers"]?.tableValue?.array.compactMap(\.stringValue) ?? [])
        node.options = (table.fields["options"]?.tableValue?.array ?? []).compactMap { entry in
            if let fields = entry.tableValue?.fields {
                guard let value = fields["value"].flatMap(AppletValue.init(lua:)) else { return nil }
                return AppletNode.Option(value: value, label: fields["label"].flatMap(AppletValue.init(lua:))?.text ?? value.text)
            }
            return AppletValue(lua: entry).map { AppletNode.Option(value: $0, label: $0.text) }
        }
        node.children = try (table.fields["children"]?.tableValue?.array ?? []).map { try Self.node(from: $0, resolveTexture: resolveTexture) }
        node.contextMenu = try (table.fields["context_menu"]?.tableValue?.array ?? []).map {
            try Self.node(from: $0, resolveTexture: resolveTexture)
        }
        try AppletShortcut.validate(node)
        if kind.isMark {
            node.points = (table.fields["points"]?.tableValue?.array ?? []).compactMap(Self.chartPoint)
        }
        if let style = table.fields["chart_style"]?.tableValue {
            node.chartStyle = AppletChartStyleOptions(table: style)
        }
        if kind == .chart {
            node.palette = table.fields["colors"]?.tableValue?.array.compactMap(\.stringValue) ?? []
            node.tints = (table.fields["tints"]?.tableValue?.fields ?? [:]).compactMapValues(\.stringValue)
            if table.fields["y2_ticks"] != nil || table.fields["y2_grid"] != nil {
                node.props["y2_type"] = .string("number")
            }
            try AppletChart.resolve(&node)
            let axes = node.number("dimension") == 3 ? ["x", "y", "z"] : ["x", "y", "y2"]
            for name in axes.flatMap({ [$0 + "_ticks", $0 + "_grid"] }) {
                try AppletChartPresentation.decodeAxis(name, from: table, chart: &node)
            }
            var presentation = node.chartPresentation
            try presentation.decode(table, chart: node) {
                try Self.node(from: $0, resolveTexture: resolveTexture)
            }
            node.chartPresentation = presentation
            try AppletChartAxisOptions.validate(node)
            try AppletChartSelection.validate(node)
            if let table = table.fields["selection_value"]?.tableValue {
                guard let selection = AppletChartSelection.Input(node)?.value(table) else {
                    throw AppletChart.Failure(message: "chart '\(node.id)': value must match the chart's selection mode")
                }
                node.props["value"] = selection
            }
        }
        if kind == .canvas2d {
            node.drawing = try AppletCanvas2D(node: node, commands: table.fields["drawing"])
        }
        if kind == .canvas {
            if node.handlers.contains("frame") {
                guard node.props["shader"] == nil, node.props["texture"] == nil, node.children.isEmpty else {
                    throw LuaError(kind: .host, message: "A live canvas takes on_frame and no shader, texture or children.")
                }
                return node
            }
            if let texture = node.string("texture") {
                guard node.props["shader"] == nil, node.children.isEmpty else {
                    throw LuaError(kind: .host, message: "A texture canvas takes one texture and no children.")
                }
                node.canvasImage = try resolveTexture(texture)
                return node
            }
            guard let source = node.string("shader"), !source.isEmpty, source.utf8.count <= 65536 else {
                throw LuaError(kind: .host, message: "ui.canvas '\(id)' needs shader = Metal source (1–65536 bytes)")
            }
            if let count = node.props["vertices"] {
                guard let n = count.number, (3...65535).contains(n), n.truncatingRemainder(dividingBy: 3) == 0 else {
                    throw LuaError(kind: .host, message: "vertices on ui.canvas '\(id)' must be a multiple of 3 from 3 to 65535")
                }
            }
            guard node.children.isEmpty else {
                throw LuaError(kind: .host, message: "ui.canvas '\(id)' takes no children")
            }
        }
        if kind == .datepicker { try AppletDateValue.validate(node) }
        if kind == .colorpicker { try AppletColorValue.validate(node) }
        if kind == .shape, !AppletShapeView.names.contains(node.string("label") ?? "") {
            throw LuaError(kind: .host, message: "ui.shape '\(id)' needs circle, capsule, rectangle, rounded or ellipse")
        }
        if kind == .grid {
            // Checked here so that settings the grid cannot use fail the render and say why.
            _ = try AppletGrid.columns(of: node)
            _ = try AppletGrid.justify(of: node)
        }
        if case .string(let span)? = node.props["span"], span != "all" {
            throw LuaError(kind: .host, message: "span on '\(id)' must be a count of columns or \"all\"")
        }
        if kind == .lines {
            let limit = AppletLinesView.maxLineLength
            node.textLines = (table.fields["lines"]?.tableValue?.array ?? []).map { line in
                let text = line.stringValue ?? ""
                guard text.utf8.count > limit else { return text }
                // Cut at the last whole character within the limit, counted in bytes as the reference says.
                var bytes = 0
                let clipped = text.prefix { character in
                    bytes += character.utf8.count
                    return bytes <= limit
                }
                return String(clipped) + "…"
            }
        }
        if kind == .column {
            node.tints = (table.fields["tints"]?.tableValue?.fields ?? [:]).compactMapValues(\.stringValue)
        }
        if kind == .table {
            let children = table.fields["children"]?.tableValue?.array ?? []
            let columns = children.map { ($0.tableValue?.fields["cells"]?.tableValue?.array ?? []).map(cell) }
            let subtitles = children.map { ($0.tableValue?.fields["subtitles"]?.tableValue?.array ?? []).map(cell) }
            let hasSubtitles = subtitles.contains { !$0.isEmpty }
            node.rows = (table.fields["keys"]?.tableValue?.array ?? []).enumerated().map { index, key in
                AppletTableRow(
                    id: index,
                    key: cell(key),
                    cells: columns.map { index < $0.count ? $0[index] : .null },
                    subtitles: hasSubtitles ? subtitles.map { index < $0.count ? $0[index] : .null } : []
                )
            }
            if let parents = table.fields["parents"]?.tableValue?.array {
                node.rows = AppletTableRow.nested(node.rows, parents: parents.map { Int($0.doubleValue ?? 0) })
            }
            if let picked = table.fields["selection_value"]?.tableValue?.array {
                guard AppletTableSelection(node).mode == .multiple else {
                    throw LuaError(
                        kind: .host,
                        message: "value on ui.table '\(node.id)' takes a list of keys only with "
                            + "selectable = \"multiple\""
                    )
                }
                node.props["value"] = .list(picked.map(cell))
            }
            // A column of nothing but numbers lines them up on the right unless the script chose.
            for (index, cells) in columns.enumerated() where node.children[index].props["align"] == nil {
                let numbers = cells.filter { $0.number != nil }.count
                if numbers > 0, numbers == cells.filter({ $0 != .null }).count {
                    node.children[index].props["align"] = .string("trailing")
                }
            }
        }
        return node
    }

    /// One table cell. The prelude writes `false` where a row had no value.
    private static func cell(_ value: LuaValue) -> AppletValue {
        guard let value = AppletValue(lua: value), value != .bool(false) else { return .null }
        return value
    }

    /// What a control holds before anyone touches it: its `value` setting, or the kind's own
    /// starting point. Nil for elements that hold no value.
    static func initialValue(for node: AppletNode) -> AppletValue? {
        let given = node.props["value"]
        switch node.kind {
        case .textfield where node.string("format") == "number": return AppletNumberEntry.initialValue(for: node)
        case .textfield, .texteditor: return .string(given.map(\.text) ?? "")
        case .datepicker: return AppletDateValue.initialValue(for: node)
        case .colorpicker: return AppletColorValue.initialValue(for: node)
        case .toggle: return .bool(given?.bool ?? false)
        case .slider, .stepper: return .number(given?.number ?? node.number("min") ?? 0)
        case .picker: return given ?? node.options.first?.value ?? .null
        case .chart: return AppletChartSelection(node).isEnabled ? given ?? .null : nil
        case .table: return AppletTableSelection(node).initialValue(given)
        case .tabs, .sidebar: return given ?? node.tabs.first?.tabKey ?? .null
        case .disclosure, .popover: return .bool(given?.bool ?? false)
        default: return nil
        }
    }
}

private extension AppletRuntime {
    nonisolated static func chartPoint(_ value: LuaValue) -> AppletChartPoint? {
        guard let fields = value.tableValue?.fields else { return nil }
        func coordinate(_ name: String) -> AppletChartValue? {
            fields[name].flatMap(AppletChartValue.init(lua:))
        }
        func number(_ name: String) -> Double? {
            switch coordinate(name) {
            case .number(let value) where value.isFinite: value
            case .category(let label): Double(label).flatMap { $0.isFinite ? $0 : nil }
            default: nil
            }
        }
        guard let x = coordinate("x"), let y = coordinate("y") else { return nil }
        return AppletChartPoint(
            x: x,
            y: y,
            series: fields["series"]?.stringValue,
            z: coordinate("z"),
            xStart: coordinate("x_start"),
            xEnd: coordinate("x_end"),
            yStart: coordinate("y_start"),
            yEnd: coordinate("y_end"),
            zStart: coordinate("z_start"),
            zEnd: coordinate("z_end"),
            color: coordinate("color"),
            size: number("size"),
            shape: fields["shape"]?.stringValue,
            innerRadius: number("inner_radius"),
            outerRadius: number("outer_radius"),
            tooltip: coordinate("tooltip")?.label,
            rowKey: fields["key"].flatMap(AppletValue.init(lua:)),
            ruleAxis: fields["rule_axis"]?.stringValue,
            accessibilityLabel: coordinate("accessibility_label")?.label,
            accessibilityValue: coordinate("accessibility_value")?.label
        )
    }
}

extension AppletChartValue {
    /// A value as the script plotted it, before its chart has settled the axis types.
    nonisolated init?(lua value: LuaValue) {
        switch value {
        case .integer(let value): self = .number(Double(value))
        case .number(let value): self = .number(value)
        case .string(let value): self = .category(value)
        case .nil, .bool, .table: return nil
        }
    }
}

extension AppletValue {
    /// Nil for a table: only plain values belong to a control.
    nonisolated init?(lua value: LuaValue) {
        switch value {
        case .nil: self = .null
        case .bool(let value): self = .bool(value)
        case .integer(let value): self = .number(Double(value))
        case .number(let value): self = .number(value)
        case .string(let value): self = .string(value)
        case .table: return nil
        }
    }
}
