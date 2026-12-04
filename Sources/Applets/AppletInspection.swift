import Foundation

/// Runs an applet's script the way the pane would, without showing it, and reports what happened: for the agent that
/// wrote the script to check its work.
public enum AppletInspection {
    static let logTail = 40

    /// What loading `script` and rendering it once produced: the script's error if it has one, an outline of the
    /// interface it drew, and what it printed. `files` is the folder its `fs` functions reach. `capabilities` are the
    /// ones the pane would grant, so the script finds the same tables; no handler runs, so nothing is run.
    public static func report(
        script: URL,
        files: URL,
        capabilities: AppletCapabilities = [],
        configure: @escaping AppletConfiguration = { _ in }
    ) async -> String {
        let session = AppletSession(
            script: script,
            files: files,
            capabilities: capabilities,
            configure: configure,
            stateStore: AppletStateStore(script: script, preview: true)
        )
        await session.reload()
        defer { session.stop() }

        var sections: [String] = []
        if let problem = session.problem {
            sections.append("error (\(problem.kind.rawValue)): \(problem.message)")
        } else {
            sections.append("The script loaded and rendered.")
        }
        if session.hasInterface {
            sections.append("interface:\n" + session.outline)
        }
        let log = session.logLines.suffix(logTail)
        if !log.isEmpty {
            sections.append("log:\n" + log.joined(separator: "\n"))
        }
        return sections.joined(separator: "\n\n")
    }
}
