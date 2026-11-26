import Foundation
import XCTest
@testable import CopisteriaNative

#if canImport(CoreML) && canImport(ImageIO) && canImport(CoreGraphics)
final class NativeScoreFrontParityTests: XCTestCase {
    private struct RawPage: Decodable { let detections: [RawDetection] }
    private struct RawDetection: Decodable { let classIndex: Int; let score: Float; let box: [Float]; let attributes: [Float] }
    private struct ModelManifest: Decodable { let detector: DetectorVocabulary }

    func testNativeFrontAndFeaturesMatchPythonOracle() throws {
        guard let configured = ProcessInfo.processInfo.environment["COPISTERIA_FRONT_ORACLE_DIR"] else {
            throw XCTSkip("Set COPISTERIA_FRONT_ORACLE_DIR to run the Python front-end parity fixture.")
        }
        let dir = URL(fileURLWithPath: configured, isDirectory: true)
        let outputRoot = dir.deletingLastPathComponent()
        let oracleURL = dir.appendingPathComponent("oracle.json")
        let pageURL = dir.appendingPathComponent("page.png")
        let detectionsURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["COPISTERIA_RAW_DETECTIONS"] ??
            outputRoot.appendingPathComponent("examples/native-scan-0224.json").path)
        let modelDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["COPISTERIA_MODEL_DIR"] ??
            outputRoot.appendingPathComponent("coreml").path, isDirectory: true)

        let oracle = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: oracleURL)) as? [String: Any])
        let expectedSymbols = try XCTUnwrap(oracle["symbols"] as? [[String: Any]])
        let expectedStaves = try XCTUnwrap(oracle["staves"] as? [[String: Any]])
        let expectedSystems = try XCTUnwrap(oracle["systems"] as? [[String: Any]])
        let expectedArrays = try XCTUnwrap(oracle["arrays"] as? [String: Any])
        let raw = try JSONDecoder().decode(RawPage.self, from: Data(contentsOf: detectionsURL))
        let detections = raw.detections.map { Detection(classIndex: $0.classIndex, confidence: $0.score,
                                                         box: $0.box, attributeLogits: $0.attributes) }
        let manifest = try JSONDecoder().decode(ModelManifest.self,
            from: Data(contentsOf: modelDir.appendingPathComponent("manifest.json")))
        let page = try PageImage.prepareLayout(data: Data(contentsOf: pageURL))
        fputs("parity: front start\n", stderr)
        let layout = NativeScoreFront.build(detections: detections, vocabulary: manifest.detector, page: page)
        fputs("parity: front done symbols=\(layout.syms.count) staves=\(layout.staves.count) systems=\(layout.systems.count)\n", stderr)
        let features = try NativeScoreFeatures.arrays(layout: layout, vocabulary: manifest.detector)
        fputs("parity: features done n=\(features.symbols.count)\n", stderr)

        XCTAssertEqual(layout.syms.count, expectedSymbols.count,
                       "symbol count native=\(layout.syms.count), Python=\(expectedSymbols.count); first native symbols=\(layout.syms.prefix(3).map { ($0.i,$0.cls,$0.staff,$0.bar,$0.synthetic) })")
        for i in 0..<min(layout.syms.count, expectedSymbols.count) {
            let actual = layout.syms[i], expected = expectedSymbols[i]
            XCTAssertEqual(actual.i, expected["i"] as? Int ?? -1, "symbol \(i) index")
            XCTAssertEqual(actual.cls, expected["cls"] as? String ?? "", "symbol \(i) class")
            XCTAssertEqual(actual.staff, expected["staff"] as? Int ?? -1, "symbol \(i) staff class=\(actual.cls)")
            XCTAssertEqual(actual.bar, expected["bar"] as? Int ?? -1, "symbol \(i) bar class=\(actual.cls)")
            XCTAssertEqual(actual.synthetic, expected["synthetic"] as? Bool ?? false, "symbol \(i) synthetic class=\(actual.cls)")
            if let box = expected["box"] as? [Double] { for j in 0..<4 { XCTAssertEqual(actual.box[j], box[j], accuracy: 1.1, "symbol \(i) box[\(j)]") } }
            let expPost = expected["post"] as? [String: Double] ?? [:]
            for (key, value) in expPost { XCTAssertEqual(actual.post[Int(key) ?? -1] ?? 0, value, accuracy: 0.002, "symbol \(i) posterior[\(key)]") }
        }

        XCTAssertEqual(layout.staves.count, expectedStaves.count, "native staff count \(layout.staves.count), Python \(expectedStaves.count)")
        for i in 0..<min(layout.staves.count, expectedStaves.count) {
            let a = layout.staves[i], e = expectedStaves[i]
            XCTAssertEqual(a.bars, e["bars"] as? [Int] ?? [], "staff \(i) bars")
            for (name, actual) in [("sp",a.sp),("y0",a.y0),("y1",a.y1),("x0",a.x0),("x1",a.x1)] {
                XCTAssertEqual(actual, e[name] as? Double ?? .nan, accuracy: 1.1, "staff \(i) \(name)")
            }
            XCTAssertEqual(a.system, e["system"] as? Int ?? -1, "staff \(i) system")
            XCTAssertEqual(a.pos, e["pos"] as? Int ?? -1, "staff \(i) pos")
            if let lineX0 = e["line_x0"] as? Double, let actual = a.lineX0 { XCTAssertEqual(actual, lineX0, accuracy: 2, "staff \(i) line_x0") }
        }
        XCTAssertEqual(layout.systems.count, expectedSystems.count, "native systems \(layout.systems.count), Python \(expectedSystems.count)")
        for i in 0..<min(layout.systems.count, expectedSystems.count) {
            let a = layout.systems[i], e = expectedSystems[i]
            XCTAssertEqual(a.staves, e["staves"] as? [Int] ?? [], "system \(i) staves")
            XCTAssertEqual(a.columns, e["columns"] as? [[Int]] ?? [], "system \(i) columns")
        }

        XCTAssertEqual(features.symbols, expectedArrays["sym"] as? [Int] ?? [], "reading-order symbols")
        let arrayKeys = ["fam","cls_ids","cls_p","p","geo","staffpos","nstaves","sys","col","staff","pos_v","pos_p","dots_p","voice_p","grace_p","stem_p","cand"]
        for key in arrayKeys {
            guard let expected = expectedArrays[key] else { XCTFail("Python oracle has no array \(key)"); continue }
            let wanted = Self.flatten(expected)
            // `cand` is kept as diagnostic metadata by Python and is intentionally not a model input.
            // The Swift fixture has no sub-threshold candidates, so its expected candidate flags are all false.
            let actual: [Double]
            if key == "cand" { actual = [Double](repeating: 0, count: wanted.count) }
            else {
                guard let actualArray = features.inputs[key] else { XCTFail("Native features have no array \(key)"); continue }
                actual = CoreMLTensor.values(actualArray).map(Double.init)
            }
            XCTAssertEqual(actual.count, wanted.count, "array \(key) length native=\(actual.count), Python=\(wanted.count)")
            if actual.count == wanted.count {
                if let mismatch = actual.indices.first(where: { abs(actual[$0]-wanted[$0]) > 0.002 }) {
                    XCTFail("array \(key) first mismatch [\(mismatch)]: native=\(actual[mismatch]), Python=\(wanted[mismatch])")
                }
            }
        }
    }

    private static func flatten(_ value: Any) -> [Double] {
        if let values = value as? [Any] { return values.flatMap(flatten) }
        if let number = value as? NSNumber { return [number.doubleValue] }
        return []
    }
}
#endif
