import Foundation
import Observation
import LuaSandbox

/// A running applet: the interface its script last described and the values its controls hold.
///
/// The script is a file, read again whenever the session is reloaded, or text the host holds, such as a script kept
/// in a database, which it hands over again with `reload(source:)`. Steps into the script run one at a time, in the
/// order they were asked for.
@MainActor @Observable
public final class AppletSession {
    public static let maxScriptBytes = 256 << 10

    /// Where the script comes from.
    private enum Script {
        case file(URL)
        case text(String, name: String)
    }

    /// The Lua file the applet is; nil for a script the host gave as text.
    public var scriptURL: URL? {
        guard case .file(let url) = script else { return nil }
        return url
    }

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
    /// Where a handler last asked to scroll with `ui.scroll_to`; the scroll views watch it.
    private(set) var scrollRequest: AppletScrollRequest?
    /// The question a `confirm` setting asks before its handler runs, while it is waiting for an answer.
    private(set) var confirmation: AppletConfirmation?
    /// The message a handler raised with `ui.alert`, until the person dismisses it.
    private(set) var alert: AppletAlert?
    /// The text field or editor a handler asked to focus, until it has.
    private(set) var focusRequest: AppletFocusRequest?
    @ObservationIgnored private var nextFocusSerial = 1
    /// How many times the script has been loaded, which a confirmation notes so it cannot outlive its script.
    @ObservationIgnored private var loadCount = 0
    /// The columns the person hid and moved in each customizable table, kept while the session lives.
    let tableColumns = AppletTableColumns()

    @ObservationIgnored private var script: Script
    /// Where `State` is kept; nil for a script given as text, which has no `State`.
    @ObservationIgnored private let stateStore: AppletStateStore?
    @ObservationIgnored private let configure: AppletConfiguration
    /// The folder `fs` and `require` reach; nil when the host gave none.
    @ObservationIgnored private let files: AppletFiles?
    /// The script's folder as a path from the files' root, where `require` looks first; nil outside the files.
    @ObservationIgnored private let scriptFolder: String?
    /// The files `require` looked at since the script was loaded, by path, with when each last changed.
    @ObservationIgnored private var moduleLookups: [String: AppletModules.Lookup] = [:]
    @ObservationIgnored private let runner: (any AppletRunner)?
    @ObservationIgnored private var nextRunID = 1
    /// The run going in each lane.
    @ObservationIgnored private var currentRuns: [String: (id: Int, task: Task<Void, Never>)] = [:]
    /// What running runs printed that the script's `on_output` has not been handed yet, by run id.
    @ObservationIgnored private var pendingOutput: [Int: String] = [:]
    @ObservationIgnored private var outputFlush: Task<Void, Never>?
    /// The script's timers, by id.
    @ObservationIgnored private var timerTasks: [Int: Task<Void, Never>] = [:]
    /// Timers whose tick is waiting its turn, so a slow script is not handed a pile of them.
    @ObservationIgnored private var queuedTicks: Set<Int> = []
    /// Whether timers tick. The last view to leave the screen turns them off.
    @ObservationIgnored private var timersActive = true
    /// How many views show the applet to the person. A count, since one session can be drawn in several places.
    private var visibleViews = 0
    private(set) var runtime: AppletRuntime?
    private(set) var frameRevision = 0
    @ObservationIgnored private var started = false
    @ObservationIgnored private var tail: Task<Void, Never>?
    @ObservationIgnored private var refreshQueued = false
    @ObservationIgnored private var pendingChanges: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private let hovers = AppletHoverThrottle()

    private struct PlotEventKey: Hashable {
        let chart: String
        let handler: String
    }

    @ObservationIgnored private var plotUpdates: [PlotEventKey: AppletEvent] = [:]
    @ObservationIgnored private var pendingPlotUpdates: [PlotEventKey: Task<Void, Never>] = [:]

    // MARK: - Init

    /// `files` is the one folder the script's `fs` functions reach. `capabilities` says what the script may run, and
    /// `runner` runs it, one run at a time. A script given capabilities without a runner finds the tables they bring
    /// but every run it starts fails, which suits a check that runs no handler. `configure` installs the host's own
    /// functions.
    public convenience init(
        script: URL,
        files: URL,
        capabilities: AppletCapabilities = [],
        runner: (any AppletRunner)? = nil,
        configure: @escaping AppletConfiguration = { _, _ in }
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

    /// A script the host holds as text rather than as a file, such as one kept in a database. `name` names it in
    /// messages. The script reaches `files` through `fs` and `require` when the host gives a folder, and has neither
    /// when it does not. It has no `State`, which is kept per script file: a host that keeps scripts elsewhere keeps
    /// their data there too, through functions of its own that `configure` installs.
    public convenience init(
        source: String,
        name: String,
        files: URL? = nil,
        capabilities: AppletCapabilities = [],
        runner: (any AppletRunner)? = nil,
        configure: @escaping AppletConfiguration = { _, _ in }
    ) {
        self.init(
            script: .text(source, name: name),
            files: files.map(AppletFiles.init(root:)),
            scriptFolder: nil,
            capabilities: capabilities,
            runner: runner,
            configure: configure,
            stateStore: nil
        )
    }

    convenience init(
        script: URL,
        files: URL,
        capabilities: AppletCapabilities = [],
        runner: (any AppletRunner)? = nil,
        configure: @escaping AppletConfiguration = { _, _ in },
        stateStore: AppletStateStore
    ) {
        let files = AppletFiles(root: files)
        self.init(
            script: .file(script),
            files: files,
            scriptFolder: files.relativeFolder(of: script),
            capabilities: capabilities,
            runner: runner,
            configure: configure,
            stateStore: stateStore
        )
    }

    private init(
        script: Script,
        files: AppletFiles?,
        scriptFolder: String?,
        capabilities: AppletCapabilities,
        runner: (any AppletRunner)?,
        configure: @escaping AppletConfiguration,
        stateStore: AppletStateStore?
    ) {
        self.script = script
        self.files = files
        self.scriptFolder = scriptFolder
        self.capabilities = capabilities
        self.runner = runner
        self.configure = configure
        self.stateStore = stateStore
    }

    // MARK: - Public API

    /// Whether the script has drawn an interface, which stays up when a later render fails.
    public var hasInterface: Bool { tree != nil }

    /// What the script printed, oldest first.
    public var logLines: [String] { log.map(\.text) }

    /// Whether a view shows the applet to the person. A view made with `countsAsOnScreen: false` does not count.
    public var isOnScreen: Bool { visibleViews > 0 }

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

    /// Starts over with `source` as the script and a fresh interpreter, keeping what the controls hold. Only for a
    /// session made from text: a script file is read again by `reload()`.
    public func reload(source: String) async {
        guard case .text(_, let name) = script else {
            assertionFailure("reload(source:) is for a session made from text; its script is a file")
            await reload()
            return
        }
        script = .text(source, name: name)
        await reload()
    }

    /// Reads the script file again, or takes the text the session holds, and starts over with a fresh interpreter,
    /// keeping what the controls hold.
    public func reload() async {
        for key in Array(pendingPlotUpdates.keys) { cancelPlotUpdates(key) }
        hovers.cancel()
        confirmation = nil
        started = true
        await enqueue { [self] in
            loadCount += 1
            confirmation = nil
            stopTimers()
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
        hovers.cancel()
        confirmation = nil
        stopTimers()
        outputFlush?.cancel()
        outputFlush = nil
        pendingOutput = [:]
        runtime?.shutdown()
        runtime = nil
        for id in runs.keys where runs[id]?.state == .queued {
            runs[id]?.state = .cancelled
            runs[id]?.finishedAt = Date()
        }
        currentRuns.values.forEach { $0.task.cancel() }
    }

    /// Lets the script's timers tick, or holds them. A held timer ticks again at its next interval once let go.
    ///
    /// Views do this themselves: timers tick once one appears and are held when the last one is gone. Call it to hold
    /// the timers of a session no view has shown yet.
    public func setTimersActive(_ isActive: Bool) {
        timersActive = isActive
    }

    // MARK: - Views

    /// A view began showing the applet.
    func viewAppeared() {
        visibleViews += 1
        timersActive = true
    }

    /// A view stopped showing the applet. Timers go on while another still shows it.
    func viewDisappeared() {
        visibleViews = max(0, visibleViews - 1)
        if visibleViews == 0 { timersActive = false }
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
        switch script {
        case .file(let url):
            return readScript(at: url)
        case .text(let source, let name):
            guard source.utf8.count <= Self.maxScriptBytes else {
                return .failure(AppletProblem(
                    kind: .load,
                    message: "\(name) is larger than \(Self.maxScriptBytes >> 10) KB, the most a script may be."
                ))
            }
            return .success(source)
        }
    }

    private func readScript(at scriptURL: URL) -> Result<String, AppletProblem> {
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
        guard let files else { return false }
        return moduleLookups.values.contains { files.modificationDate($0.path) != $0.modified }
    }

    /// Keeps the first look at each file: a change since then is what a refresh looks for.
    private func noteModules(_ lookups: [AppletModules.Lookup]) {
        for lookup in lookups where moduleLookups[lookup.path] == nil {
            moduleLookups[lookup.path] = lookup
        }
    }

    private func enqueue(_ work: @escaping @MainActor () async -> Void) async {
        await schedule(work).value
    }

    /// Puts `work` after everything already asked for. The place in line is taken now, before this returns.
    @discardableResult
    private func schedule(_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let previous = tail
        let task = Task { @MainActor in
            await previous?.value
            await work()
        }
        tail = task
        return task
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
                .union(nodes.compactMap(AppletTableSort.valueID))
            values = values.filter { live.contains($0.key) }
            if let confirmation, !confirmation.isAsked(in: tree) { self.confirmation = nil }
            hovers.keep(Set(nodes.filter { $0.handlers.contains("hover") }.map(\.id)))
        }
        if let target = step.scrollTarget, let tree {
            // An id the interface does not have scrolls nowhere, as SwiftUI would.
            let serial = (scrollRequest?.serial ?? 0) + 1
            scrollRequest = AppletScrollRequest(target, in: tree, serial: serial) ?? scrollRequest
        }
        problem = step.problem
        log = Array((log + step.log).suffix(AppletRuntime.maxLogLines))
        takeInteractions(from: step)
        if step.isDead {
            runtime = nil
            stopTimers()
        } else if let timers = step.timers {
            setTimers(timers)
        }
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
            if let current = currentRuns[run.lane], current.id == id { current.task.cancel() }
            return
        }
        runs[id]?.state = .cancelled
        runs[id]?.finishedAt = Date()
        runFinished(id)
    }

    /// Starts the oldest waiting run of each lane that has none running. Runs in a lane go one at a time, in the
    /// order they were asked for; lanes run side by side.
    private func startNextRun() {
        guard runtime != nil else { return }
        let waiting = runs.values.filter { $0.state == .queued }.sorted { $0.id < $1.id }
        var started = false
        for next in waiting where currentRuns[next.lane] == nil {
            start(next)
            started = true
        }
        // Draw again so the script sees the runs as running.
        if started { refresh() }
    }

    private func start(_ run: AppletRun) {
        let id = run.id
        runs[id]?.state = .running
        runs[id]?.startedAt = Date()
        let runner = runner
        let task = Task { [weak self] in
            let (chunks, sink) = AsyncStream.makeStream(of: String.self)
            let reader = Task { @MainActor [weak self] in
                for await chunk in chunks { self?.receive(chunk, fromRun: id) }
            }
            let outcome = await runner?.run(run.request, timeout: run.timeout) { sink.yield($0) }
                ?? AppletRunOutcome(error: "Nothing runs what this applet asks for here.")
            // Everything printed reaches the script before it hears that the run ended.
            sink.finish()
            await reader.value
            let wasCancelled = Task.isCancelled
            self?.complete(id, with: outcome, wasCancelled: wasCancelled)
        }
        currentRuns[run.lane] = (id, task)
    }

    /// Keeps what a running run printed, and hands it to the script's `on_output` a moment later, together with
    /// whatever else is printed meanwhile, so a chatty run does not render the applet once per line.
    private func receive(_ chunk: String, fromRun id: Int) {
        guard let run = runs[id], run.state == .running else { return }
        runs[id]?.streamedOutput = AppletRun.trimmed(run.streamedOutput + chunk)
        pendingOutput[id] = AppletRun.trimmed((pendingOutput[id] ?? "") + chunk)
        guard outputFlush == nil else { return }
        outputFlush = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            self?.flushOutput()
        }
    }

    private func flushOutput() {
        outputFlush?.cancel()
        outputFlush = nil
        guard !pendingOutput.isEmpty else { return }
        let chunks = pendingOutput
        pendingOutput = [:]
        schedule { [self] in
            guard let runtime else { return }
            apply(await runtime.output(chunks, values: values, runs: runSnapshot))
        }
    }

    private func complete(_ id: Int, with outcome: AppletRunOutcome, wasCancelled: Bool) {
        if let lane = runs[id]?.lane, currentRuns[lane]?.id == id { currentRuns[lane] = nil }
        if pendingOutput[id] != nil { flushOutput() }
        var outcome = outcome
        // A runner that streamed may leave the whole output to what it streamed.
        if outcome.output.isEmpty, let run = runs[id] { outcome.output = run.streamedOutput }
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
        schedule { [self] in
            guard let runtime else { return }
            apply(await runtime.finish(run: id, values: values, runs: runSnapshot))
        }
    }

    // MARK: - Timers

    /// Starts the timers the script now keeps and stops the ones it let go, leaving the rest ticking as they were.
    private func setTimers(_ timers: [Int: Double]) {
        for (id, task) in timerTasks where timers[id] == nil {
            task.cancel()
            timerTasks[id] = nil
        }
        for (id, seconds) in timers where timerTasks[id] == nil {
            timerTasks[id] = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(seconds))
                    guard !Task.isCancelled, let self else { return }
                    tick(id)
                }
            }
        }
    }

    private func tick(_ id: Int) {
        guard timersActive, runtime != nil, !queuedTicks.contains(id) else { return }
        queuedTicks.insert(id)
        schedule { [self] in
            queuedTicks.remove(id)
            guard let runtime, timerTasks[id] != nil else { return }
            apply(await runtime.tick(timer: id, values: values, runs: runSnapshot))
        }
    }

    private func stopTimers() {
        timerTasks.values.forEach { $0.cancel() }
        timerTasks = [:]
        queuedTicks = []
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
            || node.kind == .colorpicker
        pendingChanges[node.id] = Task { [weak self] in
            if settles { try? await Task.sleep(for: .milliseconds(250)) }
            guard !Task.isCancelled, let self else { return }
            pendingChanges[node.id] = nil
            await send(AppletEvent(elementID: node.id, name: "change", value: values[node.id] ?? .null))
        }
    }

    /// The person sorted a table. The sort is kept with the values, where `ui.sort` reads it, and the applet draws
    /// again so that `render()` can show it.
    func setTableSort(_ sort: AppletValue, for table: AppletNode) {
        guard let id = AppletTableSort.valueID(of: table), values[id] != sort else { return }
        values[id] = sort
        refresh()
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

    /// The person clicked `node`. A table's button column hands over the key of the row it was clicked in. An
    /// element with a `confirm` setting asks first, and its handler runs only once the person goes ahead.
    func tap(_ node: AppletNode, value: AppletValue = .null) {
        guard node.handlers.contains("tap") else { return }
        let event = AppletEvent(elementID: node.id, name: "tap", value: value)
        if var confirmation = AppletConfirmation(node, event: event) {
            confirmation.load = loadCount
            self.confirmation = confirmation
            return
        }
        Task { await send(event) }
    }

    /// The pointer moved into or out of `node`. Its `on_hover` hears where the pointer settled, not every crossing.
    func hover(_ node: AppletNode, inside: Bool) {
        guard node.handlers.contains("hover") else { return }
        hovers.update(node.id, inside: inside) { [weak self] id, inside in
            await self?.send(AppletEvent(elementID: id, name: "hover", value: .bool(inside)))
        }
    }

    func submit(_ node: AppletNode) {
        guard node.handlers.contains("submit") else { return }
        Task { await send(AppletEvent(elementID: node.id, name: "submit", value: values[node.id] ?? .null)) }
    }

    // MARK: - Acting for the person

    /// Runs `node`'s `on_tap` for a host acting on the person's behalf and waits until the applet has drawn again.
    /// False when the element asks for confirmation first: the question goes up for the person to answer, and the
    /// handler runs only if they go ahead.
    func tapAndWait(_ node: AppletNode) async -> Bool {
        let event = AppletEvent(elementID: node.id, name: "tap")
        if var confirmation = AppletConfirmation(node, event: event) {
            confirmation.load = loadCount
            self.confirmation = confirmation
            return false
        }
        await send(event)
        return true
    }

    /// Sets `node` for a host acting on the person's behalf and waits until the script has heard about it, with no
    /// pause for typing to settle. A control that renders on change draws again even without an `on_change`.
    func setAndWait(_ value: AppletValue, for node: AppletNode) async {
        pendingChanges.removeValue(forKey: node.id)?.cancel()
        values[node.id] = value
        if node.handlers.contains("change") {
            await send(AppletEvent(elementID: node.id, name: "change", value: value))
        } else if node.kind.rendersOnChange {
            await send(nil)
        }
    }

    /// Runs `node`'s `on_submit` with what it holds, and waits until the applet has drawn again.
    func submitAndWait(_ node: AppletNode) async {
        await send(AppletEvent(elementID: node.id, name: "submit", value: values[node.id] ?? .null))
    }

    // MARK: - Confirmations, alerts and focus

    /// The person went ahead with `confirmation`: its handler runs, unless the script has started over or drawn
    /// another element in its place since it asked, by the time the handler's turn comes.
    func confirm(_ confirmation: AppletConfirmation) async {
        if self.confirmation == confirmation { self.confirmation = nil }
        await enqueue { [self] in
            guard let runtime, let tree, confirmation.load == loadCount, confirmation.isAsked(in: tree) else { return }
            apply(await runtime.step(confirmation.event, values: values, runs: runSnapshot))
        }
    }

    /// The person turned the question down, or it closed: the handler does not run.
    func dismissConfirmation() {
        confirmation = nil
    }

    func dismissAlert() {
        alert = nil
    }

    /// The field `request` named has the keyboard, so the request is done with.
    func focusTaken(_ request: AppletFocusRequest) {
        if focusRequest == request { focusRequest = nil }
    }

    private func takeInteractions(from step: AppletStep) {
        if let alert = step.alert { self.alert = alert }
        if let id = step.focus {
            focusRequest = AppletFocusRequest(elementID: id, serial: nextFocusSerial)
            nextFocusSerial += 1
        } else if let request = focusRequest, let tree = step.tree,
                  !tree.flattened.contains(where: { $0.id == request.elementID }) {
            // The field left the interface before it could take the keyboard; a later one by that id should not.
            focusRequest = nil
        }
    }
}
