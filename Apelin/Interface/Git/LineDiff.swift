import Foundation

/// Display rows for a whole file or for the hunks Git returned.
struct LineDiff {
    var rows: [Row] = []
    var isBinary = false
    var truncated = false

    /// Index the displayed rows, not either gutter: a deletion has no new
    /// line number. Consecutive removals and additions are one replacement.
    struct Changes {
        enum Direction { case previous, next }

        private let starts: [Int]
        private(set) var position = 0
        var count: Int { starts.count }
        var currentRow: Int? { position == 0 ? nil : starts[position - 1] }

        init(_ rows: [Row]) {
            starts = rows.indices.filter { index in
                rows[index].kind != .same && (index == 0 || rows[index].beginsHunk || rows[index - 1].kind == .same)
            }
        }

        mutating func move(_ direction: Direction) -> Int? {
            guard count > 0 else { return nil }
            switch direction {
            case .next: position = position == count ? 1 : position + 1
            case .previous: position = position <= 1 ? count : position - 1
            }
            return currentRow
        }
    }

    enum Kind: Equatable {
        case same
        case added
        case removed
    }

    struct Row: Equatable {
        let kind: Kind
        /// The 1-based line in the old text, or nil for a line it lacks.
        let oldNumber: Int?
        /// The 1-based line in the new text, or nil for a line it lacks.
        let newNumber: Int?
        let text: String
        var beginsHunk = false
    }

    /// Above this bound, request Git's patch instead of allocating an LCS table.
    static let maximumLines = 4000

    /// The lines of `text`, without the newline that ends each one.
    ///
    /// A file that ends with a newline has no extra empty line after it. A
    /// carriage return before the newline belongs to the line ending, not to
    /// the text, so a CRLF file compares equal to its LF twin.
    static func lines(in text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var lines = text.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" }
        if lines.last?.isEmpty == true { lines.removeLast() }
        return lines.map { String($0) }
    }

    static func compare(old: String, new: String) -> [Row]? {
        let oldLines = lines(in: old)
        let newLines = lines(in: new)
        guard oldLines.count <= maximumLines, newLines.count <= maximumLines else { return nil }

        // A suffix-length table, bottom-up, so the walk below can ask which
        // side loses fewer matches at every step. UInt16 is enough for the
        // 4000-line bound and halves the memory a second Int table would take.
        let columns = newLines.count + 1
        var lengths = [UInt16](repeating: 0, count: (oldLines.count + 1) * columns)
        if !oldLines.isEmpty, !newLines.isEmpty {
            for i in stride(from: oldLines.count - 1, through: 0, by: -1) {
                for j in stride(from: newLines.count - 1, through: 0, by: -1) {
                    let here = i * columns + j
                    if oldLines[i] == newLines[j] {
                        lengths[here] = lengths[(i + 1) * columns + j + 1] + 1
                    } else {
                        lengths[here] = max(lengths[(i + 1) * columns + j], lengths[here + 1])
                    }
                }
            }
        }

        var rows: [Row] = []
        rows.reserveCapacity(oldLines.count + newLines.count)
        var i = 0
        var j = 0
        while i < oldLines.count, j < newLines.count {
            if oldLines[i] == newLines[j] {
                rows.append(Row(kind: .same, oldNumber: i + 1, newNumber: j + 1, text: oldLines[i]))
                i += 1
                j += 1
            } else if lengths[(i + 1) * columns + j] >= lengths[i * columns + j + 1] {
                // Dropping the old line keeps at least as much of the match,
                // so removals come before the insertions that replace them.
                rows.append(Row(kind: .removed, oldNumber: i + 1, newNumber: nil, text: oldLines[i]))
                i += 1
            } else {
                rows.append(Row(kind: .added, oldNumber: nil, newNumber: j + 1, text: newLines[j]))
                j += 1
            }
        }
        while i < oldLines.count {
            rows.append(Row(kind: .removed, oldNumber: i + 1, newNumber: nil, text: oldLines[i]))
            i += 1
        }
        while j < newLines.count {
            rows.append(Row(kind: .added, oldNumber: nil, newNumber: j + 1, text: newLines[j]))
            j += 1
        }
        return rows
    }

    /// Read Git's own hunk coordinates. Headers are metadata only outside a
    /// hunk: a changed source line can itself start with two dashes or pluses.
    static func fromPatch(_ patch: String) -> LineDiff {
        var diff = LineDiff()
        var old = 0, new = 0
        var inHunk = false
        var beginsHunk = false
        for line in patch.split(whereSeparator: { $0 == "\n" || $0 == "\r\n" }) {
            if line.hasPrefix("diff --git ") {
                inHunk = false
            } else if line.hasPrefix("@@ ") {
                let parts = line.split(separator: " ", maxSplits: 3)
                guard parts.count == 4, parts[1].first == "-", parts[2].first == "+",
                      let startOld = Int(parts[1].dropFirst().prefix { $0 != "," }),
                      let startNew = Int(parts[2].dropFirst().prefix { $0 != "," })
                else { inHunk = false; continue }
                old = startOld
                new = startNew
                inHunk = true
                beginsHunk = true
            } else if line.hasPrefix("… diff cut at ") {
                diff.truncated = true
            } else if line.hasPrefix("Binary files ") || line == "GIT binary patch" {
                return LineDiff(isBinary: true)
            } else if inHunk {
                let kind: Kind
                switch line.first {
                case " ": kind = .same
                case "-": kind = .removed
                case "+": kind = .added
                default: continue // e.g. the missing-newline annotation
                }
                diff.rows.append(Row(
                    kind: kind, oldNumber: kind == .added ? nil : old,
                    newNumber: kind == .removed ? nil : new, text: String(line.dropFirst()),
                    beginsHunk: beginsHunk,
                ))
                beginsHunk = false
                if kind != .added { old += 1 }
                if kind != .removed { new += 1 }
            }
        }
        return diff
    }
}
