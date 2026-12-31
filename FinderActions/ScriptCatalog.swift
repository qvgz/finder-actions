import CryptoKit
import Darwin
import Foundation

struct ScriptCatalog {
    static var live: ScriptCatalog {
        ScriptCatalog(
            directory: FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/Finder Actions/Actions"),
            bundled: Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/Actions"),
            defaults: AppConstants.sharedDefaults,
            receipts: .standard
        )
    }

    let directory: URL
    let bundled: URL
    let defaults: UserDefaults
    let receipts: UserDefaults

    struct Snapshot {
        let actions: [FinderActionDefinition]
        let enabled: [FinderActionDefinition]
        let conflicts: [String]
        let ignoredFileCount: Int
    }

    private let manager = FileManager.default
    private let receiptKey = "installedBuiltInDigests"

    func refresh(importing source: URL? = nil) throws -> Snapshot {
        let stored = try FinderActionStore.read(from: defaults)
        try prepareDirectory()
        let resources = try contents(bundled)
        var builtIns = Set<String>()
        var conflicts = [String]()
        for resource in resources {
            if try install(resource) {
                builtIns.insert(resource.lastPathComponent)
            } else {
                conflicts.append(resource.lastPathComponent)
            }
        }

        if let source {
            guard !source.lastPathComponent.hasPrefix("."), !isSymbolicLink(source),
                  try actionDefinition(at: source) != nil else { throw CatalogError.invalidScript }
            let destination = directory.appendingPathComponent(source.lastPathComponent)
            guard !itemExistsWithoutFollowingSymbolicLinks(destination),
                  !matches(source.lastPathComponent, in: conflicts)
            else { throw CatalogError.duplicateFileName }
            try publish(Data(contentsOf: source), to: destination, replacing: nil)
        }

        var actions = [FinderActionDefinition]()
        var ignored = 0
        for url in try contents(directory) {
            let name = url.lastPathComponent
            if matches(name, in: conflicts) { continue }
            guard try isTrustedScriptFile(url), let action = try actionDefinition(at: url) else {
                ignored += 1
                continue
            }
            if !manager.isExecutableFile(atPath: url.path) {
                try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            }
            actions.append(action)
        }
        actions.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        var byID = [String: FinderActionDefinition]()
        for action in actions {
            guard byID.updateValue(action, forKey: action.id) == nil else { throw CatalogError.duplicateFileName }
        }
        var enabled = stored?.compactMap { byID[$0.id] }
            ?? actions.filter { builtIns.contains($0.scriptFileName) }
        if let source {
            guard let added = byID["script." + source.lastPathComponent] else { throw CatalogError.unsafeScript }
            if !enabled.contains(added) { enabled.append(added) }
        }
        guard FinderActionStore.save(enabled, to: defaults) else { throw CocoaError(.coderInvalidValue) }
        guard defaults.synchronize() else { throw CocoaError(.fileWriteUnknown) }
        return Snapshot(actions: actions, enabled: enabled, conflicts: conflicts.sorted(), ignoredFileCount: ignored)
    }

    private func contents(_ folder: URL) throws -> [URL] {
        try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
    }

    private func matches(_ name: String, in names: [String]) -> Bool {
        names.contains { name.caseInsensitiveCompare($0) == .orderedSame }
    }

    private var safeDirectory: Bool {
        guard let attributes = try? manager.attributesOfItem(atPath: directory.path) else { return false }
        return attributes[.type] as? FileAttributeType == .typeDirectory
            && (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid()
    }

    private func prepareDirectory() throws {
        if !itemExistsWithoutFollowingSymbolicLinks(directory) {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        guard safeDirectory else { throw CatalogError.unsafeActionsDirectory }
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    }

    // 收据只记录随包内容。无法证明旧副本未改动时保留原件，交给用户处理。
    private func install(_ resource: URL) throws -> Bool {
        let name = resource.lastPathComponent
        let destination = directory.appendingPathComponent(name)
        let data = try Data(contentsOf: resource)
        var digests = receipts.dictionary(forKey: receiptKey) as? [String: Data] ?? [:]
        if itemExistsWithoutFollowingSymbolicLinks(destination) {
            guard try isTrustedScriptFile(destination),
                  try destination.resourceValues(forKeys: [.nameKey]).name == name
            else { return false }
            let current = try Data(contentsOf: destination)
            if current != data {
                guard digests[name] == Data(SHA256.hash(data: current)) else { return false }
                try publish(data, to: destination, replacing: current)
            }
        } else {
            try publish(data, to: destination, replacing: nil)
        }
        digests[name] = Data(SHA256.hash(data: data))
        receipts.set(digests, forKey: receiptKey)
        return true
    }

    // 同目录暂存，首次安装禁止覆盖，升级在原子替换前再次核对原件。
    private func publish(_ data: Data, to destination: URL, replacing original: Data?) throws {
        let staged = directory.appendingPathComponent(".install-" + UUID().uuidString)
        try data.write(to: staged, options: .withoutOverwriting)
        defer { _ = unlink(staged.path) }
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: staged.path)
        guard try isTrustedScriptFile(staged), try Data(contentsOf: staged) == data,
              try actionDefinition(at: staged) != nil else { throw CatalogError.invalidScript }
        if let original {
            guard try isTrustedScriptFile(destination), try Data(contentsOf: destination) == original
            else { throw CatalogError.duplicateFileName }
        }
        guard renamex_np(staged.path, destination.path, original == nil ? UInt32(RENAME_EXCL) : 0) == 0
        else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    func executableScriptURL(for action: FinderActionDefinition) -> URL? {
        let name = action.scriptFileName
        guard safeDirectory, !name.isEmpty, !name.hasPrefix("."), !name.contains("/"),
              !name.utf8.contains(0), action.id == "script." + name else { return nil }
        let url = directory.appendingPathComponent(name)
        guard (try? isTrustedScriptFile(url)) == true, manager.isExecutableFile(atPath: url.path),
              let resources = try? contents(bundled) else { return nil }
        if let resource = resources.first(where: { $0.lastPathComponent.caseInsensitiveCompare(name) == .orderedSame }) {
            guard resource.lastPathComponent == name,
                  let expected = try? Data(contentsOf: resource),
                  (try? Data(contentsOf: url)) == expected else { return nil }
        }
        return url
    }

    private func actionDefinition(at url: URL) throws -> FinderActionDefinition? {
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { return nil }
        guard let text = String(data: try Data(contentsOf: url), encoding: .utf8) else { return nil }
        let lines = text.components(separatedBy: .newlines)
        guard !lines.isEmpty, lines[0].hasPrefix("#!") else { return nil }
        let summaryZH = summary(from: lines, at: 1)
        let summaryEN = summary(from: lines, at: 2)
        let fileName = url.lastPathComponent
        let name = url.deletingPathExtension().lastPathComponent
        guard !name.isEmpty else { return nil }
        return FinderActionDefinition(
            id: "script.\(fileName)",
            name: name,
            summaryZH: summaryZH,
            summaryEN: summaryEN,
            scriptFileName: fileName
        )
    }

    private func summary(from lines: [String], at index: Int) -> String {
        guard lines.indices.contains(index) else { return "" }
        let line = lines[index].trimmingCharacters(in: .whitespacesAndNewlines)
        guard line.hasPrefix("#"), !line.hasPrefix("#!") else { return "" }
        return String(line.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func isTrustedScriptFile(_ url: URL) throws -> Bool {
        let attributes = try manager.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
              let permissions = attributes[.posixPermissions] as? NSNumber
        else { return false }
        return permissions.intValue & 0o022 == 0
    }

    private func isSymbolicLink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
    }

    private func itemExistsWithoutFollowingSymbolicLinks(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil || isSymbolicLink(url)
    }

    enum CatalogError: LocalizedError {
        case invalidScript
        case duplicateFileName
        case unsafeActionsDirectory
        case unsafeScript

        var errorDescription: String? {
            switch self {
            case .invalidScript:
                return "请使用带有文件名的可见脚本，首行应以 #! 开头，例如 #!/bin/bash。"
            case .duplicateFileName:
                return "脚本文件夹中已有同名文件，请先改名再添加。"
            case .unsafeActionsDirectory:
                return "请检查脚本文件夹是否属于当前用户，并确认它不是替身或链接。"
            case .unsafeScript:
                return "脚本的所有者或文件权限不安全，无法添加。"
            }
        }
    }
}
