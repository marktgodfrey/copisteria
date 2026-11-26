import Foundation

/// Five detected staff lines in upright source-image coordinates (top to bottom).
public struct DetectedStaff: Sendable {
    public let lines: [Double]
    public let x0: Double
    public let x1: Double
    public let lineWidth: Double
    public var spacing: Double { lines.count == 5 ? (lines[4] - lines[0]) / 4 : 0 }
    public var middleY: Double { lines.count == 5 ? lines[2] : 0 }
}

/// Port of vision/page/staves.py: horizontal run coverage, weighted row centers,
/// split-line joining and strongest-first grouping of five evenly spaced lines.
public enum StaffGeometry {
    private struct Line { var y: Double; var x0: Int; var x1: Int; var thickness: Int; var score: Double }
    public static func find(in page: PreparedPage) -> [DetectedStaff] {
        find(in: page, paperTolerance: 0)
    }
    static func find(in page: PreparedPage, paperTolerance: Double) -> [DetectedStaff] {
        let w = page.width, h = page.height
        guard w >= 8, h >= 5, page.sourceWidth > 0, page.sourceHeight > 0, w <= Int.max / h,
              page.pixels.count == w * h, page.pixels.allSatisfy({ $0.isFinite && (0...1).contains($0) }) else { return [] }
        var histogram = [Int](repeating: 0, count: 256)
        for p in page.pixels { histogram[Int((p * 255).rounded())] += 1 }
        func quantile(_ q: Double) -> Double {
            let target = Int(Double(page.pixels.count - 1) * q)
            var sum = 0
            for i in 0..<256 { sum += histogram[i]; if sum > target { return Double(i) } }
            return 255
        }
        let paper = quantile(0.5), dark = quantile(0.01)
        // The gallery supplies clean_page's black/white raster. On raw shaded
        // images a page-relative cutoff avoids interpreting paper as a long run.
        let threshold = min(254.0, paper - max(paperTolerance, 0.35) * max(1, paper - dark)) / 255
        let minRun = max(8, Int(Double(w) * 0.05))
        var coverage = [Double](repeating: 0, count: h), x0 = [Int](repeating: w, count: h), x1 = [Int](repeating: 0, count: h)
        for y in 0..<h {
            let ink = (0..<w).map { Double(page.pixels[y * w + $0]) < threshold }
            var closed = ink
            for x in 0..<w where !ink[x] {
                let left = (max(0, x - 2)..<x).contains { ink[$0] }
                let right = x + 1 < w && ((x + 1)..<min(w, x + 3)).contains { ink[$0] }
                closed[x] = left && right
            }
            var x = 0, total = 0
            while x < w {
                if !closed[x] { x += 1; continue }
                let start = x
                while x < w && closed[x] { x += 1 }
                if x - start >= minRun { total += x - start; x0[y] = min(x0[y], start); x1[y] = max(x1[y], x) }
            }
            coverage[y] = Double(total) / Double(w)
        }
        func percentile(_ values: [Double], _ q: Double) -> Double {
            let a = values.sorted(), at = Double(a.count - 1) * q, lo = Int(at), hi = min(a.count - 1, lo + 1)
            return a[lo] + (a[hi] - a[lo]) * (at - Double(lo))
        }
        let cutoff = max(0.05, 0.7 * percentile(coverage, 0.95))
        var lines: [Line] = [], y = 0
        while y < h {
            if coverage[y] < cutoff { y += 1; continue }
            let start = y
            while y < h && coverage[y] >= cutoff { y += 1 }
            let rows = start..<y, weight = rows.reduce(0) { $0 + coverage[$1] }
            lines.append(Line(y: rows.reduce(0) { $0 + Double($1) * coverage[$1] } / weight,
                              x0: rows.map { x0[$0] }.min()!, x1: rows.map { x1[$0] }.max()!, thickness: y - start, score: rows.map { coverage[$0] }.max()!))
        }
        guard lines.count >= 5 else { return [] }
        let typical = percentile(zip(lines, lines.dropFirst()).map { $1.y - $0.y }, 0.5)
        var joined = [lines[0]]
        for line in lines.dropFirst() {
            let previous = joined.last!
            if line.y - previous.y >= 0.3 * typical { joined.append(line) }
            else {
                let a = previous.score * Double(previous.thickness), b = line.score * Double(line.thickness)
                joined[joined.count - 1] = Line(y: (previous.y * a + line.y * b) / (a + b), x0: min(previous.x0, line.x0), x1: max(previous.x1, line.x1), thickness: previous.thickness + line.thickness, score: max(previous.score, line.score))
            }
        }
        lines = joined
        guard lines.count >= 5 else { return [] }
        let gap = percentile(zip(lines, lines.dropFirst()).map { $1.y - $0.y }, 0.5)
        var candidates: [(Double, [Int], Int)] = [], seen = Set<[Int]>()
        for top in lines.indices {
            guard top + 1 < lines.count else { continue }
            for j in (top + 1)..<min(top + 9, lines.count) {
                for k in 1...4 {
                    let space = (lines[j].y - lines[top].y) / Double(k)
                    guard space >= 0.6 * gap, space <= 1.5 * gap else { continue }
                    var ids = [top]
                    for step in 1...4 {
                        let target = lines[top].y + Double(step) * space
                        let best = ((top + 1)..<lines.count).min { abs(lines[$0].y - target) < abs(lines[$1].y - target) }!
                        if abs(lines[best].y - target) > 0.25 * space { ids = []; break }
                        ids.append(best)
                    }
                    guard ids.count == 5, Set(ids).count == 5, seen.insert(ids).inserted,
                          ids.map({ lines[$0].x1 }).min()! > ids.map({ lines[$0].x0 }).max()! else { continue }
                    candidates.append((ids.reduce(0) { $0 + lines[$1].score }, ids, candidates.count))
                }
            }
        }
        var used = Set<Int>(), found: [DetectedStaff] = []
        let sx = Double(page.sourceWidth) / Double(w), sy = Double(page.sourceHeight) / Double(h)
        for (_, ids, _) in candidates.sorted(by: { $0.0 == $1.0 ? $0.2 < $1.2 : $0.0 > $1.0 }) where used.isDisjoint(with: ids) {
            used.formUnion(ids)
            found.append(DetectedStaff(lines: ids.map { lines[$0].y * sy }, x0: Double(ids.map { lines[$0].x0 }.min()!) * sx,
                                       x1: Double(ids.map { lines[$0].x1 }.max()!) * sx, lineWidth: Double(ids.map { lines[$0].thickness }.max()!) * sy))
        }
        return found.sorted { $0.lines[0] < $1.lines[0] }
    }
}
