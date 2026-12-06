import Foundation
import Observation
import LuaSandbox

/// Installs host bindings on the interpreter thread after built-ins and before each script load.
/// Use the state only during this call. Functions registered here run synchronously on that thread.
public typealias AppletConfiguration = @Sendable (LuaState) throws -> Void

/// A running applet: the interface its script last described and the values its controls hold.
///
/// The script is a file, read again whenever the session is reloaded. Steps into the script run one at a time, in
/// the order they were asked for.
@MainActor @Observable
public final class AppletSession {
    public static let maxScriptBytes = 256 << 10

    /// The Lua file the applet is.
    public let scriptURL: URL
    /// What the script may run.
    public let capabilities: AppletCapabilities
    public private(set) var problem: AppletProblem?
    /// True until the first load has finished.
    public private(set) var isStarting = true

    private(set) var tree: AppletNode?
    private(set) var values: [String: AppletValue] = [:]
    private(set) var log: [AppletLogLine] = []
    /// The runs the script asked for, waiting, running and lately finished, by id.
    private(set) var runs: [Int: AppletRun] = [:]

    @ObservationIgnored private let stateStore: AppletStateStore
    @ObservationIgnored private let configure: AppletConfiguration
    @ObservationIgnored private let files: AppletFiles
    /// The script's folder as a path from the files' root, where `require` looks first; nil outside the files.
    @ObservationIgnored private let scriptFolder: String?
    /// The files `require` looked at since the script was loaded, by path, with when each last changed.
    @ObservationIgnored private var moduleLookups: [String: AppletModules.Lookup] = [:]
    @ObservationIgnored private let runner: (any AppletRunner)?
    @ObservationIgnored private var nextRunID = 1
    @ObservationIgnored private var currentRun: (id: Int, task: Task<Void, Never>)?
    private(set) var runtime: AppletRuntime?
    private(set) var frameRevision = 0
    @ObservationIgnored private var started = false
    @ObservationIgnored private var tail: Task<Void, Never>?
    @ObservationIgnored private var refreshQueued = false
    @ObservationIgnored private var pendingChanges: [String: Task<Void, Never>] = [:]

    private struct PlotEventKey: Hashable {
        let chart: String
        let handler: String
    }

    @ObservationIgnored private var plotUpdates: [PlotEventKey: AppletEvent] = [:]
    @ObservationIgnored private var pendingPlotUpdates: [PlotEventKey: Task<Void, Never>] = [:]

    // MARK: - Init

    /// `files` is the one folder the script's `fs` functions reach. `capabilities` says what the script may run, and
    /// `runner` runs it, one run at a time. A script given capabilities without a runner finds the tables they bring
    /// but every run it starts fails, which suits a check that runs no handler.
    public convenience init(
        script: URL,
        files: URL,
        capabilities: AppletCapabilities = [],
        runner: (any AppletRunner)? = nil,
        configure: @escaping AppletConfiguration = { _ in }
    ) {
        self.init(
            script: script,
            files: files,
            capabilities: capabilities,
            runner: runner,
            configure: configure,
            stateStore: AppletStateStore(script: script)
        )
    }

    init(
        script: URL,
        files: URL,
        capabilities: AppletCapabilities = [],
        runner: (any AppletRunner)? = nil,
        configure: @escaping AppletConfiguration = { _ in },
        stateStore: AppletStateStore
    ) {
        self.configure = configure
        self.stateStore = stateStore
        scriptURL = script
        let files = AppletFiles(root: files)
        self.files = files
        scriptFolder = files.relativeFolder(of: script)
        self.capabilities = capabilities
        self.runner = runner
    }

    // MARK: - Public API

    /// Whether the script has drawn an interface, which stays up when a later render fails.
    public var hasInterface: Bool { tree != nil }

    /// What the script printed, oldest first.
    public var logLines: [String] { log.map(\.text) }

    /// Whether a run the script asked for is waiting or running.
    public var hasActiveRuns: Bool {
        runs.values.contains { !$0.isFinished }
    }

    /// The interface as indented text, one element a line, for a reader that cannot see it.
    public var outline: String {
        tree.map { AppletOutline.text($0, values: values) } ?? ""
    }

    /// Loads the script the first time; afterwards waits for whatever is already under way.
    public func ensureLoaded() async {
        if started {
            await tail?.value
        } else {
            await reload()
        }
    }

    /// Reads the script file again and starts over with a fresh interpreter, keeping what the controls hold.
    public func reload() async {
        for key in Array(pendingPlotUpdates.keys) { cancelPlotUpdates(key) }
        started = true
        await enqueue { [self] in
            runtime?.shutdown()
            runtime = nil
            log = []
            moduleLookups = [:]
            switch readScript() {
            case .failure(let failure):
                tree = nil
                problem = failure
            case .success(let script):
                let runtime = AppletRuntime(
                    files: files,
                    scriptFolder: scriptFolder,
                    stateStore: stateStore,
                    capabilities: capabilities,
                    configure: configure
                )
                self.runtime = runtime
                let step = await runtime.load(script: script, values: values, runs: runSnapshot)
                if step.tree == nil { tree = nil }
                apply(step)
            }
            isStarting = false
        }
    }

    /// Draws again because the project's files may have changed. Requests made while one is waiting fold into it.
    ///
    /// When a module the script required has changed, or a file `require` looked for has appeared, the script is
    /// loaded again instead, since its top level is what ran the modules. That holds even when the last load
    /// failed, so fixing a module brings the applet back.
    public func refresh() {
        if modulesChanged {
            // Forgotten now, so refreshes asked for before the reload starts do not ask for another.
            moduleLookups = [:]
            Task { await reload() }
            return
        }
        guard runtime != nil, !refreshQueued else { return }
        refreshQueued = true
        Task {
            await enqueue { [self] in
                refreshQueued = false
                guard let runtime else { return }
                apply(await runtime.step(nil, values: values, runs: runSnapshot))
            }
        }
    }

    /// Stops the script and lets its interpreter go, and stops the runs it asked for.
    public func stop() {
        pendingChanges.values.forEach { $0.cancel() }
        pendingChanges = [:]
        for key in Array(pendingPlotUpdates.keys) { cancelPlotUpdates(key) }
        runtime?.shutdown()
        runtime = nil
        for id in runs.keys where runs[id]?.state == .queued {
            runs[id]?.state = .cancelled
            runs[id]?.finishedAt = Date()
        }
        currentRun?.task.cancel()
    }

    // MARK: - Running

    /// Runs the script's handler for `event`, if it has one, and draws again.
    func send(_ event: AppletEvent?) async {
        await enqueue { [self] in
            guard let runtime else { return }
            apply(await runtime.step(event, values: values, runs: runSnapshot))
        }
    }

    /// Runs one display callback against current controls. Only explicit script logging changes the UI on success.
    func drawFrame(_ frame: LiveCanvasFrame, id: String, revision: Int, elapsed: Double) async -> String? {
        guard let runtime else { return nil }
        return await runtime.drawFrame(
            frame, id: id, revision: revision, elapsed: elapsed, values: values, runs: runSnapshot
        ) { step in
            guard self.runtime === runtime else { return }
            noteModules(step.moduleLookups)
            if !step.log.isEmpty { log = Array((log + step.log).suffix(AppletRuntime.maxLogLines)) }
            if step.isDead {
                problem = step.problem
                self.runtime = nil
            }
        }
    }

    private func readScript() -> Result<String, AppletProblem> {
        let name = scriptURL.lastPathComponent
        do {
            let size = try scriptURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= Self.maxScriptBytes else {
                return .failure(AppletProblem(
                    kind: .load,
                    message: "\(name) is larger than \(Self.maxScriptBytes >> 10) KB, the most a script may be."
                ))
            }
            guard let script = String(data: try Data(contentsOf: scriptURL), encoding: .utf8) else {
                return .failure(AppletProblem(kind: .load, message: "\(name) is not UTF-8 text."))
            }
            return .success(script)
        } catch {
            return .failure(AppletProblem(kind: .load, message: "\(name) could not be read: \(error.localizedDescription)"))
        }
    }

    private var modulesChanged: Bool {
        moduleLookups.values.contains { files.modificationDate($0.path) != $0.modified }
    }

    /// Keeps the first look at each file: a change since then is what a refresh looks for.
    private func noteModules(_ lookups: [AppletModules.Lookup]) {
        for lookup in lookups where moduleLookups[lookup.path] == nil {
            moduleLookups[lookup.path] = lookup
        }
    }

    private func enqueue(_ work: @escaping @MainActor () async -> Void) async {
        let previous = tail
        let task = Task { @MainActor in
            await previous?.value
            await work()
        }
        tail = task
        await task.value
    }

    private func apply(_ step: AppletStep) {
        noteModules(step.moduleLookups)
        for (id, value) in step.writes {
            values[id] = value == .null ? nil : value
        }
        if let tree = step.tree {
            self.tree = tree
            frameRevision = step.frameRevision
            for (id, value) in step.initialValues where values[id] == nil {
                values[id] = value
            }
            // A control that left the interface takes its value with it.
            let nodes = tree.flattened
            let positions = nodes.flatMap(AppletChartAxisOptions.axes).compactMap(\.scrollID)
            let cameraIDs = nodes.compactMap(AppletChartCamera.bindingID)
            let live = Set(nodes.filter(\.kind.holdsValue).map(\.id)).union(positions).union(cameraIDs)
            values = values.filter { live.contains($0.key) }
        }
        problem = step.problem
        log = Array((log + step.log).suffix(AppletRuntime.maxLogLines))
        if step.isDead { runtime = nil }
        takeRuns(from: step)
    }

    // MARK: - Runs

    private var runSnapshot: AppletRunSnapshot {
        AppletRunSnapshot(runs: runs, nextID: nextRunID)
    }

    /// Takes up the runs a step asked for and the ones it asked to stop, then starts the next.
    private func takeRuns(from step: AppletStep) {
        for run in step.queuedRuns {
            runs[run.id] = run
            nextRunID = max(nextRunID, run.id + 1)
        }
        for id in step.cancelledRuns {
            cancelRun(id)
        }
        startNextRun()
    }

    private func cancelRun(_ id: Int) {
        guard let run = runs[id], !run.isFinished else { return }
        if run.state == .running {
            // The run's task reports the outcome once the runner has stopped it.
            if currentRun?.id == id { currentRun?.task.cancel() }
            return
        }
        runs[id]?.state = .cancelled
        runs[id]?.finishedAt = Date()
        runFinished(id)
    }

    /// Starts the oldest waiting run when none is running. Runs go one at a time, in the order they were asked for.
    private func startNextRun() {
        guard currentRun == nil, runtime != nil,
              let next = runs.values.filter({ $0.state == .queued }).min(by: { $0.id < $1.id })
        else {
            return
        }
        let id = next.id
        runs[id]?.state = .running
        runs[id]?.startedAt = Date()
        let runner = runner
        let task = Task { [weak self] in
            let outcome = await runner?.run(next.request, timeout: next.timeout)
                ?? AppletRunOutcome(error: "Nothing runs what this applet asks for here.")
            let wasCancelled = Task.isCancelled
            self?.complete(id, with: outcome, wasCancelled: wasCancelled)
        }
        currentRun = (id, task)
        // Draw again so the script sees the run as running.
        refresh()
    }

    private func complete(_ id: Int, with outcome: AppletRunOutcome, wasCancelled: Bool) {
        if currentRun?.id == id { currentRun = nil }
        runs[id]?.outcome = AppletRun.trimmed(outcome)
        runs[id]?.state = wasCancelled ? .cancelled : outcome.succeeded ? .done : .failed
        runs[id]?.finishedAt = Date()
        runFinished(id)
        startNextRun()
    }

    /// Tells the script a run ended, through the `on_done` it gave the run, and forgets the oldest finished runs.
    private func runFinished(_ id: Int) {
        let finished = runs.values.filter(\.isFinished).sorted { $0.id > $1.id }
        for old in finished.dropFirst(AppletRun.maxFinished) where old.id != id {
            runs[old.id] = nil
        }
        Task {
            await enqueue { [self] in
                guard let runtime else { return }
                apply(await runtime.finish(run: id, values: values, runs: runSnapshot))
            }
        }
    }

    // MARK: - Controls

    func node(_ id: String) -> AppletNode? {
        tree?.flattened.first { $0.id == id }
    }

    func value(for node: AppletNode) -> AppletValue {
        values[node.id] ?? AppletRuntime.initialValue(for: node) ?? .null
    }

    /// Scrolling is sampled by scripts when they next run and does not dispatch a change.
    func setChartScrollPosition(_ position: AppletValue, id: String) {
        guard let previous = values[id], previous != position,
              position.string != nil || position.number?.isFinite == true else { return }
        values[id] = position
    }

    /// Camera movement is read by Lua when it next runs and never dispatches a change.
    func setChartCameraPose(_ pose: AppletValue, id: String) {
        guard case .chartPose(let azimuth, let inclination) = pose,
              azimuth.isFinite, inclination.isFinite,
              values[id] != nil, values[id] != pose else { return }
        values[id] = pose
    }

    /// A control changed. Its value is stored at once; the script's `on_change` hears about text and sliders a
    /// moment later, so it runs once per pause rather than once per keystroke.
    func setValue(_ value: AppletValue, for node: AppletNode) {
        guard values[node.id] != value else { return }
        values[node.id] = value
        // A pick in a chart or a table, or a change of tab, always draws again: the script decides what to show
        // from it.
        guard node.handlers.contains("change") || node.kind.rendersOnChange else { return }
        pendingChanges[node.id]?.cancel()
        let settles = node.kind == .textfield || node.kind == .texteditor || node.kind == .slider
        pendingChanges[node.id] = Task { [weak self] in
            if settles { try? await Task.sleep(for: .milliseconds(250)) }
            guard !Task.isCancelled, let self else { return }
            pendingChanges[node.id] = nil
            await send(AppletEvent(elementID: node.id, name: "change", value: values[node.id] ?? .null))
        }
    }

    /// Keep only the latest sample for each continuous handler while Lua processes the previous one.
    func updatePlotGesture(_ event: AppletEvent) {
        let id = PlotEventKey(chart: event.elementID, handler: event.name)
        plotUpdates[id] = event
        guard pendingPlotUpdates[id] == nil else { return }
        pendingPlotUpdates[id] = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(33))
                guard !Task.isCancelled, let self else { return }
                guard let latest = plotUpdates.removeValue(forKey: id) else {
                    pendingPlotUpdates[id] = nil
                    return
                }
                await send(latest)
            }
        }
    }

    /// Discard the pending sample when the completed drag carries its final position.
    func finishPlotUpdates(id: String, handler: String) {
        cancelPlotUpdates(PlotEventKey(chart: id, handler: handler))
    }

    private func cancelPlotUpdates(_ id: PlotEventKey) {
        pendingPlotUpdates.removeValue(forKey: id)?.cancel()
        plotUpdates[id] = nil
    }

    func tap(_ node: AppletNode) {
        guard node.handlers.contains("tap") else { return }
        Task { await send(AppletEvent(elementID: node.id, name: "tap")) }
    }

    func submit(_ node: AppletNode) {
        guard node.handlers.contains("submit") else { return }
        Task { await send(AppletEvent(elementID: node.id, name: "submit", value: values[node.id] ?? .null)) }
    }
}
