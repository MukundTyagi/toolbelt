import Foundation

/// The widget row: up to four cards sharing a 12-unit row.
///
/// Allowed layouts — 1: 12 · 2: 6+6, 4+8, 8+4, 3+9, 9+3 · 3: 4+4+4, 6+3+3, 3+6+3, 3+3+6 · 4: 3+3+3+3.
/// Adding or removing a card resets everything to equal widths.
struct WidgetLayout: Codable, Equatable {
    static let maxCount = 4
    static let allowed: [Int: [[Int]]] = [
        1: [[12]],
        2: [[6, 6], [4, 8], [8, 4], [3, 9], [9, 3]],
        3: [[4, 4, 4], [6, 3, 3], [3, 6, 3], [3, 3, 6]],
        4: [[3, 3, 3, 3]],
    ]

    private(set) var ids: [String]
    private(set) var spans: [Int]

    init(ids: [String] = [], spans: [Int]? = nil) {
        let trimmed = Array(ids.prefix(Self.maxCount))
        self.ids = trimmed
        if let spans, Self.allowed[trimmed.count]?.contains(spans) == true {
            self.spans = spans
        } else {
            self.spans = Self.equal(trimmed.count)
        }
    }

    static func equal(_ count: Int) -> [Int] {
        count == 0 ? [] : Array(repeating: 12 / count, count: count)
    }

    var isFull: Bool { ids.count >= Self.maxCount }

    @discardableResult
    mutating func add(_ id: String) -> Bool {
        guard !isFull, !ids.contains(id) else { return false }
        ids.append(id)
        spans = Self.equal(ids.count)
        return true
    }

    mutating func remove(_ id: String) {
        guard let i = ids.firstIndex(of: id) else { return }
        ids.remove(at: i)
        spans = Self.equal(ids.count)
    }

    /// Moves a card left (-1) or right (+1); its width moves with it.
    mutating func move(at index: Int, by offset: Int) {
        let j = index + offset
        guard ids.indices.contains(index), ids.indices.contains(j) else { return }
        ids.swapAt(index, j)
        spans.swapAt(index, j)
    }

    /// Makes the card at `index` the next size up (grow) or down, choosing the
    /// allowed layout that changes the other cards least. Returns false at the limit.
    @discardableResult
    mutating func resize(at index: Int, grow: Bool) -> Bool {
        guard spans.indices.contains(index), let options = Self.allowed[spans.count] else { return false }
        let current = spans[index]
        let candidates = options.filter { grow ? $0[index] > current : $0[index] < current }
        guard let best = candidates.min(by: { a, b in
            let da = abs(a[index] - current), db = abs(b[index] - current)
            if da != db { return da < db }
            return distance(a) < distance(b)
        }) else { return false }
        spans = best
        return true
    }

    private func distance(_ layout: [Int]) -> Int {
        zip(layout, spans).reduce(0) { $0 + abs($1.0 - $1.1) }
    }
}
