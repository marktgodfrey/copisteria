import Foundation
import XCTest
@testable import CopisteriaNative

final class NativeCameraLayoutTests: XCTestCase {
    func testSavedCameraPageCanBeArranged() throws {
        let env = ProcessInfo.processInfo.environment
        guard let image = env["COPISTERIA_CAMERA_IMAGE"], let report = env["COPISTERIA_CAMERA_REPORT"],
              let models = env["COPISTERIA_MODEL_DIR"] else {
            throw XCTSkip("Set COPISTERIA_CAMERA_IMAGE, COPISTERIA_CAMERA_REPORT and COPISTERIA_MODEL_DIR to replay a camera scan.")
        }
        struct RawDetection: Decodable {
            let classIndex: Int, score: Float, box: [Float], attributes: [Float]
        }
        struct RawPage: Decodable {
            let sourceWidth: Int, sourceHeight: Int, detections: [RawDetection]
        }
        struct Manifest: Decodable { let detector: DetectorVocabulary }
        let raw = try JSONDecoder().decode(RawPage.self, from: Data(contentsOf: URL(fileURLWithPath: report)))
        let raster = try PageImage.prepareLayout(data: Data(contentsOf: URL(fileURLWithPath: image)))
        let page = PreparedPage(pixels: raster.pixels, width: raster.width, height: raster.height,
                                sourceWidth: raw.sourceWidth, sourceHeight: raw.sourceHeight)
        let directory = URL(fileURLWithPath: models)
        let vocabulary = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: directory.appendingPathComponent("manifest.json"))).detector
        let detections = raw.detections.map { Detection(classIndex: $0.classIndex, confidence: $0.score, box: $0.box, attributeLogits: $0.attributes) }
        let layout = NativeScoreFront.build(detections: detections, vocabulary: vocabulary, page: page)
        print("Camera replay: staves=\(layout.staves.map { [$0.y0, $0.y1, $0.x0] }), systems=\(layout.systems.map(\.staves))")
        let reading = try NativeEvidenceReader(directory: directory).read(layout: layout, detectorVocabulary: vocabulary)
        print("Camera replay: part plans=\(NativeScoreWriter.plans(reading))")
        let xml = try NativeScoreWriter.write(reading)
        let arranged = try NativeSingingArrangement.arrange(xml)
        XCTAssertTrue(arranged.musicXML.contains("<part-name>Bass</part-name>"))
    }
}
