import CopisteriaNative
import PhotosUI
import SwiftUI

struct ContentView: View {
    @State private var model = ScanViewModel()
    @State private var photo: PhotosPickerItem?
    @State private var pendingCapture: UIImage?
    @State private var cameraError: String?
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    introduction
                    captureControls
                    resolutionControl
                    status
                    if model.result != nil {
                        NavigationLink {
                            SacredHarpView(model: model)
                        } label: {
                            Label("FaSoLaMify", systemImage: "music.note.list")
                                .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 8)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.isBusy)
                        .accessibilityIdentifier("sacredHarp")
                    }
                    if let image = model.image {
                        Button { model.editCrop() } label: {
                            Label("Crop image", systemImage: "crop")
                        }
                        .buttonStyle(.bordered)
                        .disabled(!model.canCrop)
                        .accessibilityIdentifier("cropImage")
                        let sourceSize = model.result.map { CGSize(width: $0.sourceWidth, height: $0.sourceHeight) } ?? image.size
                        ScanOverlay(image: image, sourceSize: sourceSize, detections: model.visibleDetections, showBoxes: model.showBoxes)
                            .frame(height: min(620, max(300, 340 * sourceSize.height / sourceSize.width)))
                        if let result = model.result { resultControls(result) }
                    } else {
                        ContentUnavailableView("A page of music, ready to read", systemImage: "music.note.list",
                                               description: Text("Capture one page with the camera, import a photo, or try the bundled sample."))
                            .padding(.vertical, 18)
                    }
                }
                .padding()
            }
            .navigationTitle("FaSoLaMifier")
            .navigationBarTitleDisplayMode(.inline)
            .fullScreenCover(isPresented: $model.isCameraPresented, onDismiss: {
                if let image = pendingCapture {
                    pendingCapture = nil
                    model.acceptCameraImage(image)
                }
                if let message = cameraError {
                    cameraError = nil
                    model.showError(message)
                }
            }) {
                DocumentCamera(isPresented: $model.isCameraPresented) { image in
                    pendingCapture = image
                } onFailure: { error in
                    cameraError = error.localizedDescription
                }
                .ignoresSafeArea()
            }
            .fullScreenCover(item: $model.cropRequest) { request in
                ImageCropView(image: request.image, initialSelection: request.selection) {
                    model.cropRequest = nil
                } onScan: { selection in
                    Task { await model.applyCrop(selection, request: request) }
                }
            }
            .alert("Scan needs attention", isPresented: Binding(
                get: { model.alert != nil },
                set: { if !$0 { model.alert = nil } }
            ), presenting: model.alert) { alert in
                if alert.offersSettings {
                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                }
                Button("OK", role: .cancel) {}
            } message: { alert in
                Text(alert.message)
            }
            .onChange(of: photo) { _, item in
                guard let item else { return }
                Task {
                    do {
                        guard let data = try await item.loadTransferable(type: Data.self) else {
                            model.showError("The photo library did not return an image.")
                            return
                        }
                        model.preparePhoto(data: data)
                    } catch { model.showError(error.localizedDescription) }
                    photo = nil
                }
            }
        }
        .tint(.teal)
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Scan a score").font(.largeTitle.bold())
            Text("I once was round, but now I’m shaped.")
                .foregroundStyle(.secondary)
            Text("Scan the symbols, then create an experimental four-shape Sacred Harp score on this device.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var captureControls: some View {
        VStack(spacing: 10) {
            Button {
                Task { await model.requestCamera() }
            } label: {
                Label("Scan with camera", systemImage: "document.viewfinder")
                    .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 8)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("scanCamera")
            .disabled(model.isBusy || !model.canUseCamera)

            HStack(spacing: 12) {
                PhotosPicker(selection: $photo, matching: .images) {
                    Label("Import photo", systemImage: "photo")
                        .frame(maxWidth: .infinity)
                }
                .accessibilityIdentifier("importPhoto")
                Button { Task { await model.loadSample() } } label: {
                    Label("Try sample", systemImage: "music.note")
                        .frame(maxWidth: .infinity)
                }
                .accessibilityIdentifier("trySample")
            }
            .buttonStyle(.bordered)
            .disabled(model.isBusy)
            if !model.canUseCamera {
                Text("Camera capture is available on a supported iPhone or iPad. Try the sample or import a photo on the simulator.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var resolutionControl: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Scan resolution · long side").font(.caption).foregroundStyle(.secondary)
            Picker("Scan resolution", selection: $model.longSide) {
                Text("1024 px").tag(1024)
                Text("1536 px").tag(1536)
                Text("2048 px").tag(2048)
            }
            .pickerStyle(.segmented)
            .disabled(model.isBusy)
            if model.canRescan {
                Button("Rescan at this resolution") { Task { await model.rescan() } }
                    .font(.footnote)
            }
        }
    }

    private var status: some View {
        HStack(spacing: 10) {
            if model.isBusy { ProgressView() }
            else { Image(systemName: model.result == nil ? "viewfinder" : "checkmark.circle.fill").foregroundStyle(.teal) }
            VStack(alignment: .leading, spacing: 4) {
                Text(model.status).font(.headline).accessibilityIdentifier("scanStatus")
                if let seconds = model.elapsedSeconds {
                    Text(String(format: "%.2f s · CPU · first scan includes model loading", seconds))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(.teal.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .contain)
    }

    private func resultControls(_ result: CopisteriaNative.PageScan) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("\(result.detections.count) symbols detected")
                .font(.title2.bold()).accessibilityIdentifier("scanSummary")
            Text("Page \(result.sourceWidth) × \(result.sourceHeight) · model input \(result.detectorWidth) × \(result.detectorHeight)")
                .font(.caption).foregroundStyle(.secondary)
                .accessibilityIdentifier("scanDimensions")
            Toggle("Show symbol boxes", isOn: $model.showBoxes)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Overlay confidence")
                    Spacer()
                    Text(model.minimumConfidence, format: .percent.precision(.fractionLength(0)))
                        .monospacedDigit()
                }
                Slider(value: $model.minimumConfidence, in: 0.05...0.95, step: 0.05)
                    .accessibilityLabel("Overlay confidence")
                Text("\(model.visibleDetections.count) boxes shown. The JSON report includes every detection above the detector's 5% cutoff.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let url = model.exportURL {
                ShareLink(item: url) { Label("Share detection JSON", systemImage: "square.and.arrow.up") }
                    .buttonStyle(.bordered).accessibilityIdentifier("shareReport")
            }
            Text("Most frequent symbols").font(.headline)
            ForEach(model.counts.prefix(10)) { item in
                HStack {
                    Text(item.name).font(.system(.footnote, design: .monospaced))
                    Spacer()
                    Text(item.count, format: .number).monospacedDigit()
                }
            }
        }
    }
}
