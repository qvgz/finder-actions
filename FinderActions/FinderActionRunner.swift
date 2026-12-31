import Foundation

enum FinderActionRunner {
    static func run(url: URL, catalog: ScriptCatalog = .live) {
        let defaults = catalog.defaults
        defaults.synchronize()
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme == AppConstants.urlScheme, components.host == "open",
              components.queryItems?.count == 2,
              let actionID = components.queryItems?.first(where: { $0.name == "action" })?.value,
              let path = components.queryItems?.first(where: { $0.name == "path" })?.value,
              path.hasPrefix("/"), !path.utf8.contains(0)
        else {
            Diagnostics.log("Rejected malformed action URL", defaults: defaults)
            return
        }

        let actions = FinderActionStore.load(from: defaults)
        guard let action = actions.first(where: { $0.id == actionID }),
              let scriptURL = catalog.executableScriptURL(for: action)
        else {
            Diagnostics.log("Action is unavailable: id=\(actionID)", defaults: defaults)
            return
        }

        let process = Process()
        process.executableURL = scriptURL
        process.arguments = [path]
        if Diagnostics.isEnabled(in: defaults) {
            runWithDiagnostics(process, action: action, targetPath: path, defaults: defaults)
        } else {
            do {
                try process.run()
            } catch {
                Diagnostics.log("Failed to start \(action.name): \(error.localizedDescription)", defaults: defaults)
            }
        }
    }

    private static func runWithDiagnostics(
        _ process: Process,
        action: FinderActionDefinition,
        targetPath: String,
        defaults: UserDefaults
    ) {
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("finder-actions-\(UUID().uuidString).log")
        _ = FileManager.default.createFile(atPath: outputURL.path, contents: nil)
        guard let outputHandle = try? FileHandle(forWritingTo: outputURL) else {
            Diagnostics.log("Could not create script output file for \(action.name)", defaults: defaults)
            return
        }
        defer {
            try? outputHandle.close()
            try? FileManager.default.removeItem(at: outputURL)
        }

        process.standardOutput = outputHandle
        process.standardError = outputHandle
        do {
            Diagnostics.log("Starting script \(action.scriptFileName), target=\(targetPath)", defaults: defaults)
            try process.run()
            process.waitUntilExit()
            try outputHandle.synchronize()
            let output = (try? String(contentsOf: outputURL, encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !output.isEmpty {
                logScriptOutput(output, actionName: action.name, defaults: defaults)
            }
            Diagnostics.log(
                "Script finished [\(action.name)]: status=\(process.terminationStatus), reason=\(process.terminationReason.rawValue)",
                defaults: defaults
            )
        } catch {
            Diagnostics.log("Failed to start \(action.name): \(error.localizedDescription)", defaults: defaults)
        }
    }

    private static func logScriptOutput(_ output: String, actionName: String, defaults: UserDefaults) {
        let chunkSize = 2_000
        var remaining = output[...]
        var part = 1
        while !remaining.isEmpty {
            let end = remaining.index(remaining.startIndex, offsetBy: chunkSize, limitedBy: remaining.endIndex)
                ?? remaining.endIndex
            Diagnostics.log(
                "Script output [\(actionName)] part \(part):\n\(remaining[..<end])",
                defaults: defaults
            )
            remaining = remaining[end...]
            part += 1
        }
    }
}

// 仅由主线程更新。后台批次全部结束后才可退出，不关闭已打开的设置。
struct HostLifetime {
    private var waitingForLaunch = true
    private var hasSettings = false
    private var pending = 0

    mutating func openSettings() -> Bool {
        guard waitingForLaunch else { return false }
        reopenSettings()
        return true
    }

    mutating func reopenSettings() {
        waitingForLaunch = false
        hasSettings = true
    }

    mutating func beginRequest() {
        waitingForLaunch = false
        pending += 1
    }

    mutating func finishRequest() -> Bool {
        pending -= 1
        return pending == 0 && !hasSettings
    }

    mutating func closeSettings() -> Bool {
        hasSettings = false
        return pending == 0
    }
}
