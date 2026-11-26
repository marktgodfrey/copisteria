import CoreML
import Foundation
import XCTest
@testable import CopisteriaNative

final class NativeScoreOracleTests: XCTestCase {
    func testNativeArrangementMatchesSavedGalleryScores() throws {
        guard let path = ProcessInfo.processInfo.environment["COPISTERIA_GALLERY_ORACLE_DIR"] else {
            throw XCTSkip("Set COPISTERIA_GALLERY_ORACLE_DIR to compare the existing gallery's transcriptions and engravings.")
        }
        let root = URL(fileURLWithPath: path)
        var checked = 0
        for directory in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).sorted(by: { $0.path < $1.path }) {
            let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            guard let source = files.first(where: { $0.pathExtension == "musicxml" && !$0.lastPathComponent.contains(".shapes.") }),
                  let expected = files.first(where: { $0.lastPathComponent.hasSuffix(".4staff.shapes.musicxml") }) else { continue }
            let result = try NativeSingingArrangement.arrange(String(contentsOf: source, encoding: .utf8))
            let actual = try ScoreOracle.musicSignature(result.musicXML)
            let wanted = try ScoreOracle.musicSignature(String(contentsOf: expected, encoding: .utf8))
            let differences = zip(actual, wanted).enumerated().filter { $0.element.0 != $0.element.1 }
            XCTAssertEqual(actual.count, wanted.count, directory.lastPathComponent)
            XCTAssertTrue(differences.isEmpty, "\(directory.lastPathComponent): \(differences.prefix(4).map { "\($0.offset): native=\($0.element.0) python=\($0.element.1)" }.joined(separator: "\n"))")
            let json = try JSONSerialization.jsonObject(with: Data(result.report.utf8)) as! [String: Any]
            let expectedReport = try JSONSerialization.jsonObject(with: Data(contentsOf: directory.appendingPathComponent("arrangement.json"))) as! [String: Any]
            let fit = json["register_fit"] as! [String: Any], expectedFit = expectedReport["register_fit"] as! [String: Any]
            XCTAssertEqual(fit["target_key"] as? String, expectedFit["target_key"] as? String, directory.lastPathComponent)
            checked += 1
        }
        XCTAssertGreaterThan(checked, 0)
    }

    func testJointRhythmUsesTripletOnsetsAndKeepsPlainEighths() {
        func events(_ spacing: Double, none: Double) -> [ScoreEvent] {
            (0..<6).map { i in
                let e = ScoreEvent(x: Double(i * 10), kind: "note"); e.typ = "eighth"
                let onset = Double(i) * spacing, beat = Int(onset), fraction = Int(((onset - Double(beat)) * 48).rounded())
                e.beatP = [Double](repeating: 0.1 / 16, count: 16); e.beatP[beat] += 0.9
                e.fracP = [Double](repeating: 0.1 / 48, count: 48); e.fracP[fraction] += 0.9
                e.tupP = [none, 1 - none] + [Double](repeating: 0, count: 6)
                return e
            }
        }
        let triplets = events(1 / 3, none: 0.6)
        NativeScoreRhythm.decode(triplets)
        XCTAssertEqual(triplets.dropLast().map(\.tup), Array(repeating: "3/2", count: 5))
        for (i, e) in triplets.enumerated() { XCTAssertEqual(e.onset ?? -1, Double(i) / 3, accuracy: 1e-9) }
        let plain = events(0.5, none: 0.4)
        NativeScoreRhythm.decode(plain)
        XCTAssertEqual(plain.dropLast().map(\.tup), Array(repeating: "none", count: 5))
    }

    func testAlignedConfidentHeadsRecoverChordBeforeStrictRhythmDecode() {
        let a = ScoreEvent(x: 278.35, kind: "note"); a.typ = "whole"; a.step = "E"; a.onset = 0; a.onsetP = 0.9998
        let b = ScoreEvent(x: 278.55, kind: "note"); b.typ = "whole"; b.step = "G"; b.onset = 0; b.onsetP = 0.9999
        var scores: [Double] = []
        let voices = NativeScoreRhythm.voices([a, b], spacing: 7.1, singleStaffPart: true, barLength: 4, scores: &scores)
        XCTAssertTrue(b.chord)
        XCTAssertEqual(voices[1]?.filter { $0.kind == "note" }.count, 2)
        XCTAssertEqual(b.dur, a.dur)
        XCTAssertEqual(NativeScoreWriter.voiceStarts(voices[1] ?? [], restLength: 4).end, 4)
    }

    func testEvidenceWindowRenumbersSystemsAndColumnsWithoutChangingPriors() throws {
        let inputs = ["sys": try CoreMLTensor.makeArray([0, 1, 1, 2], shape: [1, 4], dataType: .int32),
                      "col": try CoreMLTensor.makeArray([0, 4, 5, 8], shape: [1, 4], dataType: .int32),
                      "cls_p": try CoreMLTensor.makeArray([0.2, 0.8, 0.1, 0.9, 0.3, 0.7, 0.4, 0.6], shape: [1, 4, 2])]
        let window = try NativeEvidenceReader.window(inputs, indices: [1, 2, 3], systemOffset: 1)
        XCTAssertEqual(CoreMLTensor.values(window["sys"]!), [0, 0, 1])
        XCTAssertEqual(CoreMLTensor.values(window["col"]!), [0, 1, 4])
        XCTAssertEqual(CoreMLTensor.values(window["cls_p"]!), [0.1, 0.9, 0.3, 0.7, 0.4, 0.6])
        XCTAssertEqual(CoreMLTensor.values(inputs["col"]!), [0, 4, 5, 8])
    }

    func testNativeWriterMatchesPythonReadingOracle() throws {
        let oracle = try ScoreOracle.load()
        let reading = try oracle.reading()
        let result = try NativeScoreWriter.write(reading)
        let actual = try ScoreOracle.musicSignature(result)
        let expected = try ScoreOracle.musicSignature(String(contentsOf: oracle.directory.appendingPathComponent("transcription.musicxml"), encoding: .utf8))
        try result.write(to: oracle.directory.appendingPathComponent("native-transcription.musicxml"), atomically: true, encoding: .utf8)
        XCTAssertEqual(actual.count, expected.count, "Number of musical records differs from Python")
        let mismatches = zip(actual, expected).enumerated().filter { $0.element.0 != $0.element.1 }
        XCTAssertTrue(mismatches.isEmpty, "First musical differences: \(mismatches.prefix(12).map { "\($0.offset): native=\($0.element.0) python=\($0.element.1)" }.joined(separator: "\n"))")
    }

    func testNativeArrangementMatchesPythonTranscriptionOracle() throws {
        let oracle = try ScoreOracle.load()
        let source = try String(contentsOf: oracle.directory.appendingPathComponent("transcription.musicxml"), encoding: .utf8)
        let result = try NativeSingingArrangement.arrange(source)
        try result.musicXML.write(to: oracle.directory.appendingPathComponent("native-arranged.musicxml"), atomically: true, encoding: .utf8)
        try result.report.write(to: oracle.directory.appendingPathComponent("native-arrangement.json"), atomically: true, encoding: .utf8)
        let expected = try String(contentsOf: oracle.directory.appendingPathComponent("score.shapes.musicxml"), encoding: .utf8)
        let a = try ScoreOracle.musicSignature(result.musicXML), b = try ScoreOracle.musicSignature(expected)
        XCTAssertEqual(a.count, b.count)
        let mismatches = zip(a, b).enumerated().filter { $0.element.0 != $0.element.1 }
        XCTAssertTrue(mismatches.isEmpty, "First arrangement differences: \(mismatches.prefix(12).map { "\($0.offset): native=\($0.element.0) python=\($0.element.1)" }.joined(separator: "\n"))")
    }

    func testNativeEvidenceMatchesPythonTokenOracle() throws {
        let oracle = try ScoreOracle.load(), reading = try oracle.reading()
        let models = oracle.directory.deletingLastPathComponent().appendingPathComponent("coreml")
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: models.appendingPathComponent("manifest.json"))) as! [String: Any]
        let detectorData = try JSONSerialization.data(withJSONObject: manifest["detector"]!)
        let vocabulary = try JSONDecoder().decode(DetectorVocabulary.self, from: detectorData)
        let arrays = oracle.json["arrays"] as! [String: Any]
        let n = (arrays["sym"] as! [Int]).count
        let integerKeys = Set(["fam", "cls_ids", "staffpos", "nstaves", "sys", "col", "pos_v", "cls_mask", "attr_mask", "pad"])
        var inputs: [String: MLMultiArray] = [:]
        for key in ["fam","cls_ids","cls_p","p","geo","staffpos","nstaves","sys","col","pos_v","pos_p","dots_p","voice_p","grace_p","stem_p"] {
            let values = arrays[key] as! [Any], width = (values.first as? [Any])?.count ?? 1
            let flat = values.flatMap { value -> [Float] in if let a = value as? [NSNumber] { return a.map(\.floatValue) }; return [(value as! NSNumber).floatValue] }
            inputs[key] = try CoreMLTensor.makeArray(flat, shape: width == 1 ? [1,n] : [1,n,width], dataType: integerKeys.contains(key) ? .int32 : .float32)
        }
        for name in ["cls_mask", "attr_mask", "pad"] { inputs[name] = try CoreMLTensor.makeArray([Float](repeating: 0, count: n), shape: [1,n], dataType: .int32) }
        let tokens = EvidenceTokens(symbols: arrays["sym"] as! [Int], systems: arrays["sys"] as! [Int], inputs: inputs)
        let native = try NativeEvidenceReader(directory: models).read(layout: reading.layout, tokens: tokens, detectorVocabulary: vocabulary)
        var differences: [String] = []
        for (id, expected) in reading.tok {
            guard let actual = native.tok[id] else { differences.append("missing \(id)"); continue }
            for head in expected.heads.keys where actual.value(head) != expected.value(head) { differences.append("\(id).\(head): \(actual.value(head) ?? "nil") != \(expected.value(head) ?? "nil")") }
            if abs(actual.real - expected.real) > 0.0002 { differences.append("\(id).real") }
        }
        XCTAssertTrue(differences.isEmpty, "Evidence differs: \(differences.prefix(20))")
    }
}

struct ScoreOracle {
    let directory: URL
    let json: [String: Any]
    static func load() throws -> ScoreOracle {
        guard let path = ProcessInfo.processInfo.environment["COPISTERIA_SCORE_ORACLE_DIR"] else { throw XCTSkip("Set COPISTERIA_SCORE_ORACLE_DIR to the Python fixture directory for full parity checks.") }
        let directory = URL(fileURLWithPath: path)
        return ScoreOracle(directory: directory, json: try JSONSerialization.jsonObject(with: Data(contentsOf: directory.appendingPathComponent("oracle.json"))) as! [String: Any])
    }
    func reading() throws -> ScoreReading {
        let symbols = (json["symbols"] as! [[String: Any]]).map { row -> ScoreSymbol in
            let post = (row["post"] as! [String: Double]).reduce(into: [Int: Double]()) { $0[Int($1.key)!] = $1.value }
            let s = ScoreSymbol(i: row["i"] as! Int, cls: row["cls"] as! String, post: post, p: row["p"] as! Double, n: row["n"] as! Int, box: row["box"] as! [Double])
            s.staff = row["staff"] as! Int; s.bar = row["bar"] as! Int; s.synthetic = row["synthetic"] as! Bool
            s.attrs = row["attrs"] as? [String: String] ?? [:]; s.attrP = row["attr_p"] as? [String: Double] ?? [:]; s.attrDist = row["attr_dist"] as? [String: [String: Double]] ?? [:]
            return s
        }
        let staves = (json["staves"] as! [[String: Any]]).map { row -> ScoreStaff in
            let s = ScoreStaff(bars: row["bars"] as! [Int], sp: row["sp"] as! Double, y0: row["y0"] as! Double, y1: row["y1"] as! Double, x0: row["x0"] as! Double, x1: row["x1"] as! Double)
            s.system = row["system"] as! Int; s.pos = row["pos"] as! Int; return s
        }
        let systems = (json["systems"] as! [[String: Any]]).map { row -> ScoreSystem in let s = ScoreSystem(staves: row["staves"] as! [Int]); s.columns = row["columns"] as! [[Int]]; return s }
        let layout = ScoreLayout(syms: symbols, staves: staves, systems: systems, sp: staves[0].sp, width: json["width"] as! Double, height: json["height"] as! Double, ink: true)
        var tokens: [Int: SymbolReading] = [:]
        func string(_ value: Any?) -> String? { if value == nil || value is NSNull { return nil }; return (value as? String) ?? (value as? NSNumber)?.stringValue }
        for (key, value) in json["reading"] as! [String: [String: Any]] {
            var r = SymbolReading(real: (value["real"] as! [String: Any])["p"] as! Double)
            for head in ["cls","pos","voice","dots","tup","alter","grace","key","time","clef"] {
                if let h = value[head] as? [String: Any] { r.heads[head] = ReadingHead(value: string(h["v"]), probability: h["p"] as? Double ?? 0, distribution: head == "time" ? value["time_p"] as? [Double] ?? [] : []) }
            }
            r.chord = value["chord"] as? Double ?? 0; r.tie = value["tie"] as? Double ?? 0
            r.onset = value["onset"] as? Double; r.onsetP = value["onset_p"] as? Double ?? 0
            r.onsetBeatP = value["onset_beat_p"] as? [Double] ?? []; r.onsetFracP = value["onset_frac_p"] as? [Double] ?? []; r.tupP = value["tup_p"] as? [Double] ?? []
            tokens[Int(key)!] = r
        }
        return ScoreReading(layout: layout, tok: tokens, classes: json["classes"] as! [String])
    }
    static func musicSignature(_ xml: String) throws -> [String] {
        let builder = TestXMLBuilder(), parser = XMLParser(data: Data(xml.utf8)); parser.delegate = builder; parser.shouldResolveExternalEntities = false
        guard parser.parse(), let root = builder.root else { throw NativeScoreError("Invalid test MusicXML") }
        var result: [String] = []
        for part in root.children.filter({ $0.name == "part" }) {
            var divisions = 1.0
            for measure in part.children where measure.name == "measure" {
                var cursor = 0.0, last: [String: Double] = [:]
                let prefix = "\(part.attributes["id"] ?? "")/\(measure.attributes["number"] ?? "")"
                for element in measure.children {
                    func child(_ name: String) -> TestXMLNode? { element.children.first { $0.name == name } }
                    if element.name == "attributes" {
                        if let d = child("divisions").flatMap({ Double($0.text) }) { divisions = d }
                        for e in element.children where ["key", "time", "clef", "staves"].contains(e.name) { result.append(prefix + "/" + e.canonical()) }
                    } else if ["forward", "backup"].contains(element.name) {
                        cursor += (Double(child("duration")?.text ?? "0") ?? 0) / divisions * (element.name == "forward" ? 1 : -1)
                    } else if element.name == "note" {
                        let voice = child("voice")?.text ?? "1", staff = child("staff")?.text ?? "1", key = "\(staff):\(voice)", chord = child("chord") != nil
                        let start = chord ? last[key] ?? cursor : cursor
                        let duration = (Double(child("duration")?.text ?? "0") ?? 0) / divisions
                        let body = element.children.filter { !["duration","voice","staff"].contains($0.name) }.map { $0.canonical() }.joined()
                        result.append(prefix + "/\(staff)/\(voice)@" + String(format: "%.6f+%.6f", start, duration) + body + "\(element.attributes)")
                        if !chord { last[key] = start; cursor += duration }
                    }
                }
            }
        }
        return result
    }
}
final class TestXMLNode {
    let name: String; let attributes: [String: String]; var children: [TestXMLNode] = []; var text = ""
    init(_ name: String, _ attributes: [String: String]) { self.name = name; self.attributes = attributes }
    func canonical() -> String { name + "[" + attributes.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ",") + "]" + text.trimmingCharacters(in: .whitespacesAndNewlines) + "{" + children.map { $0.canonical() }.joined() + "}" }
}
final class TestXMLBuilder: NSObject, XMLParserDelegate {
    var root: TestXMLNode?; var stack: [TestXMLNode] = []
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String]) { let n = TestXMLNode(elementName, attributes); if let last = stack.last { last.children.append(n) } else { root = n }; stack.append(n) }
    func parser(_ parser: XMLParser, foundCharacters string: String) { stack.last?.text += string }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) { stack.removeLast() }
}
