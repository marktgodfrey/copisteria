import Foundation
import SheetMusicCore
import SheetMusicMusicXML

/// Restores MusicXML melisma extensions that the score parser currently does not model.
enum SacredHarpLyrics {
    static func applyFont(to score: inout Score) {
        score.parts.mapValues { part in
            var part = part
            part.staves.mapValues { staff in
                var staff = staff
                staff.measures = staff.measures.map { measure in
                    var measure = measure
                    measure.voices = measure.voices.map { voice in
                        var voice = voice
                        voice.elements.mapValues { element in
                            guard case var .chord(chord) = element else { return element }
                            for index in chord.lyrics.indices {
                                chord.lyrics[index].properties.face = "Baskerville"
                                chord.lyrics[index].properties.size = 14
                            }
                            return .chord(chord)
                        }
                        return voice
                    }
                    return measure
                }
                return staff
            }
            return part
        }
    }

    static func applyExtensions(to score: inout Score, musicXML: String) throws {
        let root = try XMLTree.parse(musicXML)
        guard root.name == "score-partwise" else { throw Error.invalidScore }
        let rawParts = root.children.filter { $0.name == "part" }
        guard rawParts.count == 4, score.parts.count == 4,
              score.parts.allSatisfy({ $0.staves.count == 1 })
        else { throw Error.partMismatch }
        guard let firstStaff = score.parts.first?.staves.first else { return }
        let effectiveDurations = firstStaff.measures.effectiveMeasureDurations()
        let measureDurations = effectiveDurations.map { $0.ticks(division: score.division) }
        var measureBases: [Int] = []
        var base = 0
        for duration in measureDurations {
            measureBases.append(base)
            base += duration
        }

        var pending: [SpanKey: Point] = [:]
        var spans: [(Point, Point, Int)] = []
        for (partIndex, rawPart) in rawParts.enumerated() {
            let rawMeasures = rawPart.children.filter { $0.name == "measure" }
            guard rawMeasures.count == score.parts[partIndex].staves.first?.measures.count,
                  rawMeasures.count == measureBases.count
            else { throw Error.measureMismatch }

            for (measureIndex, rawMeasure) in rawMeasures.enumerated() {
                var divisions = 1
                var cursor = 0
                var lastOnsetByVoice: [String: Int] = [:]
                var voiceOrder: [String: Int] = [:]
                var lyricOccurrences: [String: Int] = [:]
                for child in rawMeasure.children {
                    switch child.name {
                    case "attributes":
                        if let value = child.children.first(where: { $0.name == "divisions" })?.text.trimmingCharacters(in: .whitespacesAndNewlines),
                           let parsed = Int(value), parsed > 0 { divisions = parsed }
                    case "backup":
                        cursor -= try durationTicks(child, divisions: divisions, scoreDivision: score.division)
                        guard cursor >= 0 else { throw Error.invalidTiming }
                    case "forward":
                        cursor += try durationTicks(child, divisions: divisions, scoreDivision: score.division)
                    case "note":
                        let voice = child.children.first(where: { $0.name == "voice" })?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? "1"
                        let voiceIndex = voiceOrder[voice] ?? voiceOrder.count
                        voiceOrder[voice] = voiceIndex
                        let isChordTone = child.children.contains { $0.name == "chord" }
                        let onset = isChordTone ? (lastOnsetByVoice[voice] ?? cursor) : cursor
                        let point = Point(part: partIndex, measure: measureIndex, voice: voiceIndex, voiceID: voice, onset: onset)
                        for lyric in child.children.filter({ $0.name == "lyric" }) {
                            let verseNumber = Int(lyric.attributes["number"] ?? "1") ?? 1
                            guard verseNumber > 0 else { throw Error.invalidVerse }
                            let verse = verseNumber - 1
                            let text = lyric.children.first(where: { $0.name == "text" })?.text ?? ""
                            let occurrenceKey = "\(voice)|\(verse)|\(text)"
                            var anchor = point
                            anchor.lyricText = text
                            anchor.lyricOccurrence = lyricOccurrences[occurrenceKey, default: 0]
                            if !text.isEmpty { lyricOccurrences[occurrenceKey, default: 0] += 1 }
                            for extend in lyric.children.filter({ $0.name == "extend" }) {
                                switch extend.attributes["type"] {
                                case "start":
                                    let key = SpanKey(part: partIndex, voice: voice, verse: verse)
                                    guard pending[key] == nil else { throw Error.nestedExtension }
                                    pending[key] = anchor
                                case "stop":
                                    let key = SpanKey(part: partIndex, voice: voice, verse: verse)
                                    guard let start = pending.removeValue(forKey: key) else { throw Error.unmatchedStop }
                                    spans.append((start, point, verse))
                                default:
                                    break
                                }
                            }
                        }
                        if !isChordTone {
                            lastOnsetByVoice[voice] = onset
                            cursor += try durationTicks(child, divisions: divisions, scoreDivision: score.division)
                        }
                    default:
                        break
                    }
                }
            }
        }
        guard pending.isEmpty else { throw Error.unmatchedStart }

        var updates: [(Point, Int, Int, Int)] = []
        for (start, end, verse) in spans {
            let startTick = measureBases[start.measure] + start.onset
            let endTick = measureBases[end.measure] + end.onset
            let span = endTick - startTick
            guard span > 0 else { continue }
            guard start.part == end.part, start.voiceID == end.voiceID,
                  start.part < score.parts.count,
                  !score.parts[start.part].staves.isEmpty,
                  start.measure < score.parts[start.part].staves[0].measures.count,
                  start.voice < score.parts[start.part].staves[0].measures[start.measure].voices.count
            else { throw Error.anchorMismatch }
            let measure = score.parts[start.part].staves[0].measures[start.measure]
            guard let elementIndex = elementIndex(matching: start, verse: verse, voice: measure.voices[start.voice]),
            case let .chord(chord) = measure.voices[start.voice].elements[elementIndex],
            chord.lyrics.indices.contains(verse), !chord.lyrics[verse].text.isEmpty
            else { throw Error.anchorMismatch }
            updates.append((start, verse, span, elementIndex))
        }
        for (point, verse, span, elementIndex) in updates {
            guard point.part < score.parts.count else { throw Error.anchorMismatch }
            var part = score.parts[point.part]
            guard !part.staves.isEmpty, point.measure < part.staves[0].measures.count else { throw Error.anchorMismatch }
            var staff = part.staves[0]
            var measure = staff.measures[point.measure]
            guard point.voice < measure.voices.count else { throw Error.anchorMismatch }
            var voice = measure.voices[point.voice]
            guard case var .chord(chord) = voice.elements[elementIndex], chord.lyrics.indices.contains(verse)
            else { throw Error.anchorMismatch }
            chord.lyrics[verse].ticks = span
            voice.elements.updateValue(at: elementIndex) { $0 = .chord(chord) }
            measure.voices[point.voice] = voice
            staff.measures[point.measure] = measure
            part.staves.updateValue(at: 0) { $0 = staff }
            score.parts.updateValue(at: point.part) { $0 = part }
        }
    }

    private static func durationTicks(_ node: XMLNode, divisions: Int, scoreDivision: Int) throws -> Int {
        guard let value = node.children.first(where: { $0.name == "duration" })?.text.trimmingCharacters(in: .whitespacesAndNewlines),
              let duration = Int(value), duration >= 0
        else { throw Error.invalidTiming }
        return Int((Double(duration) * Double(scoreDivision) / Double(divisions)).rounded())
    }

    private static func elementIndex(matching point: Point, verse: Int, voice: Voice) -> Int? {
        // The parser does not materialize MusicXML forward gaps in Voice.elements.
        // Match by lyric occurrence instead of summing those compressed durations;
        // synthetic tuplet-padding rests cannot be mistaken for a text anchor.
        var occurrence = 0
        for index in voice.elements.indices {
            guard case let .chord(chord) = voice.elements[index],
                  chord.lyrics.indices.contains(verse), chord.lyrics[verse].text == point.lyricText else { continue }
            if occurrence == point.lyricOccurrence { return index }
            occurrence += 1
        }
        return nil
    }

    private struct Point {
        let part: Int
        let measure: Int
        let voice: Int
        let voiceID: String
        let onset: Int
        var lyricText = ""
        var lyricOccurrence = 0
    }

    private struct SpanKey: Hashable {
        let part: Int
        let voice: String
        let verse: Int
    }

    private enum Error: LocalizedError {
        case invalidScore, partMismatch, measureMismatch, invalidTiming, invalidVerse
        case nestedExtension, unmatchedStop, unmatchedStart, anchorMismatch
        var errorDescription: String? {
            switch self {
            case .invalidScore: "Expected a MusicXML score-partwise document."
            case .partMismatch: "MusicXML lyric anchors do not match the parsed score parts."
            case .measureMismatch: "MusicXML lyric anchors do not match the parsed score measures."
            case .invalidTiming: "MusicXML lyric extension has invalid timing data."
            case .invalidVerse: "MusicXML lyric extension has an invalid verse number."
            case .nestedExtension: "MusicXML starts a second melisma before ending the first in the same voice and verse."
            case .unmatchedStop: "MusicXML has a melisma stop without a matching start."
            case .unmatchedStart: "MusicXML has a melisma start without a matching stop."
            case .anchorMismatch: "MusicXML lyric extension could not be matched to a parsed note."
            }
        }
    }

    private final class XMLNode {
        let name: String
        let attributes: [String: String]
        var text = ""
        var children: [XMLNode] = []
        init(name: String, attributes: [String: String]) { self.name = name; self.attributes = attributes }
    }

    private final class XMLTree: NSObject, XMLParserDelegate {
        private(set) var root: XMLNode?
        private var stack: [XMLNode] = []
        private var parseError: Error?

        static func parse(_ string: String) throws -> XMLNode {
            let delegate = XMLTree()
            let parser = XMLParser(data: Data(string.utf8))
            parser.delegate = delegate
            parser.shouldResolveExternalEntities = false
            guard parser.parse(), let root = delegate.root else {
                throw delegate.parseError ?? SacredHarpLyrics.Error.invalidScore
            }
            return root
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String]) {
            let node = XMLNode(name: elementName, attributes: attributeDict)
            if let parent = stack.last { parent.children.append(node) } else { root = node }
            stack.append(node)
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { stack.last?.text += string }
        func parser(_ parser: XMLParser, parseErrorOccurred parseError: Swift.Error) { self.parseError = SacredHarpLyrics.Error.invalidScore }
        func parser(_ parser: XMLParser, validationErrorOccurred validationError: Swift.Error) { self.parseError = SacredHarpLyrics.Error.invalidScore }
        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) { _ = stack.popLast() }
    }
}
