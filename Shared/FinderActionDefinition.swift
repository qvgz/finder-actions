import Foundation

struct FinderActionDefinition: Codable, Hashable, Identifiable {
    let id: String
    let name: String
    let summaryZH: String
    let summaryEN: String
    let scriptFileName: String
}

enum FinderActionStore {
    static let actionsKey = "localizedScriptActions"

    static func load(from defaults: UserDefaults) -> [FinderActionDefinition] {
        (try? read(from: defaults)) ?? []
    }

    // 缺少配置才是首次启动。损坏的配置不可当作空列表回写。
    static func read(from defaults: UserDefaults) throws -> [FinderActionDefinition]? {
        guard let value = defaults.object(forKey: actionsKey) else { return nil }
        guard let data = value as? Data else { throw CocoaError(.coderReadCorrupt) }
        let actions = try JSONDecoder().decode([FinderActionDefinition].self, from: data)
        guard Set(actions.map(\.id)).count == actions.count,
              actions.allSatisfy({ $0.id == "script." + $0.scriptFileName })
        else { throw CocoaError(.coderReadCorrupt) }
        return actions
    }

    @discardableResult
    static func save(_ actions: [FinderActionDefinition], to defaults: UserDefaults) -> Bool {
        guard let data = try? JSONEncoder().encode(actions) else { return false }
        defaults.set(data, forKey: actionsKey)
        return true
    }
}

// Finder 只可靠传递整数 tag。进程内为每个 ID 分配固定值，不回收旧菜单的编号。
struct MenuActionTags {
    private var tags: [String: Int] = [:]

    mutating func tag(for id: String) -> Int {
        if let tag = tags[id] { return tag }
        let tag = tags.count + 1
        tags[id] = tag
        return tag
    }

    func resolve(_ tag: Int, enabled: [FinderActionDefinition]) -> String? {
        enabled.first { tags[$0.id] == tag }?.id
    }
}
