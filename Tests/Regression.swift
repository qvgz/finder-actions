import Foundation

@main
enum Regression {
    static func main() throws {
        let manager = FileManager.default
        let suite = "FinderActions.Tests." + UUID().uuidString
        let root = manager.temporaryDirectory.appendingPathComponent(suite)
        let defaults = UserDefaults(suiteName: suite)!
        let folder = root.appendingPathComponent("Actions")
        let bundle = root.appendingPathComponent("Bundle")
        let catalog = ScriptCatalog(directory: folder, bundled: bundle, defaults: defaults, receipts: defaults)
        try manager.createDirectory(at: bundle, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? manager.removeItem(at: root)
        }
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let resource = bundle.appendingPathComponent("A.sh")
        let installed = folder.appendingPathComponent("A.sh")
        let custom = folder.appendingPathComponent("B.sh")
        let imported = root.appendingPathComponent("C.sh")
        let first = Data("#!/bin/sh\n# 初版\n".utf8)
        let second = Data("#!/bin/sh\n# 新版\n".utf8)
        let output = root.appendingPathComponent("result")
        try first.write(to: resource)
        try first.write(to: custom)
        let note = folder.appendingPathComponent("note")
        try Data("hello".utf8).write(to: note)
        try Data("#!/bin/sh\nprintf '%s\\n' \"$#\" \"$1\" >> '\(output.path)'\n".utf8).write(to: imported)

        let unknown = folder.appendingPathComponent("Unknown.sh")
        try first.write(to: bundle.appendingPathComponent("Unknown.sh"))
        try second.write(to: unknown)
        let initial = try catalog.refresh()
        precondition(initial.conflicts == ["Unknown.sh"])
        try checkFile(unknown, second)
        try manager.removeItem(at: bundle.appendingPathComponent("Unknown.sh"))
        try manager.removeItem(at: unknown)
        precondition(initial.enabled.map(\.name) == ["A"] && initial.actions.count == 2)
        precondition(!manager.isExecutableFile(atPath: note.path))
        let withImport = try catalog.refresh(importing: imported)
        precondition(withImport.enabled.map(\.name) == ["A", "C"])
        let a = withImport.enabled[0], c = withImport.enabled[1]
        var tags = MenuActionTags()
        let old = tags.tag(for: a.id)
        let other = tags.tag(for: c.id)
        precondition(tags.resolve(old, enabled: [c, a]) == a.id)
        precondition(tags.resolve(old, enabled: [c]) == nil && old != other)
        print("PASS 首次、手动放入、主动导入、菜单重排和移除")

        try Data("invalid".utf8).write(to: resource)
        do {
            _ = try catalog.refresh()
            fatalError("无效升级未中止")
        } catch ScriptCatalog.CatalogError.invalidScript {}
        try checkFile(installed, first)
        try second.write(to: resource)
        let updated = try catalog.refresh()
        precondition(updated.enabled.first?.summaryZH == "新版")
        try checkFile(installed, second)
        try first.write(to: installed)
        precondition(catalog.executableScriptURL(for: a) == nil)
        let conflict = try catalog.refresh()
        precondition(conflict.conflicts == ["A.sh"] && conflict.enabled == [c])
        try checkFile(installed, first)
        try manager.moveItem(at: installed, to: root.appendingPathComponent("saved"))
        try manager.createDirectory(at: installed, withIntermediateDirectories: false)
        let nested = installed.appendingPathComponent("keep")
        try first.write(to: nested)
        let collision = try catalog.refresh()
        precondition(collision.conflicts == ["A.sh"])
        try checkFile(nested, first)
        print("PASS 升级中止保留原件、正常升级、修改冲突、同名目录")

        // 诊断模式同步等待无害脚本，直接核对真实进程收到的参数。
        defaults.set(true, forKey: Diagnostics.enabledKey)
        let target = root.appendingPathComponent("测试 ' & #").path
        var request = URLComponents()
        request.scheme = AppConstants.urlScheme
        request.host = "open"
        func run(_ path: String, extra: [URLQueryItem] = []) {
            request.queryItems = [URLQueryItem(name: "action", value: c.id),
                                  URLQueryItem(name: "path", value: path)] + extra
            FinderActionRunner.run(url: request.url!, catalog: catalog)
        }
        run("relative")
        run(target, extra: [URLQueryItem(name: "path", value: target)])
        let moved = root.appendingPathComponent("moved")
        try manager.moveItem(at: folder, to: moved)
        try manager.createSymbolicLink(at: folder, withDestinationURL: moved)
        run(target)
        precondition(!manager.fileExists(atPath: output.path))
        try manager.removeItem(at: folder)
        try manager.moveItem(at: moved, to: folder)
        run(target)
        try checkFile(output, Data("1\n\(target)\n".utf8))
        print("PASS 拒绝相对路径、重复参数和链接目录，真实脚本只运行一次且参数完整")

        let saved = defaults.data(forKey: FinderActionStore.actionsKey)
        try manager.moveItem(at: folder, to: moved)
        try manager.createSymbolicLink(at: folder, withDestinationURL: moved)
        do {
            _ = try catalog.refresh()
            fatalError("错误目录不应刷新")
        } catch ScriptCatalog.CatalogError.unsafeActionsDirectory {}
        precondition(saved != nil && defaults.data(forKey: FinderActionStore.actionsKey) == saved)
        try manager.removeItem(at: folder)
        try manager.moveItem(at: moved, to: folder)
        FinderActionStore.save([], to: defaults)
        let empty = try catalog.refresh()
        precondition(empty.enabled.isEmpty)
        let corrupt = Data("bad".utf8)
        defaults.set(corrupt, forKey: FinderActionStore.actionsKey)
        do {
            _ = try catalog.refresh()
            fatalError("损坏数据被接受")
        } catch is DecodingError {}
        precondition(defaults.data(forKey: FinderActionStore.actionsKey) == corrupt)
        print("PASS 主动清空与损坏数据保护")

        var host = HostLifetime()
        host.beginRequest()
        host.beginRequest()
        precondition(!host.openSettings() && !host.finishRequest() && host.finishRequest())
        var settings = HostLifetime()
        precondition(settings.openSettings())
        settings.beginRequest()
        precondition(!settings.finishRequest())
        settings.beginRequest()
        precondition(!settings.closeSettings() && settings.finishRequest())
        var reopened = HostLifetime()
        reopened.beginRequest()
        reopened.reopenSettings()
        precondition(!reopened.finishRequest())
        print("PASS 临时宿主、并发批次、设置窗口存续及主动关闭")
    }

    static func checkFile(_ url: URL, _ expected: Data) throws {
        let actual = try Data(contentsOf: url)
        precondition(actual == expected, url.lastPathComponent)
    }
}
