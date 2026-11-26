import SwiftUI
import UIKit

struct ImageCropView: View {
    let image: UIImage
    let initialSelection: CGRect
    let onCancel: () -> Void
    let onScan: (CGRect) -> Void

    @State private var selection: CGRect
    @State private var dragStart: CGRect?

    init(image: UIImage, initialSelection: CGRect, onCancel: @escaping () -> Void, onScan: @escaping (CGRect) -> Void) {
        self.image = image
        self.initialSelection = initialSelection
        self.onCancel = onCancel
        self.onScan = onScan
        _selection = State(initialValue: Self.bounded(
            initialSelection,
            minimumWidth: min(1, max(0.05, 24 / max(image.size.width, 1))),
            minimumHeight: min(1, max(0.05, 24 / max(image.size.height, 1)))
        ))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Text("Crop around the title, notes, and lyrics. Drag a corner to resize, or drag inside the selection to move it.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)

                GeometryReader { geometry in
                    let fitted = fittedImageSize(in: geometry.size)
                    let imageRect = CGRect(
                        x: (geometry.size.width - fitted.width) / 2,
                        y: (geometry.size.height - fitted.height) / 2,
                        width: fitted.width,
                        height: fitted.height
                    )
                    let cropRect = denormalized(selection, in: imageRect)

                    ZStack(alignment: .topLeading) {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(width: fitted.width, height: fitted.height)
                            .position(x: imageRect.midX, y: imageRect.midY)

                        dimOutside(cropRect, canvasSize: geometry.size)
                            .allowsHitTesting(false)

                        Rectangle()
                            .stroke(.white, lineWidth: 2)
                            .frame(width: cropRect.width, height: cropRect.height)
                            .position(x: cropRect.midX, y: cropRect.midY)
                            .contentShape(Rectangle())
                            .gesture(moveGesture(in: imageRect))
                            .accessibilityElement()
                            .accessibilityLabel("Crop selection")
                            .accessibilityValue("\(Int(selection.width * image.size.width)) by \(Int(selection.height * image.size.height)) pixels")
                            .accessibilityIdentifier("cropSelection")

                        ForEach(CropCorner.allCases) { corner in
                            cornerHandle(corner, at: cropRect, imageRect: imageRect)
                        }
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                Button("Reset to full image", systemImage: "arrow.uturn.backward") {
                    selection = CGRect(x: 0, y: 0, width: 1, height: 1)
                }
                .accessibilityIdentifier("resetCrop")
                .padding(.bottom, 8)
            }
            .navigationTitle("Crop image")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                        .accessibilityIdentifier("cancelCrop")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Scan") { onScan(bounded(selection)) }
                        .accessibilityIdentifier("applyCrop")
                }
            }
        }
    }

    private func cornerHandle(_ corner: CropCorner, at rect: CGRect, imageRect: CGRect) -> some View {
        let point = corner.point(in: rect)
        return Circle()
            .fill(.white)
            .overlay(Circle().stroke(.teal, lineWidth: 2))
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .position(point)
            .gesture(resizeGesture(corner, in: imageRect))
            .accessibilityElement()
            .accessibilityLabel("Crop \(corner.accessibilityName) corner")
            .accessibilityValue("\(Int(selection.width * image.size.width)) by \(Int(selection.height * image.size.height)) pixels")
            .accessibilityIdentifier(corner.identifier)
            .accessibilityAdjustableAction { direction in
                let amount: CGFloat = direction == .increment ? 0.01 : -0.01
                adjust(corner, dx: corner.horizontalSign * amount, dy: corner.verticalSign * amount)
            }
    }

    private func dimOutside(_ rect: CGRect, canvasSize: CGSize) -> some View {
        Canvas { context, _ in
            var path = Path()
            path.addRect(CGRect(origin: .zero, size: canvasSize))
            path.addRect(rect)
            context.fill(path, with: .color(.black.opacity(0.55)), style: FillStyle(eoFill: true))
        }
    }

    private func moveGesture(in imageRect: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let start = dragStart ?? selection
                if dragStart == nil { dragStart = start }
                let dx = value.translation.width / max(imageRect.width, 1)
                let dy = value.translation.height / max(imageRect.height, 1)
                selection = CGRect(x: min(1 - start.width, max(0, start.minX + dx)),
                                   y: min(1 - start.height, max(0, start.minY + dy)),
                                   width: start.width, height: start.height)
            }
            .onEnded { _ in dragStart = nil }
    }

    private func resizeGesture(_ corner: CropCorner, in imageRect: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let start = dragStart ?? selection
                if dragStart == nil { dragStart = start }
                let dx = value.translation.width / max(imageRect.width, 1)
                let dy = value.translation.height / max(imageRect.height, 1)
                selection = resized(start, by: dx, dy: dy, from: corner)
            }
            .onEnded { _ in dragStart = nil }
    }

    private func adjust(_ corner: CropCorner, dx: CGFloat, dy: CGFloat) {
        selection = resized(selection, by: dx, dy: dy, from: corner)
    }

    private func resized(_ start: CGRect, by dx: CGFloat, dy: CGFloat, from corner: CropCorner) -> CGRect {
        var rect = start
        let minWidth = min(1, max(0.05, 24 / max(image.size.width, 1)))
        let minHeight = min(1, max(0.05, 24 / max(image.size.height, 1)))

        if corner.isLeft {
            rect.origin.x = min(start.maxX - minWidth, max(0, start.minX + dx))
            rect.size.width = start.maxX - rect.minX
        } else {
            rect.size.width = min(1 - start.minX, max(minWidth, start.width + dx))
        }
        if corner.isTop {
            rect.origin.y = min(start.maxY - minHeight, max(0, start.minY + dy))
            rect.size.height = start.maxY - rect.minY
        } else {
            rect.size.height = min(1 - start.minY, max(minHeight, start.height + dy))
        }
        return bounded(rect)
    }

    private func fittedImageSize(in available: CGSize) -> CGSize {
        let width = max(image.size.width, 1)
        let height = max(image.size.height, 1)
        let scale = min(available.width / width, available.height / height)
        return CGSize(width: width * scale, height: height * scale)
    }

    private func denormalized(_ rect: CGRect, in imageRect: CGRect) -> CGRect {
        CGRect(x: imageRect.minX + rect.minX * imageRect.width,
               y: imageRect.minY + rect.minY * imageRect.height,
               width: rect.width * imageRect.width,
               height: rect.height * imageRect.height)
    }

    private func bounded(_ rect: CGRect) -> CGRect {
        Self.bounded(rect,
                     minimumWidth: min(1, max(0.05, 24 / max(image.size.width, 1))),
                     minimumHeight: min(1, max(0.05, 24 / max(image.size.height, 1))))
    }

    private static func bounded(_ rect: CGRect, minimumWidth: CGFloat, minimumHeight: CGFloat) -> CGRect {
        let standardized = rect.standardized
        let minX = min(1 - minimumWidth, max(0, standardized.minX))
        let minY = min(1 - minimumHeight, max(0, standardized.minY))
        let width = min(1 - minX, max(minimumWidth, standardized.width))
        let height = min(1 - minY, max(minimumHeight, standardized.height))
        return CGRect(x: minX, y: minY, width: width, height: height)
    }
}

private enum CropCorner: String, CaseIterable, Identifiable {
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight

    var id: String { rawValue }
    var isLeft: Bool { self == .topLeft || self == .bottomLeft }
    var isTop: Bool { self == .topLeft || self == .topRight }
    var horizontalSign: CGFloat { isLeft ? -1 : 1 }
    var verticalSign: CGFloat { isTop ? -1 : 1 }
    var identifier: String { "crop\(rawValue.prefix(1).uppercased())\(rawValue.dropFirst())" }
    var accessibilityName: String { rawValue.replacingOccurrences(of: "([A-Z])", with: " $1", options: .regularExpression).lowercased() }

    func point(in rect: CGRect) -> CGPoint {
        CGPoint(x: isLeft ? rect.minX : rect.maxX, y: isTop ? rect.minY : rect.maxY)
    }
}
