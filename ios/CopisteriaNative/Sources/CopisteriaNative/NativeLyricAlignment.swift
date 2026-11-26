import Foundation

/// Source evidence is retained in the exported analysis, including omitted matches.
struct LyricAlignmentReport: Codable, Sendable {
    var coordinateSpace = "upright-source-pixels-top-left"
    var placements: [LyricPlacement] = []
    var review: [LyricReviewItem] = []
}

struct LyricPlacement: Codable, Sendable {
    let text: String
    let box: [Double]
    let confidence: Float
    let staff: Int
    let verse: Int
    let symbols: [Int]
    let estimatedBounds: Bool
}

struct LyricReviewItem: Codable, Sendable {
    let text: String
    let box: [Double]
    let reason: String
    var confidence: Float? = nil
}

enum NativeLyricAlignment {
    /// Crop out notation before OCR; stacked verses are easily mistaken for
    /// vertical words when Vision sees the surrounding stems and staff lines.
    static func staffClefs(in reading: ScoreReading) -> [Int: String] {
        Dictionary(uniqueKeysWithValues: reading.layout.staves.indices.compactMap { index in
            reading.layout.staves[index].bars.first.flatMap { reading.tok[$0]?.value("clef") }.map { (index, $0) }
        })
    }

    static func lyricRegions(in layout: ScoreLayout, clefs: [Int: String] = [:]) -> [[Double]] {
        layout.staves.indices.compactMap { index in
            let staff = layout.staves[index]
            guard staff.sp > 0 else { return nil }
            let next = layout.staves.filter { $0.y0 > staff.y1 && $0.x0 < staff.x1 && $0.x1 > staff.x0 }.min { $0.y0 < $1.y0 }
            let sameSystem = next.map { $0.system == staff.system && staff.system >= 0 } ?? false
            let allowVerses = sameSystem || clefs[index].map { !$0.hasPrefix("F") } == true
            let top = staff.y1 + staff.sp
            let bottom = min(layout.height, allowVerses ? min(next?.y0 ?? layout.height, staff.y1 + 20 * staff.sp) - 2 * staff.sp : min(next?.y0 ?? layout.height, staff.y1 + 4 * staff.sp))
            guard bottom - top > staff.sp else { return nil }
            return [max(0, staff.x0 - 2 * staff.sp), top, min(layout.width, staff.x1 + 2 * staff.sp), bottom]
        }
    }

    private struct Syllable {
        var text: String
        var box: [Double]
        var confidence: Float
        var before = false
        var after = false
        var extend = false
        var estimated = false
        var textX: Double? = nil
        var x: Double { textX ?? (box[0] + box[2]) / 2 }
    }

    private struct NoteGroup {
        var x: Double
        var events: [ScoreEvent]
    }

    static func attach(_ text: [LyricTextBox], layout: ScoreLayout, built: [[WriterMeasure]]) -> LyricAlignmentReport {
        var report = LyricAlignmentReport()
        // Writer events have already undergone rhythm repair, chord grouping and
        // clipping. Match these surviving events, not raw detector hypotheses.
        var staffEvents: [Int: [ScoreEvent]] = [:]
        var clefs: [Int: String] = [:]
        for part in built { for measure in part { for staff in measure.staves.compactMap({ $0 }) {
            staffEvents[staff.staff, default: []] += staff.voices.keys.sorted().flatMap { staff.voices[$0] ?? [] }
            if clefs[staff.staff] == nil { clefs[staff.staff] = staff.state.clef }
        } } }
        var byStaff: [Int: [LyricTextBox]] = [:]
        for token in text {
            guard token.box.count == 4, token.box.allSatisfy(\.isFinite), token.box[2] > token.box[0], token.box[3] > token.box[1] else { continue }
            let cy = (token.box[1] + token.box[3]) / 2
            // Assign inter-staff text to the closest staff above it. Limit the
            // band so titles, credits and full verses below a tune stay out.
            let candidates = layout.staves.indices.filter { i in
                let s = layout.staves[i]
                return s.sp > 0 && cy > s.y1 + 0.3 * s.sp
                    && token.box[2] >= s.x0 - 2 * s.sp && token.box[0] <= s.x1 + 2 * s.sp
                    && token.box[3] - token.box[1] <= 4 * s.sp
            }
            guard let staff = candidates.min(by: { cy - layout.staves[$0].y1 < cy - layout.staves[$1].y1 }) else { continue }
            let s = layout.staves[staff]
            let nextTop = layout.staves.filter { $0.y0 > s.y1 && $0.x0 < s.x1 && $0.x1 > s.x0 }.map(\.y0).min() ?? layout.height
            guard token.box[3] < nextTop - 0.2 * s.sp else { continue }
            let hasLowerStaff = layout.systems.indices.contains(s.system) && layout.systems[s.system].staves.contains { layout.staves[$0].y0 > s.y1 }
            let allowVerses = hasLowerStaff || clefs[staff].map { !$0.hasPrefix("F") } == true
            guard allowVerses ? cy < s.y1 + 20 * s.sp : cy < s.y1 + 4 * s.sp else { continue }
            if token.text.contains(where: { $0.isWhitespace }) {
                report.review.append(LyricReviewItem(text: token.text, box: token.box, reason: "OCR returned a line without individual word positions", confidence: token.confidence))
                continue
            }
            byStaff[staff, default: []].append(token)
        }

        for staff in byStaff.keys.sorted() {
            let spacing = layout.staves[staff].sp
            let allEvents = staffEvents[staff] ?? []
            let notes = allEvents.filter { $0.kind == "note" && $0.grace == "none" && !$0.copied }.sorted { $0.x < $1.x }
            var groups: [NoteGroup] = []
            for note in notes {
                if let last = groups.last, abs(note.x - last.x) < 0.45 * spacing {
                    groups[groups.count - 1].events.append(note)
                } else { groups.append(NoteGroup(x: note.x, events: [note])) }
            }
            var rows: [[LyricTextBox]] = []
            func center(_ token: LyricTextBox) -> Double { (token.box[1] + token.box[3]) / 2 }
            func center(_ row: [LyricTextBox]) -> Double { row.map(center).sorted()[row.count / 2] }
            for token in (byStaff[staff] ?? []).sorted(by: { $0.box[3] < $1.box[3] }) {
                if let row = rows.indices.min(by: { abs(center(rows[$0]) - center(token)) < abs(center(rows[$1]) - center(token)) }),
                   abs(center(rows[row]) - center(token)) < 1.05 * spacing {
                    rows[row].append(token)
                } else { rows.append([token]) }
            }
            for (rowIndex, unsorted) in rows.enumerated() {
                var row = unsorted.sorted { $0.box[0] < $1.box[0] }
                var verse = rowIndex + 1
                // Printed stanza numbers are metadata, never syllables.
                if let first = row.first, let number = Int((first.text == "I." || first.text == "l.") ? "1" : first.text.trimmingCharacters(in: CharacterSet(charactersIn: ".)"))), (1...99).contains(number) {
                    verse = number; row.removeFirst()
                }
                let syllables = syllables(row)
                let matches = match(syllables, groups: groups, spacing: spacing)
                for (i, syllable) in syllables.enumerated() {
                    guard let gi = matches[i] else {
                        report.review.append(LyricReviewItem(text: syllable.text, box: syllable.box, reason: syllable.confidence < 0.5 ? "Low OCR confidence" : "No unambiguous note alignment", confidence: syllable.confidence))
                        continue
                    }
                    let group = groups[gi]
                    let targets = group.events.filter { !$0.tieStop && !$0.lyrics.contains(where: { $0.verse == verse }) }
                    guard !targets.isEmpty else {
                        report.review.append(LyricReviewItem(text: syllable.text, box: syllable.box, reason: "Verse already assigned or tied continuation", confidence: syllable.confidence)); continue
                    }
                    let syllabic = syllable.before ? (syllable.after ? "middle" : "end") : (syllable.after ? "begin" : "single")
                    for event in targets { event.lyrics.append(ScoreLyric(verse: verse, text: syllable.text, syllabic: syllabic)) }
                    report.placements.append(LyricPlacement(text: syllable.text, box: syllable.box, confidence: syllable.confidence, staff: staff, verse: verse, symbols: targets.map(\.si), estimatedBounds: syllable.estimated))
                    if syllable.estimated {
                        report.review.append(LyricReviewItem(text: syllable.text, box: syllable.box, reason: "Syllable position estimated inside an OCR word; verify alignment", confidence: syllable.confidence))
                    }
                    // Only explicit OCR underscores justify extensions over
                    // untied notes. A gap between words alone is not evidence.
                    if syllable.extend {
                        let nextMatch = matches.dropFirst(i + 1).compactMap { $0 }.first ?? groups.count
                        let continuation = ((gi + 1)..<max(gi + 1, nextMatch)).filter { groups[$0].x <= syllable.box[2] + spacing }
                        for target in targets {
                            let following = continuation.compactMap { g in groups[g].events.first { $0.voice == target.voice && !$0.chord && !$0.lyrics.contains(where: { $0.verse == verse }) } }
                            // Do not carry a melisma across an intervening rest.
                            let stopX = allEvents.filter { ["rest", "mrest"].contains($0.kind) && $0.voice == target.voice && $0.x > target.x }.map(\.x).min() ?? .infinity
                            extend(target, over: following.filter { $0.x < stopX }, verse: verse)
                        }
                    }
                }
            }
            // Tied notes are reliable evidence of a continued syllable, even
            // when the printed extender was too thin for OCR to recognize.
            for event in notes where event.tie && !event.lyrics.isEmpty {
                for lyric in event.lyrics where !lyric.text.isEmpty {
                    var previous = event
                    var continuation: [ScoreEvent] = []
                    for next in notes where next.x > event.x && next.voice == event.voice && next.step == event.step && next.octave == event.octave && next.alter == event.alter {
                        guard previous.tie && next.tieStop && !next.lyrics.contains(where: { $0.verse == lyric.verse }) else { break }
                        continuation.append(next); previous = next
                    }
                    extend(event, over: continuation, verse: lyric.verse)
                }
            }
        }
        return report
    }

    private static func extend(_ start: ScoreEvent, over following: [ScoreEvent], verse: Int) {
        guard !following.isEmpty, let index = start.lyrics.firstIndex(where: { $0.verse == verse }) else { return }
        start.lyrics[index].extend = "start"
        for (i, event) in following.enumerated() {
            event.lyrics.append(ScoreLyric(verse: verse, text: "", extend: i == following.count - 1 ? "stop" : "continue"))
        }
    }

    private static func syllables(_ row: [LyricTextBox]) -> [Syllable] {
        var result: [Syllable] = []
        var join = false
        for token in row {
            let value = token.text.replacingOccurrences(of: "‐", with: "-").replacingOccurrences(of: "‑", with: "-").replacingOccurrences(of: "–", with: "-")
            let chars = Array(value)
            var start = 0
            for end in 0...chars.count where end == chars.count || chars[end] == "-" || chars[end] == "_" {
                if end > start {
                    let word = String(chars[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if word.contains(where: { $0.isLetter }) {
                        let width = token.box[2] - token.box[0]
                        let box = [token.box[0] + width * Double(start) / Double(max(1, chars.count)), token.box[1], token.box[0] + width * Double(end) / Double(max(1, chars.count)), token.box[3]]
                        result.append(Syllable(text: word, box: box, confidence: token.confidence, before: join, estimated: token.estimatedBounds || value.contains(" ") || (value.contains("-") && start > 0) || (value.contains("-") && end < chars.count)))
                        join = false
                    }
                }
                if end < chars.count {
                    if chars[end] == "-" { if !result.isEmpty { result[result.count - 1].after = true }; join = true }
                    if chars[end] == "_", !result.isEmpty {
                        result[result.count - 1].textX = result[result.count - 1].x
                        result[result.count - 1].extend = true
                        result[result.count - 1].box[2] = max(result[result.count - 1].box[2], token.box[2])
                    }
                }
                start = end + 1
            }
        }
        return result
    }

    /// Sequence alignment allows notes to be skipped for melismas but never
    /// reuses a note position or moves a later syllable to an earlier note.
    private static func match(_ syllables: [Syllable], groups: [NoteGroup], spacing: Double) -> [Int?] {
        let n = syllables.count, m = groups.count
        guard n > 0 && m > 0 else { return Array(repeating: nil, count: n) }
        var costs = Array(repeating: Array(repeating: Double.infinity, count: m + 1), count: n + 1)
        var back = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        costs[0] = Array(repeating: 0, count: m + 1)
        for i in 1...n {
            costs[i][0] = Double(i) * 4; back[i][0] = 1
            let syllable = syllables[i - 1]
            let distances = groups.map { group in group.events.contains(where: { !$0.tieStop }) ? abs(syllable.x - group.x) / spacing : Double.infinity }
            let nearest = distances.indices.sorted { distances[$0] < distances[$1] }
            let best = nearest[0]
            let unique = nearest.count == 1 || distances[nearest[1]] - distances[best] > 0.2
            for j in 1...m {
                costs[i][j] = costs[i][j - 1]; back[i][j] = 2
                if costs[i - 1][j] + 4 < costs[i][j] { costs[i][j] = costs[i - 1][j] + 4; back[i][j] = 1 }
                let distance = distances[j - 1]
                if syllable.confidence >= 0.5 && j - 1 == best && distance <= 2 && unique, costs[i - 1][j - 1] + distance < costs[i][j] {
                    costs[i][j] = costs[i - 1][j - 1] + distance; back[i][j] = 3
                }
            }
        }
        var output = [Int?](repeating: nil, count: n), i = n, j = m
        while i > 0 {
            if back[i][j] == 3 { output[i - 1] = j - 1; i -= 1; j -= 1 }
            else if back[i][j] == 2 && j > 0 { j -= 1 }
            else { i -= 1 }
        }
        return output
    }
}
