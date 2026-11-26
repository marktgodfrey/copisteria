import SwiftUI
import UIKit
import VisionKit

@MainActor
struct DocumentCamera: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    var onCapture: (UIImage) -> Void
    var onFailure: (Error) -> Void

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let controller = VNDocumentCameraViewController()
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ uiViewController: VNDocumentCameraViewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(isPresented: $isPresented, onCapture: onCapture, onFailure: onFailure)
    }

    @MainActor
    // VisionKit's UI delegate is not concurrency-annotated in the SDK.
    final class Coordinator: NSObject, @preconcurrency VNDocumentCameraViewControllerDelegate {
        private var isPresented: Binding<Bool>
        private let onCapture: (UIImage) -> Void
        private let onFailure: (Error) -> Void

        init(
            isPresented: Binding<Bool>,
            onCapture: @escaping (UIImage) -> Void,
            onFailure: @escaping (Error) -> Void
        ) {
            self.isPresented = isPresented
            self.onCapture = onCapture
            self.onFailure = onFailure
        }

        func documentCameraViewController(
            _ controller: VNDocumentCameraViewController,
            didFinishWith scan: VNDocumentCameraScan
        ) {
            defer { isPresented.wrappedValue = false }

            guard scan.pageCount > 0 else {
                onFailure(DocumentCameraError.noPages)
                return
            }

            // VisionKit has no public page-limit setting. Accept exactly one
            // page rather than silently dropping additional captured pages.
            guard scan.pageCount == 1 else {
                onFailure(DocumentCameraError.multiplePages)
                return
            }

            onCapture(scan.imageOfPage(at: 0))
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
            isPresented.wrappedValue = false
        }

        func documentCameraViewController(
            _ controller: VNDocumentCameraViewController,
            didFailWithError error: Error
        ) {
            defer { isPresented.wrappedValue = false }
            onFailure(error)
        }
    }
}

private enum DocumentCameraError: LocalizedError {
    case noPages
    case multiplePages

    var errorDescription: String? {
        switch self {
        case .noPages:
            "The document camera did not capture any pages."
        case .multiplePages:
            "Scan one page at a time. Please scan again and save only one page."
        }
    }
}
