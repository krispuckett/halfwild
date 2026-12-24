import simd

/// Your voice, laid down along an animal's world as it crosses the message bar: how loud you were
/// at each column, and the row it left the animal at. A column never changes once it's laid, so a
/// word keeps its shape all the way back. An animal on the ground takes the world on a few columns
/// at a time (its paws never slip); what was said in between is shared out over them.
struct TalkTrail {
    /// More than the widest bar has.
    private static let room = 1024
    private var said = [Float](repeating: 0, count: room)
    private var rows = [Float](repeating: 0, count: room)
    /// The last column laid, and the first.
    private var newest = Int.min, oldest = Int.max
    /// Heard since then.
    private var heard: [Float] = []

    /// One step's voice, 0 to 1, with the animal's trail starting at `column` of the world by now.
    mutating func lay(_ voice: Float, row: Float, to column: Int) {
        heard.append(min(max(voice, 0), 1))
        guard newest != .min else {
            (newest, oldest) = (column, column)
            (said[Self.at(column)], rows[Self.at(column)]) = (heard[0], row)
            heard.removeAll(keepingCapacity: true)
            return
        }
        let gained = column - newest
        guard gained > 0 else {
            // It has drifted back a little: that's kept for the next new column.
            if heard.count > 64 { heard.removeFirst(32) }
            return
        }
        let before = rows[Self.at(newest)]
        for k in max(1, gained - Self.room + 1)...gained {
            let from = (k - 1) * heard.count / gained, to = max(k * heard.count / gained, from + 1)
            let i = Self.at(newest + k)
            said[i] = heard[from..<min(to, heard.count)].reduce(0, +) / Float(min(to, heard.count) - from)
            rows[i] = before + (row - before) * Float(k) / Float(gained)
        }
        newest = column
        oldest = max(oldest, newest - Self.room + 1)
        heard.removeAll(keepingCapacity: true)
    }

    /// How loud you were at `column` of the world, and the row it left the animal at. Nil where
    /// nothing has been laid.
    func at(_ column: Int) -> (said: Float, row: Float)? {
        guard column >= oldest, column <= newest else { return nil }
        let i = Self.at(column)
        return (said[i], rows[i])
    }

    /// `at`, softened with the columns either side.
    func soft(_ column: Int) -> (said: Float, row: Float)? {
        guard let here = at(column) else { return nil }
        let a = at(column - 1)?.said ?? here.said, b = at(column + 1)?.said ?? here.said
        return ((a + 2 * here.said + b) / 4, here.row)
    }

    /// For a still picture: the same level from one column to another, lower at the ends.
    static func level(_ voice: Float, row: Float, from: Int, to: Int) -> TalkTrail {
        var trail = TalkTrail()
        guard to > from else { return trail }
        trail.newest = to
        trail.oldest = max(from, to - room + 1)
        for column in trail.oldest...to {
            let u = min(Float(min(column - from, to - column)) / 26, 1)
            trail.said[at(column)] = min(max(voice, 0), 1) * u * u * (3 - 2 * u) * 0.8
            trail.rows[at(column)] = row
        }
        return trail
    }

    private static func at(_ column: Int) -> Int { ((column % room) + room) % room }
}
