import Foundation

/// Selects a printed tune title from full-page OCR boxes in upright source pixels.
enum NativeSongTitle {
    private struct Row {
        var boxes: [LyricTextBox]
        var centerY: Double { boxes.map { ($0.box[1] + $0.box[3]) / 2 }.reduce(0, +) / Double(boxes.count) }
        var medianHeight: Double {
            let values = boxes.map { $0.box[3] - $0.box[1] }.sorted()
            return values[values.count / 2]
        }
    }

    static func select(from boxes: [LyricTextBox], firstStaffY: Double) -> String? {
        guard firstStaffY.isFinite, firstStaffY > 0 else { return nil }
        let usable = boxes.filter { box in
            box.box.count == 4 && box.box.allSatisfy(\.isFinite) &&
            box.box[3] > box.box[1] && box.box[3] < firstStaffY &&
            box.confidence >= 0.45 && !box.estimatedBounds
        }.sorted { ($0.box[1] + $0.box[3]) < ($1.box[1] + $1.box[3]) }

        var rows: [Row] = []
        for box in usable {
            let center = (box.box[1] + box.box[3]) / 2
            if let index = rows.indices.min(by: { abs(rows[$0].centerY - center) < abs(rows[$1].centerY - center) }),
               abs(rows[index].centerY - center) <= max(4, min(box.box[3] - box.box[1], rows[index].medianHeight) * 0.55) {
                rows[index].boxes.append(box)
            } else {
                rows.append(Row(boxes: [box]))
            }
        }

        let candidates = rows.compactMap { row -> (height: Double, text: String)? in
            var ordered = row.boxes.sorted { $0.box[0] < $1.box[0] }
            func isNumber(_ box: LyricTextBox) -> Bool {
                box.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    .range(of: #"^[\[(]?[0-9]+[.)\]]?$"#, options: .regularExpression) != nil
            }
            // A distant edge number is usually the hymn/page number. Nearby
            // numbers may belong to a title such as "Psalm 23" and stay intact.
            let isolation = row.medianHeight * 1.5
            while ordered.count > 1, isNumber(ordered[0]), ordered[1].box[0] - ordered[0].box[2] > isolation { ordered.removeFirst() }
            while ordered.count > 1, isNumber(ordered[ordered.count - 1]), ordered[ordered.count - 1].box[0] - ordered[ordered.count - 2].box[2] > isolation { ordered.removeLast() }
            let words = ordered.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            let text = words.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            let letters = text.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
            guard letters >= 3, !text.isEmpty else { return nil }
            return (row.medianHeight, text)
        }
        guard let best = candidates.max(by: { $0.height < $1.height }), best.height > 0 else { return nil }
        // A title should stand out in print size from nearby section and credit rows.
        let credible = candidates.filter { $0.height >= best.height * 0.78 }
        guard credible.count == 1 else { return nil }
        return best.text
    }

    static func addingWorkTitle(_ title: String?, to musicXML: String) -> String {
        guard let title else { return musicXML }
        let escaped = title.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        guard let range = musicXML.range(of: #"<score-partwise\b[^>]*>"#, options: .regularExpression) else { return musicXML }
        let work = "\n  <work><work-title>\(escaped)</work-title></work>"
        return musicXML.replacingCharacters(in: range, with: musicXML[range] + work)
    }
}
