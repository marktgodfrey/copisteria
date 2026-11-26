import Foundation
import CopisteriaNative

let args = Array(CommandLine.arguments.dropFirst())
guard args.count >= 3 else {
    fputs("usage: copisteria-smoke MODEL_DIR WIDTH HEIGHT [FLOAT32_BINARY_IMAGE] [JSON_OUT]\n", stderr)
    exit(2)
}

let started = Date()
do {
    let modelDir = URL(fileURLWithPath: args[0], isDirectory: true)
    let width = Int(args[1]) ?? 0, height = Int(args[2]) ?? 0
    guard (1...4096).contains(width), (1...4096).contains(height) else { throw NSError(domain: "copisteria", code: 1, userInfo: [NSLocalizedDescriptionKey: "image dimensions must be in 1...4096"]) }
    let inputPixels: [Float]
    if args.count > 3 {
        let data = try Data(contentsOf: URL(fileURLWithPath: args[3]))
        guard data.count == width * height * MemoryLayout<Float>.size else { throw NSError(domain: "copisteria", code: 3, userInfo: [NSLocalizedDescriptionKey: "image file must contain H*W float32 values"]) }
        inputPixels = data.withUnsafeBytes { raw in Array(raw.bindMemory(to: Float.self)) }
    } else {
        inputPixels = [Float](repeating: 1, count: width * height)
    }
    let detector = try NativeDetector(modelDirectory: modelDir)
    let result = try detector.detect(pixels: inputPixels, width: width, height: height)
    let elapsed = Date().timeIntervalSince(started)
    let json: [[String: Any]] = result.map { ["classIndex": $0.classIndex, "score": $0.confidence, "box": $0.box, "attributes": $0.attributeLogits] }
    let encoded = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
    if args.count > 4 { try encoded.write(to: URL(fileURLWithPath: args[4]), options: .atomic) }
    else { print(String(decoding: encoded, as: UTF8.self)) }
    fputs("detections=\(result.count) elapsed=\(String(format: "%.3f", elapsed))s\n", stderr)
} catch { fputs("inference failed: \(error)\n", stderr); exit(1) }
