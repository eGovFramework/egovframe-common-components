import Foundation

extension ManagementTransfer {
    init(reviewing rows: [InstallPlan.Row], local: [Preference], tools: Set<String>, settings: Set<Preference.Key>) {
        self.init(rows: rows.filter { tools.contains($0.id) }, settings: local.filter { settings.contains($0.id) })
    }

    // A system default means an absent key. Removing a local key is allowed only by
    // the Mac settings journal's own undo flow, never by an imported configuration.
    func proposedChanges(local: [Preference]) -> [MacChange] {
        settings.compactMap { item in
            guard item.value != .systemDefault,
                  let before = local.first(where: { $0.id == item.id })?.value,
                  before != item.value else { return nil }
            return MacChange(setting: item.id.setting,
                             before: .flag(before == .systemDefault ? nil : before == .on),
                             after: .flag(item.value == .on))
        }
    }
}

extension PeerDevice {
    func permitsTransfer(to current: PeerDevice) -> Bool {
        id == current.id && configurations && current.configurations && !paused && !current.paused &&
            direction.canSend && direction == current.direction && scope == current.scope
    }
}

enum PeerProjectMapping {
    static func candidates(_ projects: [Inventory.Project], excluding mappings: [UUID: String]) -> [Inventory.Project] {
        let used = Set(mappings.values)
        return projects.filter { $0.personalAllowed && !used.contains($0.path) }
    }

    static func adding(_ id: UUID, path: String, projects: [Inventory.Project], to mappings: [UUID: String]) throws -> [UUID: String] {
        guard mappings[id] == nil, !mappings.values.contains(path),
              projects.contains(where: { $0.path == path && $0.personalAllowed }) else {
            throw MappingError.invalid
        }
        var updated = mappings
        updated[id] = path
        return updated
    }

    enum MappingError: Error { case invalid }
}
