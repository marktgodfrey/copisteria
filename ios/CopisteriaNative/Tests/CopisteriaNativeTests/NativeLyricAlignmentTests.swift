import Foundation
import XCTest
@testable import CopisteriaNative

final class NativeLyricAlignmentTests: XCTestCase {
    private func note(_ x: Double, voice: Int = 1, chord: Bool = false) -> ScoreEvent {
        let e = ScoreEvent(x: x, kind: "note"); e.voice = voice; e.chord = chord; e.si = Int(x) + 100 * voice
        return e
    }

    private func box(_ text: String, _ x: Double, y: Double = 80, confidence: Float = 0.95) -> LyricTextBox {
        LyricTextBox(text: text, box: [x - 5, y, x + 5, y + 10], confidence: confidence)
    }

    private func attach(_ text: [LyricTextBox], _ events: [ScoreEvent]) -> LyricAlignmentReport {
        let staff = ScoreStaff(bars: [], sp: 10, y0: 20, y1: 60, x0: 0, x1: 200)
        let lower = ScoreStaff(bars: [], sp: 10, y0: 180, y1: 220, x0: 0, x1: 200)
        staff.system = 0; lower.system = 0
        let layout = ScoreLayout(syms: [], staves: [staff, lower], systems: [ScoreSystem(staves: [0, 1])], sp: 10, width: 200, height: 250, ink: false)
        let bar = WriterStaffBar(staff: 0, bar: 0, voices: Dictionary(grouping: events, by: \.voice), dirs: [], marks: ScoreBarMarks(), state: ScoreBarState())
        return NativeLyricAlignment.attach(text, layout: layout, built: [[WriterMeasure(staves: [bar])]])
    }

    func testVersesAndHyphensAttachToBothSharedVoicesAndChordMembers() {
        let a = note(20), chord = note(20.2, chord: true), lower = note(20, voice: 2), b = note(60), c = note(100)
        let report = attach([box("1.", 2), box("A", 20), box("-", 40), box("maz", 60), box("-", 80), box("ing", 100), box("2.", 2, y: 100), box("How", 20, y: 100), box("sweet", 60, y: 100)], [a, chord, lower, b, c])
        XCTAssertEqual(a.lyrics.map(\.text), ["A", "How"])
        XCTAssertEqual(a.lyrics.map(\.verse), [1, 2])
        XCTAssertEqual(chord.lyrics.map(\.text), ["A", "How"])
        XCTAssertEqual(lower.lyrics.map(\.text), ["A", "How"])
        XCTAssertEqual([a, b, c].map { $0.lyrics[0].syllabic }, ["begin", "middle", "end"])
        XCTAssertEqual(report.placements.count, 5)
        XCTAssertTrue(report.review.isEmpty)
    }

    func testAmbiguityLowConfidenceHeadersAndMissingWordBoxesAreNotPlaced() {
        let a = note(20), b = note(40)
        let line = LyricTextBox(text: "whole line", box: [10, 100, 60, 110], confidence: 0.99, estimatedBounds: true)
        let report = attach([box("Title", 20, y: 0), box("ambiguous", 30), box("faint", 20, y: 110, confidence: 0.2), line], [a, b])
        XCTAssertTrue(a.lyrics.isEmpty); XCTAssertTrue(b.lyrics.isEmpty)
        XCTAssertTrue(report.placements.isEmpty)
        XCTAssertEqual(report.review.count, 3)
    }

    func testEstimatedHyphenatedWordIsFlaggedForReview() {
        let events = [note(16), note(49), note(93)]
        let report = attach([LyricTextBox(text: "A-maz-ing", box: [10, 80, 110, 90], confidence: 0.99)], events)
        XCTAssertEqual(events.compactMap { $0.lyrics.first?.text }, ["A", "maz", "ing"])
        XCTAssertEqual(report.review.count, 3)
        XCTAssertTrue(report.placements.allSatisfy(\.estimatedBounds))
    }

    func testWideVerseBandsSurviveSplitSystemGrouping() {
        let upper = ScoreStaff(bars: [], sp: 10, y0: 20, y1: 60, x0: 0, x1: 200)
        let bass = ScoreStaff(bars: [], sp: 10, y0: 180, y1: 220, x0: 0, x1: 200)
        upper.system = 0; bass.system = 1
        let layout = ScoreLayout(syms: [], staves: [upper, bass], systems: [ScoreSystem(staves: [0]), ScoreSystem(staves: [1])], sp: 10, width: 200, height: 400, ink: false)
        let regions = NativeLyricAlignment.lyricRegions(in: layout, clefs: [0: "G2", 1: "F4"])
        XCTAssertEqual(regions[0][3], 160, "Treble verses should fill the band even if layout split the system")
        XCTAssertEqual(regions[1][3], 260, "Limit the band below the bass to exclude the next tune's title")
    }

    func testTiedContinuationCarriesAnExtenderWithoutRepeatingText() {
        let a = note(20), b = note(60), c = note(100)
        a.tie = true; b.tieStop = true; b.tie = true; c.tieStop = true
        _ = attach([box("grace", 20)], [a, b, c])
        XCTAssertEqual(a.lyrics.first?.extend, "start")
        XCTAssertEqual(b.lyrics.first?.extend, "continue")
        XCTAssertEqual(c.lyrics.first?.extend, "stop")
        XCTAssertEqual(b.lyrics.first?.text, "")
    }

    func testExplicitUnderscoreExtendsOnlyToItsPrintedEnd() {
        let a = note(20), b = note(60), c = note(120)
        _ = attach([box("O", 20), LyricTextBox(text: "___", box: [30, 80, 70, 90], confidence: 0.99)], [a, b, c])
        XCTAssertEqual(a.lyrics.first?.extend, "start")
        XCTAssertEqual(b.lyrics.first?.extend, "stop")
        XCTAssertTrue(c.lyrics.isEmpty)
    }

    func testMusicXMLLyricsEscapeAndSurviveSacredHarpArrangement() throws {
        let upper = note(20), lower = note(20, voice: 2)
        upper.lyrics = [ScoreLyric(verse: 1, text: "Lord's & mine", syllabic: "begin", extend: "start"), ScoreLyric(verse: 2, text: "O!")]
        XCTAssertEqual(upper.clone().lyrics.map(\.text), ["Lord's & mine", "O!"])
        let root = ScoreElement("score-partwise", nil, ["version": "4.0"])
        let list = root.add("part-list")
        for i in 1...2 {
            list.add("score-part", nil, ["id": "P\(i)"]).add("part-name", "Source \(i)")
            let measure = root.add("part", nil, ["id": "P\(i)"]).add("measure", nil, ["number": "1"])
            let attrs = measure.add("attributes"); attrs.add("divisions", "1"); attrs.add("key").add("fifths", "0")
            let time = attrs.add("time"); time.add("beats", "4"); time.add("beat-type", "4")
            NativeScoreWriter.noteXML(measure, event: i == 1 ? upper : lower, duration: 1, voice: 1, staff: nil, wholeRest: false)
        }
        let xml = root.xml()
        XCTAssertTrue(xml.contains("Lord's &amp; mine"))
        let arranged = try NativeSingingArrangement.arrange(xml)
        let tree = TestXMLBuilder(), parser = XMLParser(data: Data(arranged.musicXML.utf8)); parser.delegate = tree
        XCTAssertTrue(parser.parse())
        let lyrics = tree.root?.children.filter { $0.name == "part" }.flatMap { $0.children }.flatMap { $0.children }.flatMap { $0.children }.filter { $0.name == "lyric" } ?? []
        XCTAssertEqual(lyrics.count, 2)
        XCTAssertEqual(lyrics[0].children.first(where: { $0.name == "text" })?.text, "1. Lord's & mine")
        XCTAssertEqual(lyrics[0].children.first(where: { $0.name == "extend" })?.attributes["type"], "start")
        XCTAssertEqual(lyrics[1].attributes["number"], "2")
        XCTAssertEqual(lyrics[1].children.first(where: { $0.name == "text" })?.text, "2. O!")
    }

    func testRealScanAndReadingFixtureProduceLyricsInFinalXML() throws {
        guard let scan = ProcessInfo.processInfo.environment["COPISTERIA_LYRIC_SCAN"] else { throw XCTSkip("Set COPISTERIA_LYRIC_SCAN and COPISTERIA_SCORE_ORACLE_DIR for scan integration.") }
        let reading = try ScoreOracle.load().reading()
        let text = try NativeLyricRecognition.recognize(data: Data(contentsOf: URL(fileURLWithPath: scan)), regions: NativeLyricAlignment.lyricRegions(in: reading.layout, clefs: NativeLyricAlignment.staffClefs(in: reading)))
        XCTAssertEqual(try PageImage.prepareLayout(data: Data(contentsOf: URL(fileURLWithPath: scan))).sourceWidth, Int(reading.layout.width), "The scan must match the reading fixture's source dimensions")
        let written = try NativeScoreWriter.writeWithLyrics(reading, text: text)
        XCTAssertGreaterThan(written.lyrics.placements.count, 0)
        let arranged = try NativeSingingArrangement.arrange(written.musicXML)
        XCTAssertTrue(arranged.musicXML.contains("<lyric"))
        let directory = URL(fileURLWithPath: "/private/tmp/fasolamifier-lyrics-fixture")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try arranged.musicXML.write(to: directory.appendingPathComponent("score.shapes.musicxml"), atomically: true, encoding: .utf8)
        try JSONEncoder().encode(written.lyrics).write(to: directory.appendingPathComponent("lyrics.json"))
        try JSONEncoder().encode(text).write(to: directory.appendingPathComponent("ocr.json"))
    }

    func testMultipleVersesPrintTheirOriginalNumbersOnlyAtTheStart() throws {
        let parts = try arrangedLyricTexts(verses: [2, 4])
        XCTAssertFalse(parts.isEmpty)
        for texts in parts {
            XCTAssertEqual(texts, ["2. Sing", "4. Sing", "again", "again"])
        }
    }

    func testSingleVerseHasNoPrintedNumber() throws {
        // A lone verse retains its identity even if the scan calls it verse 4.
        for verse in [1, 4] {
            let parts = try arrangedLyricTexts(verses: [verse])
            XCTAssertFalse(parts.isEmpty)
            for texts in parts { XCTAssertEqual(texts, ["Sing", "again"]) }
        }
    }

    private func arrangedLyricTexts(verses: [Int]) throws -> [[String]] {
        let root = ScoreElement("score-partwise", nil, ["version": "4.0"])
        let list = root.add("part-list")
        for partIndex in 1...2 {
            list.add("score-part", nil, ["id": "P\(partIndex)"]).add("part-name", "Source \(partIndex)")
            let part = root.add("part", nil, ["id": "P\(partIndex)"])
            for measureIndex in 1...2 {
                let measure = part.add("measure", nil, ["number": String(measureIndex)])
                let attrs = measure.add("attributes")
                attrs.add("divisions", "1"); attrs.add("key").add("fifths", "0")
                let time = attrs.add("time"); time.add("beats", "4"); time.add("beat-type", "4")
                let event = note(20)
                event.lyrics = verses.map { ScoreLyric(verse: $0, text: measureIndex == 1 ? "Sing" : "again") }
                NativeScoreWriter.noteXML(measure, event: event, duration: 1, voice: 1, staff: nil, wholeRest: false)
            }
        }
        let arranged = try NativeSingingArrangement.arrange(root.xml())
        let builder = TestXMLBuilder(), parser = XMLParser(data: Data(arranged.musicXML.utf8))
        parser.delegate = builder
        XCTAssertTrue(parser.parse())
        var result: [[String]] = []
        for part in builder.root?.children ?? [] where part.name == "part" {
            var texts: [String] = []
            for measure in part.children where measure.name == "measure" {
                for note in measure.children where note.name == "note" {
                    for lyric in note.children where lyric.name == "lyric" {
                        if let text = lyric.children.first(where: { $0.name == "text" })?.text {
                            texts.append(text)
                        }
                    }
                }
            }
            if !texts.isEmpty { result.append(texts) }
        }
        return result
    }
}
