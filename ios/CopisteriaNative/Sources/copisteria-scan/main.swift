import Foundation
import CopisteriaNative

// Native image import and symbol detection, also useful for exercising the iOS library on macOS.
let arguments = Array(CommandLine.arguments.dropFirst())
guard (2...4).contains(arguments.count) else {
    fputs("usage: copisteria-scan MODEL_DIR IMAGE [JSON_OUT] [LONG_SIDE=2048]\n", stderr)
    exit(2)
}

do {
    let longSide: Int
    if arguments.count == 4 {
        guard let size = Int(arguments[3]) else { throw PageImageError.invalidLongSide }
        longSide = size
    } else { longSide = 2048 }
    let started = Date()
    let directory = URL(fileURLWithPath: arguments[0], isDirectory: true)
    let scanner = try NativePageScanner(modelDirectory: directory)
    let result = try await scanner.scan(url: URL(fileURLWithPath: arguments[1]), longSide: longSide)
    let json: [String: Any] = [
        "coordinateSpace": "upright-source-pixels-top-left",
        "sourceWidth": result.sourceWidth, "sourceHeight": result.sourceHeight,
        "detectorWidth": result.detectorWidth, "detectorHeight": result.detectorHeight,
        "detections": result.detections.map {
            ["classIndex": $0.classIndex, "score": $0.confidence, "box": $0.box, "attributes": $0.attributeLogits] as [String: Any]
        },
    ]
    let encoded = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
    if arguments.count >= 3 { try encoded.write(to: URL(fileURLWithPath: arguments[2]), options: .atomic) }
    else { print(String(decoding: encoded, as: UTF8.self)) }
    fputs("detections=\(result.detections.count) elapsed=\(String(format: "%.3f", Date().timeIntervalSince(started)))s\n", stderr)
} catch {
    fputs("scan failed: \(error.localizedDescription)\n", stderr)
    exit(1)
}
