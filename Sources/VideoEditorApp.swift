import SwiftUI
import PhotosUI
import AVKit
import Photos
import CoreTransferable
import UniformTypeIdentifiers

struct ImportedMovie: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
            try FileManager.default.copyItem(at: received.file, to: url)
            return Self(url: url)
        }
    }
}

@main struct VideoEditorApp: App {
    var body: some Scene { WindowGroup { EditorView() } }
}

struct EditorView: View {
    @State private var selection: PhotosPickerItem?
    @State private var movie: URL?
    @State private var player = AVPlayer()
    @State private var duration = 0.0
    @State private var start = 0.0
    @State private var end = 0.0
    @State private var busy = false
    @State private var status = "Choose a video"
    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                PhotosPicker("Import video", selection: $selection, matching: .videos)
                    .disabled(busy)
                VideoPlayer(player: player).frame(height: 300)
                if duration > 0 {
                    Text(String(format: "Start %.2f s • End %.2f s", start, end))
                    Slider(value: $start, in: 0...duration).onChange(of: start) { value in
                        start = min(value, end)
                        player.pause()
                        player.seek(to: CMTime(seconds: start, preferredTimescale: 600))
                    }
                    Slider(value: $end, in: 0...duration).onChange(of: end) { value in
                        end = max(value, start)
                        player.pause()
                        player.seek(to: CMTime(seconds: end, preferredTimescale: 600))
                    }
                    Button("Export 1080p to Photos") { Task { await export() } }
                        .buttonStyle(.borderedProminent)
                        .disabled(busy || end - start < 0.05)
                }
                if busy { ProgressView() }
                Text(status).font(.footnote)
                Spacer()
            }.padding().navigationTitle("Video Editor")
            .task(id: selection) { await load() }
        }
    }
    @MainActor private func load() async {
        guard let selection else { return }
        busy = true
        defer { busy = false }
        do {
            guard let imported = try await selection.loadTransferable(type: ImportedMovie.self) else { throw EditorError.invalidMedia }
            var retained = false
            defer { if !retained { try? FileManager.default.removeItem(at: imported.url) } }
            let seconds = try await AVURLAsset(url: imported.url).load(.duration).seconds
            guard seconds.isFinite, seconds > 0 else { throw EditorError.invalidMedia }
            try Task.checkCancellation()
            player.replaceCurrentItem(with: AVPlayerItem(url: imported.url))
            if let movie { try? FileManager.default.removeItem(at: movie) }
            movie = imported.url
            retained = true
            duration = seconds
            start = 0
            end = seconds
            status = "Ready"
        } catch { status = error.localizedDescription }
    }
    @MainActor private func export() async {
        guard let movie else { return }
        busy = true
        defer { busy = false }
        player.pause()
        do {
            try await MovieExporter.save(url: movie, start: start, end: end)
            status = "Saved to Photos"
        } catch { status = error.localizedDescription }
    }
}
