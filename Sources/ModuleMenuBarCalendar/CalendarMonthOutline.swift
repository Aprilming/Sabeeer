import CoreGraphics
import Foundation

public struct CalendarGridPoint: Equatable, Hashable, Sendable {
    public let x: Int
    public let y: Int

    public init(x: Int, y: Int) {
        self.x = x
        self.y = y
    }
}

/// Builds the continuous rounded outline that hugs every day of the current month
/// (Itsycal's signature "outline for current month" visual).
public enum CalendarMonthOutline {
    /// Returns the corner vertices (clockwise in y-down grid space, collinear points removed)
    /// of the boundary polygon that encloses all `true` cells in `mask`.
    ///
    /// Vertex coordinates are grid lattice points: a cell at `(column, row)` spans
    /// `x in column...(column+1)` and `y in row...(row+1)`.
    public static func boundaryPolygon(mask: [[Bool]]) -> [CalendarGridPoint] {
        let rowCount = mask.count
        guard rowCount > 0 else { return [] }
        let columnCount = mask[0].count
        guard columnCount > 0 else { return [] }

        func isInside(_ column: Int, _ row: Int) -> Bool {
            column >= 0 && column < columnCount && row >= 0 && row < rowCount && mask[row][column]
        }

        var adjacency: [CalendarGridPoint: [CalendarGridPoint]] = [:]
        var edgeCount = 0

        func addEdge(_ from: CalendarGridPoint, _ to: CalendarGridPoint) {
            adjacency[from, default: []].append(to)
            edgeCount += 1
        }

        for row in 0..<rowCount {
            for column in 0..<columnCount where mask[row][column] {
                if !isInside(column, row - 1) {
                    addEdge(CalendarGridPoint(x: column, y: row), CalendarGridPoint(x: column + 1, y: row))
                }
                if !isInside(column + 1, row) {
                    addEdge(CalendarGridPoint(x: column + 1, y: row), CalendarGridPoint(x: column + 1, y: row + 1))
                }
                if !isInside(column, row + 1) {
                    addEdge(CalendarGridPoint(x: column + 1, y: row + 1), CalendarGridPoint(x: column, y: row + 1))
                }
                if !isInside(column - 1, row) {
                    addEdge(CalendarGridPoint(x: column, y: row + 1), CalendarGridPoint(x: column, y: row))
                }
            }
        }

        guard edgeCount > 0 else { return [] }

        // Follow the boundary edge chains. A Gregorian month always forms a single loop,
        // but handle multiple loops defensively by keeping the largest one.
        var unused = adjacency
        var bestLoop: [CalendarGridPoint] = []

        while let start = unused.keys.sorted(by: { ($0.y, $0.x) < ($1.y, $1.x) }).first {
            var loop: [CalendarGridPoint] = []
            var current = start
            var guardCounter = 0

            while guardCounter <= edgeCount {
                guard let next = popNext(from: current, unused: &unused) else { break }
                loop.append(current)
                current = next
                guardCounter += 1
                if current == start { break }
            }

            if loop.count > bestLoop.count {
                bestLoop = loop
            }
        }

        let simplified = simplifyCollinear(bestLoop)
        return canonicalize(simplified)
    }

    /// Convenience: outline polygon for all days belonging to the grid's displayed month.
    public static func outlinePolygon(for grid: CalendarMonthGrid) -> [CalendarGridPoint] {
        let mask = grid.weeks.map { row in row.map(\.isInCurrentMonth) }
        return boundaryPolygon(mask: mask)
    }

    /// Converts a grid-space polygon into a closed, rounded `CGPath`.
    public static func roundedPath(
        polygon: [CalendarGridPoint],
        cellWidth: CGFloat,
        cellHeight: CGFloat,
        cornerRadius: CGFloat,
        origin: CGPoint = .zero
    ) -> CGPath {
        let path = CGMutablePath()
        guard polygon.count >= 3, cellWidth > 0, cellHeight > 0 else { return path }

        let points = polygon.map { point in
            CGPoint(x: origin.x + CGFloat(point.x) * cellWidth, y: origin.y + CGFloat(point.y) * cellHeight)
        }

        var minimumEdge = CGFloat.greatestFiniteMagnitude
        for index in 0..<points.count {
            let a = points[index]
            let b = points[(index + 1) % points.count]
            minimumEdge = min(minimumEdge, hypot(b.x - a.x, b.y - a.y))
        }

        let radius = max(0, min(cornerRadius, minimumEdge / 2))
        let first = points[0]
        let last = points[points.count - 1]
        path.move(to: CGPoint(x: (first.x + last.x) / 2, y: (first.y + last.y) / 2))

        for index in 0..<points.count {
            let current = points[index]
            let next = points[(index + 1) % points.count]
            if radius > 0 {
                path.addArc(tangent1End: current, tangent2End: next, radius: radius)
            } else {
                path.addLine(to: current)
            }
        }
        path.closeSubpath()
        return path
    }

    // MARK: - Helpers

    private static func popNext(
        from point: CalendarGridPoint,
        unused: inout [CalendarGridPoint: [CalendarGridPoint]]
    ) -> CalendarGridPoint? {
        guard var targets = unused[point], !targets.isEmpty else { return nil }
        let next = targets.removeFirst()
        if targets.isEmpty {
            unused.removeValue(forKey: point)
        } else {
            unused[point] = targets
        }
        return next
    }

    private static func simplifyCollinear(_ loop: [CalendarGridPoint]) -> [CalendarGridPoint] {
        guard loop.count > 3 else { return loop }
        var points = loop
        var changed = true
        while changed && points.count > 3 {
            changed = false
            var result: [CalendarGridPoint] = []
            let count = points.count
            for index in 0..<count {
                let previous = points[(index - 1 + count) % count]
                let current = points[index]
                let next = points[(index + 1) % count]
                let d1 = CalendarGridPoint(x: current.x - previous.x, y: current.y - previous.y)
                let d2 = CalendarGridPoint(x: next.x - current.x, y: next.y - current.y)
                let sameDirection = (d1.x == 0 && d2.x == 0 && (d1.y > 0) == (d2.y > 0))
                    || (d1.y == 0 && d2.y == 0 && (d1.x > 0) == (d2.x > 0))
                if sameDirection {
                    changed = true
                } else {
                    result.append(current)
                }
            }
            points = result
        }
        return points
    }

    /// Rotates the loop so the top-most, left-most vertex comes first for stable comparisons.
    private static func canonicalize(_ loop: [CalendarGridPoint]) -> [CalendarGridPoint] {
        guard let startIndex = loop.indices.min(by: { lhs, rhs in
            let a = loop[lhs]
            let b = loop[rhs]
            return (a.y, a.x) < (b.y, b.x)
        }) else { return loop }
        return Array(loop[startIndex...]) + Array(loop[..<startIndex])
    }
}
