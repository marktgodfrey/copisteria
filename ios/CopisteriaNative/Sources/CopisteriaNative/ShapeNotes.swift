import Foundation

/// Four-shape Sacred Harp glyphs from SMuFL U+E1B0…E1B9.
/// Use the bundled Bravura font with Core Text; Unicode alone is insufficient.
public enum ShapeNote: String, Sendable {
    case fa, so, la, mi

    public static func forDiatonicStep(_ step: Int, tonicStep: Int, minor: Bool = false) -> ShapeNote {
        let relativeMajor = tonicStep + (minor ? 2 : 0)
        let degree = ((step - relativeMajor) % 7 + 7) % 7
        return [.fa, .so, .la, .fa, .so, .la, .mi][degree]
    }

    /// Half notes and longer are hollow; shorter notes are filled.
    public func scalar(hollow: Bool, stemUp: Bool) -> Unicode.Scalar {
        let white: UInt32
        switch self {
        case .so: white = 0xE1B0
        case .la: white = 0xE1B2
        case .fa: white = stemUp ? 0xE1B6 : 0xE1B4
        case .mi: white = 0xE1B8
        }
        return Unicode.Scalar(white + (hollow ? 0 : 1))!
    }
}
