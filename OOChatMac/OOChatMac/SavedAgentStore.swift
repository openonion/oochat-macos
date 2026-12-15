import Foundation

struct SavedAgent: Codable, Equatable {
    let id: UUID
    let address: String
    let name: String
}

enum SavedAgentStore {
    private static let key = "savedAgents.v1"

    static func load(from defaults: UserDefaults = .standard) -> [SavedAgent] {
        guard let data = defaults.data(forKey: key),
              let records = try? JSONDecoder().decode([SavedAgent].self, from: data) else { return [] }
        var addresses = Set<String>()
        var identifiers = Set<UUID>()
        return records.filter {
            !$0.address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            addresses.insert($0.address.lowercased()).inserted && identifiers.insert($0.id).inserted
        }.map { SavedAgent(id: $0.id, address: $0.address.lowercased(), name: $0.name) }
    }

    static func save(_ records: [SavedAgent], to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(records) else { return }
        defaults.set(data, forKey: key)
    }
}
