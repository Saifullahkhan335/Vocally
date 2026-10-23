import Foundation

struct Transcript: Identifiable, Codable, Hashable {
    let id: UUID
    let text: String
    let date: Date
    let duration: TimeInterval
    let modelID: String
}

/// Persists past dictations to Application Support as JSON.
@MainActor
final class HistoryStore: ObservableObject {
    @Published private(set) var items: [Transcript] = []

    private let limit = 500

    init() {
        if let data = try? Data(contentsOf: AppPaths.history),
           let decoded = try? JSONDecoder().decode([Transcript].self, from: data) {
            items = decoded
        }
    }

    func add(_ item: Transcript) {
        items.insert(item, at: 0)
        if items.count > limit { items.removeLast(items.count - limit) }
        save()
    }

    func delete(_ ids: Set<UUID>) {
        items.removeAll { ids.contains($0.id) }
        save()
    }

    func clear() {
        items.removeAll()
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: AppPaths.history, options: .atomic)
    }
}
