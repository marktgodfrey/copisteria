import CopisteriaNative
import Foundation

let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count == 3 else {
    fputs("usage: copisteria-engrave MODEL_DIR IMAGE OUTPUT_DIR\n", stderr)
    exit(2)
}
do {
    let scanner = try NativeScoreScanner(modelDirectory: URL(fileURLWithPath: arguments[0], isDirectory: true))
    let result = try await scanner.scan(data: Data(contentsOf: URL(fileURLWithPath: arguments[1])))
    let directory = URL(fileURLWithPath: arguments[2], isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try result.transcription.write(to: directory.appendingPathComponent("transcription.musicxml"), atomically: true, encoding: .utf8)
    try result.musicXML.write(to: directory.appendingPathComponent("score.shapes.musicxml"), atomically: true, encoding: .utf8)
    try result.arrangementReport.write(to: directory.appendingPathComponent("arrangement.json"), atomically: true, encoding: .utf8)
    print("staves=\(result.staves) systems=\(result.systems) detections=\(result.detections) detector=\(result.detectorLongSide) elapsed=\(String(format: "%.2f", result.elapsedSeconds))s")
    for stage in result.stageTimings.keys.sorted() {
        print("\(stage)=\(String(format: "%.3f", result.stageTimings[stage]!))s")
    }
} catch {
    fputs("engraving failed: \(error.localizedDescription)\n", stderr)
    exit(1)
}
