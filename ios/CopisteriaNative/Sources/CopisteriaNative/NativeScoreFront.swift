import Foundation

/// Native geometry front end. It keeps detector evidence and builds staff/bar/system assignments.
enum NativeScoreFront {
    static func build(detections: [Detection], vocabulary: DetectorVocabulary, page: PreparedPage,
                      cuts: [Int: [Double]] = [:]) -> ScoreLayout {
        var syms = merge(detections, vocabulary: vocabulary, page: page)
        let rawPage = NativePageGeometry.unframe(NativePageGeometry.clean(page))
        var inkStaves = StaffGeometry.find(in: rawPage)
        let lineCandidates = inkStaves
        let cleanedPage = NativePageGeometry.clean(rawPage)
        let cleanedStaves = StaffGeometry.find(in: cleanedPage)
        if staffScore(cleanedStaves, syms: syms) > 1.02 * staffScore(inkStaves, syms: syms) { inkStaves = cleanedStaves }
        if let boxSpace = median(syms.filter { $0.fam == "measure" && $0.p >= 0.5 }.map { ($0.box[3] - $0.box[1]) / 4 }) {
            inkStaves = inkStaves.filter { 0.6 * boxSpace <= $0.spacing && $0.spacing <= 1.6 * boxSpace }
            let boxRows = boxStaves(syms).count
            if Double(inkStaves.count) < 0.8 * Double(boxRows) { inkStaves = [] }
        }
        var staves = inkStaves.map { ScoreStaff(bars: [], sp: $0.spacing, y0: $0.lines[0], y1: $0.lines[4], x0: $0.x0, x1: $0.x1) }
        for st in staves {
            if let match = lineCandidates.first(where: { abs(($0.lines[0] + $0.lines[4]) / 2 - st.mid) < st.sp }) { st.lineX0 = match.x0 }
        }
        if !staves.isEmpty {
            for s in syms where s.fam == "measure" {
                let k = staves.indices.max { overlap(s.box, staves[$0].y0, staves[$0].y1) < overlap(s.box, staves[$1].y0, staves[$1].y1) }!
                if s.p >= 0.08 && overlap(s.box, staves[k].y0, staves[k].y1) >= 0.5 * min(s.box[3] - s.box[1], staves[k].y1 - staves[k].y0) { staves[k].bars.append(s.i) }
            }
            staves = staves.filter { st in
                !st.bars.isEmpty || syms.filter { ($0.fam == "note" || $0.fam == "rest") && $0.p >= 0.5 &&
                    $0.cx >= st.x0 && $0.cx <= st.x1 && $0.cy >= st.y0 - st.sp && $0.cy <= st.y1 + st.sp }.count >= 2
            }
        }
        if staves.isEmpty { staves = boxStaves(syms) }
        for st in staves { st.bars.sort { syms[$0].cx < syms[$1].cx } }
        if inkStaves.isEmpty { fillGaps(&syms, staves: staves); snapBars(&syms, staves: staves) }
        for symbol in syms { symbol.staff = -1; symbol.bar = -1 }
        let systems = makeSystems(staves, syms: syms, page: rawPage)
        for (n, system) in systems.enumerated() {
            for (pos, index) in system.staves.enumerated() { staves[index].system = n; staves[index].pos = pos }
            let xs = cuts[system.staves.first ?? -1] ?? []
            for index in system.staves {
                let st = staves[index]
                if st.bars.isEmpty { st.bars = [syntheticBar(&syms, st: st, x0: st.x0, x1: st.x1)] }
                if xs.isEmpty { continue }
                let edges = [st.x0] + xs.filter { $0 > st.x0 && $0 < st.x1 } + [st.x1]
                st.bars = zip(edges, edges.dropFirst()).map { a, b in
                    if let old = st.bars.first(where: { abs(syms[$0].cx - (a + b) / 2) < st.sp }) {
                        let s = syms[old]; s.box[0] = a; s.box[2] = b; return old
                    }
                    return syntheticBar(&syms, st: st, x0: a, x1: b)
                }
            }
            segment(&syms, staves: staves, system: system, page: rawPage, forced: cuts[system.staves.first ?? -1] ?? [])
            let count = system.staves.map { staves[$0].bars.count }.max() ?? 0
            system.columns = system.staves.map { k in Array(0..<staves[k].bars.count) + Array(repeating: count, count: max(0, count - staves[k].bars.count)) }
        }
        assign(syms, staves)
        if let measureID = vocabulary.classes.firstIndex(of: "measure") {
            for s in syms where s.synthetic { s.post = [measureID: 1] }
        }
        return ScoreLayout(syms: syms, staves: staves, systems: systems,
                           sp: median(staves.map(\.sp)) ?? 10, width: Double(page.sourceWidth),
                           height: Double(page.sourceHeight), ink: !inkStaves.isEmpty)
    }

    private static func merge(_ detections: [Detection], vocabulary: DetectorVocabulary, page: PreparedPage) -> [ScoreSymbol] {
        let classes = vocabulary.classes
        let attrs = vocabulary.attributes
        let order = detections.indices.sorted {
            let a = rounded(Double(detections[$0].confidence), 3), b = rounded(Double(detections[$1].confidence), 3)
            return a == b ? $0 < $1 : a > b
        }
        var groups: [[Int]] = [], heads: [(String, [Double])] = []
        for k in order {
            let d = detections[k]
            guard classes.indices.contains(d.classIndex) else { continue }
            let cls = classes[d.classIndex], fam = family(cls), box = d.box.map { rounded(Double($0), 1) }
            if let g = heads.indices.first(where: { heads[$0].0 == fam && iou(heads[$0].1, box) >= 0.5 }) { groups[g].append(k) }
            else { groups.append([k]); heads.append((fam, box)) }
        }
        return groups.enumerated().map { i, group in
            let headIndex = group[0], head = detections[headIndex]
            var post: [Int: Double] = [:], miss = 1.0
            for k in group { let confidence = rounded(Double(detections[k].confidence), 3); post[detections[k].classIndex, default: 0] += confidence; miss *= 1 - min(confidence, 0.999) }
            let total = max(1e-12, post.values.reduce(0, +))
            post = post.mapValues { $0 / total }
            let clsId = post.max(by: { $0.value < $1.value })!.key
            let cls = classes[clsId]
            let sym = ScoreSymbol(i: i, cls: cls, post: post, p: 1 - miss, n: group.count,
                                  box: head.box.map { rounded(Double($0), 1) })
            sym.det = headIndex
            let logits = head.attributeLogits
            var offset = 0
            for key in DetectorVocabulary.attributeOrder {
                let vocab = attrs[key] ?? []
                let end = min(logits.count, offset + vocab.count)
                if end > offset {
                    let values = Array(logits[offset..<end]), probs = softmax(values)
                    let best = probs.indices.max(by: { probs[$0] < probs[$1] }) ?? 0
                    if vocab.indices.contains(best) {
                        let val = vocab[best]; sym.attrs[key] = val; sym.attrP[key] = rounded(Double(probs[best]), 4)
                        if vocab.count <= 12 {
                            sym.attrDist[key] = Dictionary(uniqueKeysWithValues: zip(vocab, probs)
                                .filter { $0.1 >= 0.005 }.map { ($0.0, rounded(Double($0.1), 4)) })
                        }
                    }
                }
                offset += vocab.count
            }
            return sym
        }
    }

    private static func boxStaves(_ syms: [ScoreSymbol]) -> [ScoreStaff] {
        let candidates = syms.filter { $0.fam == "measure" && $0.p >= 0.25 && $0.box[2] - $0.box[0] >= 2 * ($0.box[3] - $0.box[1]) / 4 }
        // A small false measure inside a real staff must not create another row.
        // Use the same page-relative spacing range as the ink-staff path above.
        let height = median(candidates.map { $0.box[3] - $0.box[1] }) ?? 0
        let measures = candidates.filter { (0.6 * height...1.6 * height).contains($0.box[3] - $0.box[1]) }
        var rows: [[ScoreSymbol]] = []
        for s in measures.sorted(by: { $0.cy < $1.cy }) {
            if let k = rows.indices.first(where: { index in
                let ref = rows[index][0]; return abs(s.cy - ref.cy) < 2 * max(1, (s.box[3] - s.box[1]) / 4)
            }) { rows[k].append(s) }
            else { rows.append([s]) }
        }
        return rows.map { row in
            let sorted = row.sorted { $0.cx < $1.cx }, top = median(row.map { $0.box[1] })!, bottom = median(row.map { $0.box[3] })!
            return ScoreStaff(bars: sorted.map(\.i), sp: max(1, (bottom - top) / 4), y0: top, y1: bottom,
                              x0: sorted.first!.box[0], x1: sorted.last!.box[2])
        }.sorted { $0.mid < $1.mid }
    }

    private static func assign(_ syms: [ScoreSymbol], _ staves: [ScoreStaff]) {
        for s in syms { s.staff = -1; s.bar = -1 }
        for (k, st) in staves.enumerated() { for (j, i) in st.bars.enumerated() { syms[i].staff = k; syms[i].bar = j } }
        let left = staves.map(\.x0).min() ?? 0, right = staves.map(\.x1).max() ?? 0
        for s in syms where s.staff < 0 && s.fam != "measure" {
            let x = s.cls == "barLine_repeat_start" ? s.box[2] : s.cx
            var best: (Int, Int, Double)?
            for (k, st) in staves.enumerated() where x >= left - 4 * st.sp && x <= right + 4 * st.sp && !st.bars.isEmpty {
                let j = st.bars.indices.min { distance(x, syms[st.bars[$0]].box[0], syms[st.bars[$0]].box[2]) < distance(x, syms[st.bars[$1]].box[0], syms[st.bars[$1]].box[2]) }!
                let b = syms[st.bars[j]].box, y0 = b[1], y1 = b[3], sp = max(1, (y1 - y0) / 4)
                var d = max(0, y0 - s.cy, s.cy - y1) / sp
                if s.fam == "note", let raw = s.attrs["staff_position"], let p = Int(raw), abs(p) < 20, (s.attrP["staff_position"] ?? 1) >= 0.5 {
                    let implied = ((y0 + y1) / 2 - s.cy) / (sp / 2); d = d > 0 ? min(d + 1, abs(implied - Double(p)) / 2) : abs(implied - Double(p)) / 2
                }
                if best == nil || d < best!.2 { best = (k, j, d) }
            }
            if let best, best.2 <= 10 { s.staff = best.0; s.bar = best.1 }
        }
    }

    private static func makeSystems(_ staves: [ScoreStaff], syms: [ScoreSymbol], page: PreparedPage) -> [ScoreSystem] {
        var result: [ScoreSystem] = []
        let gaps = staves.indices.dropFirst().map { (staves[$0].y0 - staves[$0-1].y1) / staves[$0-1].sp }.sorted()
        let gapMedian = gaps.isEmpty ? 1 : gaps[gaps.count / 2]
        let probs = staves.indices.dropFirst().map { k in linkProbability(staves[k-1], staves[k], syms: syms, medianGap: gapMedian, staffCount: staves.count) }
        let decoded = decodeLinks(probs)
        let pageLeft = staves.map(\.x0).min() ?? 0
        for k in staves.indices {
            if k > 0, linked(staves[k - 1], staves[k], syms: syms, page: page, pageLeft: pageLeft) ?? decoded[k-1] {
                result[result.count - 1].staves.append(k)
            } else { result.append(ScoreSystem(staves: [k])) }
        }
        for system in result {
            let count = system.staves.map { staves[$0].bars.count }.max() ?? 0
            system.columns = system.staves.map { k in staves[k].bars.indices.map { $0 } + Array(repeating: count, count: max(0, count - staves[k].bars.count)) }
        }
        return result
    }

    /// The gallery gives clear ink precedence over group-symbol boxes and learned links.
    /// A run includes nearby columns so a curved bracket or skewed opening line counts.
    static func linked(_ a: ScoreStaff, _ b: ScoreStaff, syms: [ScoreSymbol], page: PreparedPage, pageLeft: Double) -> Bool? {
        let sp = (a.sp + b.sp) / 2
        let sx = Double(page.width) / Double(page.sourceWidth), sy = Double(page.height) / Double(page.sourceHeight)
        let y0 = max(0, Int(((a.y1 + 1) * sy).rounded(.toNearestOrEven)))
        let y1 = min(page.height, Int(((b.y0 - 1) * sy).rounded(.toNearestOrEven)))
        func run(_ x: Double) -> Double {
            let px = Int((x * sx).rounded(.toNearestOrEven))
            let lo = max(0, px - 2), hi = min(page.width, px + 3)
            guard y1 - y0 >= 2, hi > lo else { return y1 - y0 < 2 ? 1 : 0 }
            var hits = 0
            for y in y0..<y1 {
                if (lo..<hi).contains(where: { page.pixels[y * page.width + $0] < 0.5 }) { hits += 1 }
            }
            return Double(hits) / Double(y1 - y0)
        }
        let lo = max(0, Int(min(pageLeft, a.x0, b.x0) - 3 * sp))
        let hi = Int(min(a.x0, b.x0) + sp)
        let left = hi >= lo ? stride(from: lo, through: hi, by: 2).map { run(Double($0)) }.max() ?? 0 : 0
        let lines = syms.filter {
            $0.fam == "barLine" && $0.p >= 0.5 && $0.staff < 0 &&
            a.y0 - sp <= $0.cy && $0.cy <= a.y1 + sp && max(a.x0, b.x0) <= $0.cx && $0.cx <= min(a.x1, b.x1)
        }
        let bars = lines.isEmpty ? 0 : Double(lines.filter { run($0.cx) >= 0.85 }.count) / Double(lines.count)
        let hi2 = Int(min(max(a.x0, a.lineX0 ?? a.x0), max(b.x0, b.lineX0 ?? b.x0)) + sp)
        let opening = hi2 > hi ? stride(from: hi + 1, through: hi2, by: 2).map { run(Double($0)) }.max() ?? 0 : 0
        if left >= 0.85 || opening >= 0.85 || bars >= 0.5 { return true }
        if left < 0.4 && bars < 0.1 { return false }
        return hasBrace(a, b, syms: syms) ? true : nil
    }

    private static let linkWeights = [3.05118,-1.13532,-1.0111,0.41413,0.23449,0.23569,-1.10585,-2.40925,0.23676,1.05439,-0.39862,0.46035,0.64993,1.5766,1.95003,2.53776,-0.60339,-0.19524]
    private static func linkProbability(_ a: ScoreStaff, _ b: ScoreStaff, syms: [ScoreSymbol], medianGap: Double, staffCount: Int) -> Double {
        let sp = (a.sp+b.sp)/2, lo = max(a.x0,b.x0)-sp, hi = min(a.x1,b.x1)+sp
        let ea = a.bars.dropLast().filter { !syms[$0].synthetic && lo <= syms[$0].box[2] && syms[$0].box[2] <= hi }.map { syms[$0].box[2] }
        let eb = b.bars.dropLast().filter { !syms[$0].synthetic && lo <= syms[$0].box[2] && syms[$0].box[2] <= hi }.map { syms[$0].box[2] }
        let tol = 2*sp
        var hab = 0.0, hba = 0.0, spread = 3.0, offset = 3.0
        if !ea.isEmpty && !eb.isEmpty {
            let diffs = ea.compactMap { x -> Double? in guard let y=eb.min(by:{abs($0-x)<abs($1-x)}), abs(y-x) <= tol else{return nil};return y-x }
            hab = Double(diffs.count)/Double(ea.count); hba = Double(eb.filter { y in ea.contains(where:{abs($0-y)<=tol}) }.count)/Double(eb.count)
            if !diffs.isEmpty { let med=diffs.sorted()[diffs.count / 2];offset=min(3,abs(med)/sp);spread=diffs.count>1 ? min(3,(diffs.map{abs($0-med)}.max() ?? 0)/sp):1.5 }
        }
        let gap=(b.y0-a.y1)/sp, braced=hasBrace(a,b,syms:syms), same=Double(a.bars.count==b.bars.count ? 1:0)
        let isAligned=aligned(a,b,syms:syms,sp:sp), features:[Double]=[braced ? 1:0,log1p(Double(ea.count)),log1p(Double(eb.count)),hab,hba,spread,offset,min(gap,30)/10,min(gap/max(medianGap,1e-3),5),min(abs(a.x0-b.x0)/sp,10)/5,min(abs(a.x1-b.x1)/sp,10)/5,same,(a.bars.count<=2 || b.bars.count<=2) ? 1:0,log(Double(max(1,staffCount))),isAligned ? 1:0,spread<=0.6 ? 1:0,min(hab,hba),1]
        let z=zip(linkWeights,features).reduce(0.0){$0+$1.0*$1.1};return 1/(1+exp(-max(-50,min(50,z))))
    }
    private static func hasBrace(_ a: ScoreStaff,_ b: ScoreStaff,syms:[ScoreSymbol])->Bool { syms.contains{s in s.fam=="grpSym" && s.p>=0.3 && s.box[1]<=a.mid+a.sp && s.box[3]>=b.mid-b.sp && s.box[0]<=min(a.x0,b.x0)+3*a.sp && s.box[2]>=min(a.x0,b.x0)-6*a.sp} }
    private static func decodeLinks(_ ps: [Double]) -> [Bool] {
        guard !ps.isEmpty else { return [] }
        func score(_ links: [Bool]) -> Double {
            zip(ps, links).reduce(0) { $0 + log(max(1e-9, $1.1 ? $1.0 : 1 - $1.0)) }
        }
        let free = ps.map { $0 >= 0.5 }, freeScore = score(free), n = ps.count + 1
        var best = free, stillFree = true
        for k in 1...n where n % k == 0 {
            let links = (0..<ps.count).map { ($0 + 1) % k != 0 }, value = score(links)
            if value >= freeScore - 3 && (stillFree || value > score(best)) {
                best = links
                stillFree = false
            }
        }
        return best
    }

    private static func aligned(_ a: ScoreStaff, _ b: ScoreStaff, syms: [ScoreSymbol], sp: Double) -> Bool {
        let lo = max(a.x0, b.x0) - sp, hi = min(a.x1, b.x1) + sp
        let ea = a.bars.dropLast().filter { !syms[$0].synthetic && lo <= syms[$0].box[2] && syms[$0].box[2] <= hi }.map { syms[$0].box[2] }
        let eb = b.bars.dropLast().filter { !syms[$0].synthetic && lo <= syms[$0].box[2] && syms[$0].box[2] <= hi }.map { syms[$0].box[2] }
        guard !ea.isEmpty && !eb.isEmpty else { return false }
        let tol = 2 * sp, diffs = ea.compactMap { x -> Double? in guard let y = eb.min(by: { abs($0 - x) < abs($1 - x) }), abs(y - x) <= tol else { return nil }; return y - x }
        guard Double(diffs.count) >= 0.7 * Double(ea.count), Double(eb.filter { y in ea.contains(where: { abs($0-y) <= tol }) }.count) >= 0.7 * Double(eb.count) else { return false }
        if diffs.count == 1 { return abs(diffs[0]) <= 0.5 * sp }
        let med = diffs.sorted()[diffs.count / 2]
        return diffs.map { abs($0 - med) }.max() ?? 0 <= 0.6 * sp
    }

    private static func segment(_ syms: inout [ScoreSymbol], staves: [ScoreStaff], system: ScoreSystem, page: PreparedPage, forced: [Double]) {
        let selected = system.staves.map { staves[$0] }, n = selected.count
        guard n > 0 else { return }
        let sp = selected.map(\.sp).reduce(0, +) / Double(n), left = selected.map(\.x0).min()!, right = selected.map(\.x1).max()!
        let sx = Double(page.width) / Double(page.sourceWidth), sy = Double(page.height) / Double(page.sourceHeight)
        func run(_ x: Double, _ y0: Double, _ y1: Double, reach: Int = 2) -> Double {
            let a = max(0, Int((y0 * sy).rounded(.toNearestOrEven))), b = min(page.height, Int((y1 * sy).rounded(.toNearestOrEven)))
            let xx = Int((x * sx).rounded(.toNearestOrEven)), xa = max(0, xx - reach), xb = min(page.width, xx + reach + 1)
            guard b - a >= 2, xb > xa else { return b - a < 2 ? 1 : 0 }
            var hits = 0
            for y in a..<b { if (xa..<xb).contains(where: { page.pixels[y * page.width + $0] < 0.5 }) { hits += 1 } }
            return Double(hits) / Double(b - a)
        }
        var candidates: [(Double, Int, String, Double)] = []
        for (j, st) in selected.enumerated() {
            for i in st.bars {
                let b = syms[i]
                if b.p >= 0.6 && !b.synthetic { candidates += [(b.box[0], j, "edge", b.p), (b.box[2], j, "edge", b.p)] }
            }
            for b in syms where b.fam == "barLine" && b.p >= 0.3 && st.y0 - sp <= b.cy && b.cy <= st.y1 + sp { candidates.append((b.cx, j, "line", b.p)) }
        }
        if n >= 2 {
            let xa = max(0, Int(left + 2 * sp)), xb = min(page.sourceWidth, Int(right - 1.5 * sp))
            var start: Int?
            if xb > xa {
                for x in xa..<xb {
                    var bands = selected.map { (Int($0.y0) + 1, Int($0.y1)) }
                    if n == 2 { bands.append((Int(selected[0].y1) + 1, Int(selected[1].y0))) }
                    let px = min(page.width - 1, max(0, Int(Double(x) * sx)))
                    let coverage = bands.map { a, b -> Double in
                        let lo = max(0, Int(Double(a) * sy)), hi = min(page.height, Int(Double(b) * sy))
                        guard hi > lo else { return 0 }
                        var ink = 0; for y in lo..<hi { if page.pixels[y * page.width + px] < 0.5 { ink += 1 } }
                        return Double(ink) / Double(hi - lo)
                    }.min() ?? 0
                    let on = coverage >= 0.97
                    if on && start == nil { start = x }
                    if (!on || x == xb - 1), let first = start { candidates.append((Double(first + x - 1) / 2, -1, "ink", 1)); start = nil }
                }
            }
        }
        candidates = candidates.filter { left + 2 * sp < $0.0 && $0.0 < right - 1.5 * sp }.sorted { $0.0 < $1.0 }
        var clusters: [[(Double, Int, String, Double)]] = []
        for c in candidates { if let last = clusters.indices.last, c.0 - clusters[last].last!.0 <= sp { clusters[last].append(c) } else { clusters.append([c]) } }
        var cuts: [Double] = []
        for cluster in clusters {
            let lines = cluster.filter { $0.2 == "line" }, points = lines.isEmpty ? cluster : lines
            let positions = points.map(\.0).sorted(), x = positions[positions.count / 2]
            let xa = Int(positions.first! - 0.5 * sp), xb = Int(positions.last! + 0.5 * sp)
            let flags = selected.map { st in Swift.stride(from: xa, through: xb, by: 2).map { run(Double($0), st.y0 + 1, st.y1 - 1) }.max() ?? 0 >= 0.9 }
            let withLine = Set(lines.map(\.1)), firm = lines.map(\.3).max() ?? 0
            let ok: Bool
            if n >= 2 { ok = (Double(withLine.count) >= max(1, Double(n) / 2) && Double(flags.filter { $0 }.count) >= 0.75 * Double(n)) || Double(withLine.count) >= 0.75 * Double(n) || cluster.contains { $0.2 == "ink" } }
            else { ok = (flags[0] && (firm >= 0.5 || cluster.filter { $0.2 == "edge" }.count >= 2)) || firm >= 0.85 }
            if ok { cuts.append(x) }
        }
        var xs = [left] + (cuts + forced).sorted() + [right]
        while xs.count > 2 {
            let widths = zip(xs, xs.dropFirst()).map { $1 - $0 }, k = widths.indices.min { widths[$0] < widths[$1] }!
            if widths[k] >= 2 * sp { break }; xs.remove(at: k == 0 ? 1 : k)
        }
        let music = syms.filter { ["note", "rest", "mRest", "multiRest", "mRpt", "multiRpt"].contains($0.fam) && $0.p >= 0.4 && selected[0].y0 - 4 * sp <= $0.cy && $0.cy <= selected.last!.y1 + 4 * sp }
        func empty(_ a: Double, _ b: Double) -> Bool { !music.contains { a <= $0.cx && $0.cx <= b } }
        while xs.count > 2 && empty(xs[xs.count - 2], xs.last!) { xs.remove(at: xs.count - 2) }
        while xs.count > 2 && empty(xs[0], xs[1]) { xs.remove(at: 1) }
        var k = 1
        while k < xs.count - 2 { if xs[k + 1] - xs[k] < 4 * sp && empty(xs[k], xs[k + 1]) { xs.replaceSubrange(k...(k + 1), with: [(xs[k] + xs[k + 1]) / 2]) } else { k += 1 } }
        for st in selected {
            let old = st.bars.map { syms[$0] }; var next: [Int] = []
            for (a, b) in zip(xs, xs.dropFirst()) {
                let matches = old.filter { !$0.synthetic && abs($0.box[0] - a) < 1.5 * sp && abs($0.box[2] - b) < 1.5 * sp }
                if let match = matches.max(by: { $0.p < $1.p }) { match.box[0] = a; match.box[2] = b; next.append(match.i) }
                else { next.append(syntheticBar(&syms, st: st, x0: a, x1: b)) }
            }
            st.bars = next; st.x0 = left; st.x1 = right
        }
    }

    private static func fillGaps(_ syms: inout [ScoreSymbol], staves: [ScoreStaff]) {
        assign(syms, staves)
        for (k, st) in staves.enumerated() where !st.bars.isEmpty {
            let boxes = st.bars.map { syms[$0].box }
            let loose = syms.filter { symbol in symbol.staff == k && (symbol.fam == "note" || symbol.fam == "rest") && symbol.p >= 0.25 &&
                !boxes.contains(where: { box in box[0] - 0.5 * st.sp <= symbol.cx && symbol.cx <= box[2] + 0.5 * st.sp }) }
            guard !loose.isEmpty else { continue }
            var edges = [(-Double.infinity, boxes[0][0])]
            if boxes.count > 1 { for i in 0..<(boxes.count - 1) { edges.append((boxes[i][2], boxes[i+1][0])) } }
            edges.append((boxes.last![2], Double.infinity))
            var spans: [(Double,Double)] = []
            for (rawA, rawB) in edges {
                let contents = loose.filter { rawA <= $0.cx && $0.cx <= rawB }
                guard !contents.isEmpty else { continue }
                let a = rawA.isInfinite ? contents.map { $0.box[0] }.min()! - 1.5 * st.sp : rawA
                let b = rawB.isInfinite ? contents.map { $0.box[2] }.max()! + 1.5 * st.sp : rawB
                guard b - a >= 1.5 * st.sp else { continue }
                let lineCuts = syms.filter { $0.staff == k && $0.fam == "barLine" && $0.p >= 0.5 && a + st.sp < $0.cx && $0.cx < b - st.sp }.map(\.cx).sorted()
                let xs = [a] + lineCuts + [b]
                for i in 0..<(xs.count - 1) where contents.contains(where: { xs[i] <= $0.cx && $0.cx <= xs[i+1] }) { spans.append((xs[i],xs[i+1])) }
            }
            for (a,b) in spans {
                let i = syms.count, bar = ScoreSymbol(i:i,cls:"measure",post:[:],p:0,n:0,box:[a,st.y0,b,st.y1]);bar.synthetic = true;syms.append(bar);st.bars.append(i)
            }
            st.bars.sort { syms[$0].cx < syms[$1].cx }
        }
        for s in syms { if s.fam != "measure" { s.staff = -1; s.bar = -1 } }
    }

    private static func snapBars(_ syms: inout [ScoreSymbol], staves: [ScoreStaff]) {
        let lines = syms.filter { $0.fam == "barLine" && $0.p >= 0.4 }
        for st in staves {
            for pair in zip(st.bars, st.bars.dropFirst()) {
                let a = syms[pair.0], b = syms[pair.1], mid = (a.box[2] + b.box[0]) / 2
                let near = lines.filter { abs($0.cx - mid) <= 4 * st.sp && $0.cy >= st.y0 - st.sp && $0.cy <= st.y1 + st.sp }
                let x = near.min(by: { abs($0.cx-mid) < abs($1.cx-mid) })?.cx ?? (a.box[2] > b.box[0] ? mid : nil)
                if let x, a.box[0] < x && x < b.box[2] { a.box[2] = x; b.box[0] = x }
            }
            var kept: [Int] = []
            for i in st.bars {
                let s = syms[i]
                if s.synthetic && s.box[2] - s.box[0] < 1.5 * st.sp, let next = st.bars.drop(while: { $0 != i }).dropFirst().first {
                    syms[next].box[0] = s.box[0]
                } else { kept.append(i) }
            }
            st.bars = kept
        }
    }

    private static func staffScore(_ staffs: [DetectedStaff], syms: [ScoreSymbol]) -> Double {
        guard !staffs.isEmpty else { return 0 }
        return Double(syms.filter { s in (s.fam == "measure" || s.fam == "note" || s.fam == "rest") && s.p >= 0.5 &&
            staffs.contains(where: { s.cy >= $0.lines[0] - $0.spacing/2 && s.cy <= $0.lines[4] + $0.spacing/2 && s.cx >= $0.x0-$0.spacing && s.cx <= $0.x1+$0.spacing }) }.count)
    }
    private static func quantiles(_ values: [Float]) -> (Float,Float) {
        guard !values.isEmpty else { return (1,0) }
        var h=[Int](repeating:0,count:256)
        for x in values { if x.isFinite { h[min(255,max(0,Int((x*255).rounded())))] += 1 } }
        func q(_ target:Int)->Float { var s=0;for i in 0..<256{s+=h[i];if s>target{return Float(i)/255}};return 1 }
        return (q(values.count/2),q(values.count/100))
    }

    private static func syntheticBar(_ syms: inout [ScoreSymbol], st: ScoreStaff, x0: Double, x1: Double) -> Int {
        let i = syms.count
        syms.append(ScoreSymbol(i: i, cls: "measure", post: [:], p: 0, n: 0, box: [x0, st.y0, x1, st.y1]))
        syms[i].synthetic = true
        return i
    }

    private static func family(_ cls: String) -> String { String(cls.split(separator: "_", maxSplits: 1)[0]) }
    private static func overlap(_ box: [Double], _ y0: Double, _ y1: Double) -> Double { max(0, min(box[3], y1) - max(box[1], y0)) }
    private static func distance(_ x: Double, _ a: Double, _ b: Double) -> Double { x < a ? a - x : (x > b ? x - b : 0) }
    private static func median(_ xs: [Double]) -> Double? { let x = xs.sorted(); return x.isEmpty ? nil : x[x.count / 2] }
    private static func rounded(_ x: Double, _ digits: Int) -> Double { let f = pow(10.0, Double(digits)); return (x * f).rounded() / f }
    private static func iou(_ a: [Double], _ b: [Double]) -> Double {
        guard a.count == 4, b.count == 4 else { return 0 }
        let w = max(0, min(a[2], b[2]) - max(a[0], b[0])), h = max(0, min(a[3], b[3]) - max(a[1], b[1]))
        let inter = w * h, aa = max(0, a[2] - a[0]) * max(0, a[3] - a[1]), ab = max(0, b[2] - b[0]) * max(0, b[3] - b[1])
        return inter / max(1e-12, aa + ab - inter)
    }
    private static func softmax(_ values: [Float]) -> [Float] { guard let m = values.max() else { return [] }; let e = values.map { exp($0 - m) }, z = e.reduce(0, +); return e.map { $0 / max(z, 1e-12) } }
}
