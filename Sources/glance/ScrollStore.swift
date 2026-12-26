import Foundation

/// Remembered scroll offsets, keyed by path under the same `scrollPositions`
/// default earlier versions used. A file at the top has no entry.
final class ScrollStore {
    static let shared = ScrollStore(defaults: .standard)
    static let limit = 500

    private let defaults: UserDefaults
    private let key = "scrollPositions"
    private let orderKey = "scrollPositionsOrder"

    init(defaults: UserDefaults) { self.defaults = defaults }

    private var positions: [String: Double] {
        (defaults.dictionary(forKey: key) ?? [:]).compactMapValues { ($0 as? NSNumber)?.doubleValue }
    }

    func offset(for path: String) -> Double { positions[path] ?? 0 }

    func save(_ offset: Double, for path: String) {
        guard offset.isFinite else { return }
        var all = positions
        let value = max(0, offset)
        guard (all[path] ?? 0) != value else { return }
        var order = (defaults.stringArray(forKey: orderKey) ?? []).filter { $0 != path && all[$0] != nil }
        if value == 0 {
            all[path] = nil
        } else {
            all[path] = value
            order.append(path)
        }
        if all.count > Self.limit {
            // Entries from older versions have no recorded order; drop first.
            let known = Set(order)
            var victims = all.keys.filter { !known.contains($0) }.sorted() + order
            while all.count > Self.limit { all[victims.removeFirst()] = nil }
            order.removeAll { all[$0] == nil }
        }
        defaults.set(all, forKey: key)
        defaults.set(order, forKey: orderKey)
    }
}
