import CopisteriaNative
import SheetMusicMusicXML
import SheetMusicLayoutApple
import SheetMusicUI
import SwiftUI

struct SacredHarpView: View {
    let model: ScanViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var score: Score?
    @State private var result: SacredHarpScan?
    @State private var error: String?
    @State private var exportURL: URL?
    @State private var reportURL: URL?
    @State private var run = 0
    @State private var previousOrientation: UIInterfaceOrientationMask = .portrait
    @State private var showsDetails = false
    @State private var lyricRenderingIssue = false
    @State private var preparingDisplay = false

    var body: some View {
        VStack(spacing: 0) {
            header.zIndex(1)
            if let score, let result {
                SacredHarpSystems(score: score, result: result)
            } else if let error {
                ContentUnavailableView {
                    Label("Score needs attention", systemImage: "music.note.list")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try again") { self.error = nil; run += 1 }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                Spacer()
                ProgressView().controlSize(.large)
                Text(readingStatus).font(.headline).padding(.top, 12)
                    .accessibilityIdentifier("scoreReadingStatus")
                Text("Reading music and lyrics, separating voices, and choosing a singing key. The first run can take a little longer.")
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
                Spacer()
            }
        }
        .navigationTitle(songTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .navigationBar)
        .statusBarHidden()
        .task(id: run) { await createScore() }
        .onAppear {
            switch CameraAppDelegate.windowScene?.interfaceOrientation {
            case .landscapeLeft: previousOrientation = .landscapeLeft
            case .landscapeRight: previousOrientation = .landscapeRight
            case .portraitUpsideDown: previousOrientation = .portraitUpsideDown
            default: previousOrientation = .portrait
            }
            CameraAppDelegate.orient(to: .landscape, supported: .landscape)
        }
        .onDisappear {
            removeExports()
            CameraAppDelegate.orient(to: previousOrientation, supported: .all)
        }
    }

    private var songTitle: String {
        //result.map { $0.title ?? "Untitled song" } ?? "Reading score…"
        result.map { $0.title ?? "Untitled song" } ?? ""
    }

    private var readingStatus: String {
        if preparingDisplay { return "Preparing the score for display…" }
        switch model.scoreStage {
        case .preparingImage: return "Preparing the page…"
        case .detectingSymbols: return "Finding notes and staves…"
        case .readingMusic: return "Reading the music…"
        case .recognizingLyrics: return "Reading the lyrics…"
        case .arrangingScore: return "Arranging the voices…"
        case nil: return "Loading the score reader…"
        }
    }

    /// A compact header leaves more screen height for the complete system.
    private var header: some View {
        HStack(spacing: 12) {
            Button { dismiss() } label: { Image(systemName: "chevron.left") }
                .accessibilityLabel("Back")
                .accessibilityIdentifier("backToScan")
                .frame(width: 32, height: 32)
            Text(songTitle)
                .font(.custom("Optima-Regular", size: 24, relativeTo: .headline))
                .lineLimit(1).minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("songTitle")
            if result != nil {
                HStack(spacing: 8) {
                    if let exportURL {
                        ShareLink(item: exportURL) { Label("MusicXML", systemImage: "square.and.arrow.up") }
                            .accessibilityIdentifier("shareSacredHarp")
                    }
                    if let reportURL {
                        ShareLink(item: reportURL) { Label("Analysis", systemImage: "doc.text") }
                    }
                    Button { showsDetails = true } label: { Label("Score details", systemImage: "info.circle") }
                        .popover(isPresented: $showsDetails) { details.padding().presentationCompactAdaptation(.popover) }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
            }
        }
        .font(.system(size: 18))
        .padding(.horizontal, 10)
        .frame(height: 44)
        .background(.background)
    }

    @MainActor private func createScore() async {
        preparingDisplay = false
        do {
            let result = try await model.sacredHarpScore()
            try Task.checkCancellation()
            preparingDisplay = true
            let (parsed, lyricIssue) = try await Task.detached(priority: .userInitiated) {
                var parsed = try MusicXMLParser.parse(Data(result.musicXML.utf8))
                SacredHarpLyrics.applyFont(to: &parsed)
                var lyricIssue = false
                do { try SacredHarpLyrics.applyExtensions(to: &parsed, musicXML: result.musicXML) }
                catch { lyricIssue = true }
                parsed.parts.mapValues { part in
                    var part = part
                    part.trackName = ""
                    part.instrument.longName = ""
                    part.instrument.shortName = ""
                    return part
                }
                return (parsed, lyricIssue)
            }.value
            try Task.checkCancellation()
            lyricRenderingIssue = lyricIssue
            removeExports()
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("sacred-harp-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let xml = directory.appendingPathComponent("Sacred-Harp.shapes.musicxml")
            let report = directory.appendingPathComponent("Sacred-Harp.analysis.json")
            try result.musicXML.write(to: xml, atomically: true, encoding: .utf8)
            try result.arrangementReport.write(to: report, atomically: true, encoding: .utf8)
            self.result = result
            score = parsed
            exportURL = xml
            reportURL = report
        } catch is CancellationError {
            // Navigating back cancels the pending page result.
        } catch {
            self.error = error.localizedDescription
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Four-shape OMR draft").font(.headline)
            Text("Review notes, lyrics, rhythm, and voice separation.")
            if let result {
                Text(String(format: "%d staves · %d systems · %.1f s · on device", result.staves, result.systems, result.elapsedSeconds))
                Text("\(result.lyricSyllables) lyric syllables · \(result.lyricsNeedingReview) need review in Analysis")
                    .accessibilityIdentifier("sacredHarpLyrics")
                if let issue = result.lyricRecognitionIssue { Text("Lyrics could not be recognized: \(issue)") }
                if lyricRenderingIssue {
                    Text("Some lyric extenders could not be displayed. Review them in the MusicXML export.")
                        .accessibilityIdentifier("sacredHarpLyricExtendersWarning")
                }
            }
            Button("Done") { showsDetails = false }
                .accessibilityIdentifier("dismissScoreDetails")
        }
        .font(.caption)
        .frame(maxWidth: 320, alignment: .leading)
    }

    private func removeExports() {
        if let exportURL { try? FileManager.default.removeItem(at: exportURL.deletingLastPathComponent()) }
        exportURL = nil
        reportURL = nil
    }
}

/// Each viewport contains one complete four-staff system, including its lyrics.
private struct SacredHarpSystems: View {
    let score: Score
    let result: SacredHarpScan
    @State private var document: LayoutDocument?
    @State private var visibleSystem: Int? = 0

    private var options: ScoreViewOptions {
        var options = ScoreViewOptions()
        options.includeTitleFrame = false
        options.breakIndicatorVisibility = .none
        options.breakPolicy = .ignoreAll
        return options
    }

    var body: some View {
        GeometryReader { geometry in
            if let document {
                ScrollView(.vertical) {
                    LazyVStack(spacing: 0) {
                        ForEach(document.systems.indices, id: \.self) { index in
                            let system = document.systems[index]
                            let page = document.subdocument(systems: index..<(index + 1), yOffset: -system.origin.y)
                            let scale = min((geometry.size.width - 24) / max(1, page.size.width),
                                            (geometry.size.height - 20) / max(1, page.size.height))
                            ScoreView(document: page, score: score, options: options)
                                .frame(width: page.size.width, height: page.size.height)
                                .scaleEffect(max(0.01, scale))
                                .frame(width: geometry.size.width, height: geometry.size.height)
                                .clipped()
                                .id(index)
                                .accessibilityIdentifier("sacredHarpSystem\(index)")
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.viewAligned(limitBehavior: .alwaysByOne))
                .scrollPosition(id: $visibleSystem)
                .accessibilityIdentifier("sacredHarpScore")
                .overlay(alignment: .bottomTrailing) {
                    Text("\((visibleSystem ?? 0) + 1) of \(document.systems.count)")
                        .font(.caption2.monospacedDigit()).padding(.horizontal, 8).padding(.vertical, 4)
                        .background(.ultraThinMaterial, in: Capsule()).padding(4)
                        .accessibilityIdentifier("sacredHarpSummary")
                        .accessibilityLabel("\((visibleSystem ?? 0) + 1) of \(document.systems.count). \(result.staves) scanned staves, \(result.systems) scanned systems. On device.")
                        .accessibilityValue("\(document.systems.dropFirst(max(0, visibleSystem ?? 0)).first?.measures.count ?? 0) measures")
                }
            } else {
                ProgressView("Laying out systems…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Color.clear.frame(width: 0, height: 0)
                .task(id: geometry.size) {
                    guard geometry.size.width > 24, geometry.size.height > 20 else { return }
                    _ = SheetMusicLayoutApple.install
                    document = fitSystems(to: geometry.size)
                }
        }
        .clipped()
        .background(.white)
        .environment(\.colorScheme, .light)
    }

    /// Wrapping at screen width before scaling to four-staff height wastes the
    /// sides of the screen. Reflow at the width available at that display scale.
    private func fitSystems(to size: CGSize) -> LayoutDocument {
        let usableWidth = size.width - 24, usableHeight = size.height - 20
        var width = usableWidth
        var fitted = LayoutEngine.layout(score: score, options: options, availableWidth: width)
        for _ in 0..<3 {
            let tallest = fitted.systems.map(\.size.height).max() ?? 1
            let scale = min(usableWidth / max(1, fitted.size.width), usableHeight / max(1, tallest))
            guard fitted.size.width * scale < usableWidth * 0.98 else { break }
            let expandedWidth = usableWidth / max(0.1, scale)
            guard expandedWidth > width + 1 else { break }
            width = expandedWidth
            fitted = LayoutEngine.layout(score: score, options: options, availableWidth: width)
        }
        return fitted
    }
}
