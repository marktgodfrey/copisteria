import CopisteriaNative
import SwiftUI

struct ScanOverlay: View {
    let image: UIImage
    let sourceSize: CGSize
    let detections: [Detection]
    let showBoxes: Bool

    var body: some View {
        GeometryReader { geometry in
            let scale = min(geometry.size.width / sourceSize.width, geometry.size.height / sourceSize.height)
            let size = CGSize(width: sourceSize.width * scale, height: sourceSize.height * scale)
            let origin = CGPoint(x: (geometry.size.width - size.width) / 2, y: (geometry.size.height - size.height) / 2)
            ZStack {
                Color.black.opacity(0.04)
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size.width, height: size.height)
                    .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
                if showBoxes {
                    Canvas { context, _ in
                        context.clip(to: Path(CGRect(origin: origin, size: size)))
                        for detection in detections where detection.box.count == 4 && detection.box.allSatisfy(\.isFinite) {
                            let box = detection.box
                            let rect = CGRect(x: origin.x + CGFloat(box[0]) * scale,
                                              y: origin.y + CGFloat(box[1]) * scale,
                                              width: CGFloat(box[2] - box[0]) * scale,
                                              height: CGFloat(box[3] - box[1]) * scale)
                            if rect.width > 0, rect.height > 0 {
                                context.stroke(Path(rect), with: .color(.teal), lineWidth: 1)
                            }
                        }
                    }
                    .allowsHitTesting(false)
                }
            }
        }
        .accessibilityLabel("Scanned page with \(showBoxes ? detections.count : 0) symbol boxes")
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }
}
