import Foundation

/// Port of revise.missed_bar_lines: recover a missing boundary only when the
/// read durations fill whole bars and unexplained ink crosses the staves there.
enum NativeScoreRevision {
    static func missedBarLines(_ reading: ScoreReading, page: PreparedPage) -> [Int: [Double]] {
        let layout = reading.layout
        guard layout.ink else { return [:] }
        // read_revised receives the same --clean-layout image as the front end.
        let mask = NativePageGeometry.inkMask(NativePageGeometry.clean(page))
        let sx = Double(page.width) / Double(page.sourceWidth), sy = Double(page.height) / Double(page.sourceHeight)
        func inkRun(x: Double, y0: Double, y1: Double, reach: Int) -> Double {
            let a = max(0, Int((y0 * sy).rounded(.toNearestOrEven))), b = min(page.height, Int((y1 * sy).rounded(.toNearestOrEven)))
            let center = Int((x * sx).rounded(.toNearestOrEven))
            let xa = max(0, center - reach), xb = min(page.width, center + reach + 1)
            guard b - a >= 2, xb > xa else { return b - a < 2 ? 1 : 0 }
            var hit = 0
            for y in a..<b {
                if (xa..<xb).contains(where: { mask[y * page.width + $0] }) { hit += 1 }
            }
            return Double(hit) / Double(b - a)
        }
        var currentMeter: Double?
        var meters: [String: Double] = [:]
        for (n, system) in layout.systems.enumerated() {
            let count = 1 + (system.columns.flatMap { $0 }.max() ?? 0)
            for col in 0..<count {
                for (pos, staffIndex) in system.staves.enumerated() {
                    for (j, symbolIndex) in layout.staves[staffIndex].bars.enumerated() where system.columns[pos][j] == col {
                        if let value = reading.tok[symbolIndex]?.value("time"), let length = barLength(value) { currentMeter = length }
                    }
                }
                meters["\(n):\(col)"] = currentMeter
            }
        }
        var cuts: [Int: [Double]] = [:]
        for (n, system) in layout.systems.enumerated() {
            for (pos, staffIndex) in system.staves.enumerated() {
                let staff = layout.staves[staffIndex]
                for j in staff.bars.indices {
                    guard let length = meters["\(n):\(system.columns[pos][j])"] else { continue }
                    let symbols = layout.syms.filter { $0.staff == staffIndex && $0.bar == j && (reading.tok[$0.i]?.real ?? 0) >= 0.5 }
                    let heads = symbols.filter { reading.tok[$0.i]?.value("cls")?.hasPrefix("note_") == true }.map(\.box)
                    var events: [Int: [(x: Double, box: [Double], duration: Double)]] = [:]
                    for symbol in symbols {
                        guard let value = reading.tok[symbol.i], let cls = value.value("cls"), cls.hasPrefix("note_") || cls.hasPrefix("rest_") else { continue }
                        if cls.hasPrefix("note_") && (value.chord > 0.5 || (value.value("grace") ?? "none") != "none") { continue }
                        let duration = duration(cls: cls, dots: value.int("dots"), tuplet: value.value("tup") ?? "none")
                        events[value.int("voice", default: 1), default: []].append((symbol.cx, symbol.box, duration))
                    }
                    for voice in events.values {
                        let ordered = voice.sorted { $0.x < $1.x }
                        guard ordered.count > 1, ordered.reduce(0, { $0 + $1.duration }) >= 1.75 * length else { continue }
                        var sum = 0.0
                        for k in 0..<(ordered.count - 1) {
                            sum += ordered[k].duration
                            guard abs(sum / length - (sum / length).rounded()) < 1e-7 else { continue }
                            let lo = max(0, Int(ordered[k].box[2])), hi = min(page.sourceWidth - 1, Int(ordered[k + 1].box[0]))
                            guard hi >= lo else { continue }
                            let xs = (lo...hi).filter { x in
                                inkRun(x: Double(x), y0: staff.y0 + 1, y1: staff.y1 - 1, reach: 1) >= 0.9 &&
                                !heads.contains { $0[0] - 0.4 * staff.sp <= Double(x) && Double(x) <= $0[2] + 0.4 * staff.sp }
                            }
                            guard !xs.isEmpty else { continue }
                            let x = Double(xs[xs.count / 2])
                            let others = system.staves.filter { $0 != staffIndex }
                            let count = others.filter { inkRun(x: x, y0: layout.staves[$0].y0 + 1, y1: layout.staves[$0].y1 - 1, reach: 2) >= 0.9 }.count
                            if others.isEmpty || Double(count) >= Double(others.count) / 2 { cuts[system.staves[0], default: []].append(x) }
                        }
                    }
                }
            }
        }
        return cuts.mapValues { Array(Set($0)).sorted() }
    }

    static func barLength(_ meter: String) -> Double? {
        let parts = meter.split(separator: "/").compactMap { Double($0) }
        return parts.count == 2 && parts[1] > 0 ? 4 * parts[0] / parts[1] : nil
    }

    static func duration(cls: String, dots: Int, tuplet: String) -> Double {
        let name = String(cls.split(separator: "_", maxSplits: 1).last ?? "quarter")
        let durations: [String: Double] = ["long": 16, "breve": 8, "whole": 4, "half": 2, "quarter": 1, "eighth": 0.5,
                    "16th": 0.25, "32nd": 0.125, "64th": 0.0625, "128th": 0.03125, "256": 0.015625, "512": 0.0078125]
        let base = durations[name] ?? 1
        var value = base * (2 - pow(0.5, Double(dots)))
        let ratio = tuplet.split(separator: "/").compactMap { Double($0) }
        if ratio.count == 2, ratio[0] > 0 { value *= ratio[1] / ratio[0] }
        return value
    }
}
