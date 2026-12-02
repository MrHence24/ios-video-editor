import SwiftUI
import PhotosUI
import AVKit
import CoreTransferable
import UniformTypeIdentifiers

struct ImportedMovie: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { SentTransferredFile($0.url) } importing: { received in
            let url = try ProjectDisk.folder().appendingPathComponent(UUID().uuidString + ".mov")
            try FileManager.default.copyItem(at: received.file, to: url)
            return Self(url: url)
        }
    }
}
@main struct VideoEditorApp: App {
    var body: some Scene { WindowGroup { EditorView() } }
}
struct EditorView: View {
    @State private var picks: [PhotosPickerItem] = []
    @State private var project = EditingProject()
    @State private var undo: [EditingProject] = []
    @State private var redo: [EditingProject] = []
    @State private var selected: UUID?
    @State private var player = AVPlayer()
    @State private var busy = false
    @State private var ready = false
    @State private var status = "Choose videos"
    var index: Int? { project.clips.firstIndex { $0.id == selected } }
    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                VideoPlayer(player: player).frame(height: 220)
                HStack {
                    PhotosPicker("Add videos", selection: $picks, maxSelectionCount: 20, matching: .videos)
                    Spacer()
                    Button("Preview") { Task { await preview() } }.disabled(project.clips.isEmpty)
                    Button("Export") { Task { await export() } }.buttonStyle(.borderedProminent).disabled(project.clips.isEmpty)
                }
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(Array(project.clips.enumerated()), id: \.element.id) { i, clip in
                            Button { selected = clip.id } label: {
                                VStack { Image(systemName: "film"); Text("Clip \(i + 1)"); Text(String(format: "%.1fs", clip.length)).font(.caption) }
                                    .frame(width: max(75, min(160, clip.length * 12)), height: 64)
                                    .background(selected == clip.id ? Color.accentColor.opacity(0.35) : Color.secondary.opacity(0.15))
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                            }.buttonStyle(.plain)
                        }
                    }
                }
                ScrollView {
                    if let i = index {
                        let c = project.clips[i]
                        VStack(alignment: .leading) {
                            Text(String(format: "Trim: %.2f – %.2f s", c.start, c.end))
                            Slider(value: Binding(get: { c.start }, set: { v in editClip(c.id) { $0.start = min(v, $0.end - 0.05) } }), in: 0...max(c.duration, 0.05))
                            Slider(value: Binding(get: { c.end }, set: { v in editClip(c.id) { $0.end = max(v, $0.start + 0.05) } }), in: 0...max(c.duration, 0.05))
                            Picker("Speed", selection: Binding(get: { c.speed }, set: { v in editClip(c.id) { $0.speed = v } })) {
                                ForEach([0.5, 1.0, 1.5, 2.0], id: \.self) { Text("\($0, specifier: "%.1f")×").tag($0) }
                            }.pickerStyle(.segmented)
                            Toggle("Mute clip", isOn: Binding(get: { c.muted }, set: { v in editClip(c.id) { $0.muted = v } }))
                            HStack {
                                Button("Split midpoint") { split(c.id) }
                                Button("Duplicate") { duplicate(c.id) }
                                Button("Delete", role: .destructive) { change { $0.clips.removeAll { $0.id == c.id } }; selected = nil }
                            }.buttonStyle(.bordered)
                        }.padding(.vertical, 8)
                    }
                    List {
                        ForEach(project.clips) { c in
                            Text("Clip \((project.clips.firstIndex(of: c) ?? 0) + 1) — \(c.length, specifier: "%.1f")s")
                                .onTapGesture { selected = c.id }
                        }.onMove { offsets, destination in change { $0.clips.move(fromOffsets: offsets, toOffset: destination) } }
                    }.environment(\.editMode, .constant(.active)).frame(height: min(240, CGFloat(max(1, project.clips.count)) * 48 + 40))
                }
                HStack {
                    Button("Undo") { if let previous = undo.popLast() { redo.append(project); project = previous; persist() } }.disabled(undo.isEmpty)
                    Button("Redo") { if let next = redo.popLast() { undo.append(project); project = next; persist() } }.disabled(redo.isEmpty)
                    Spacer()
                    if busy { ProgressView() }
                    Text(status).font(.caption)
                }
            }.padding().disabled(busy || !ready).navigationTitle("Video Editor")
                .task { if !ready { do { project = try ProjectDisk.load(); ready = true; status = "Project restored"; try ProjectDisk.clean(keeping: project.clips) } catch { status = error.localizedDescription; ready = true } } }
                .onChange(of: picks) { _, items in if !items.isEmpty { Task { await importMovies(items) } } }
        }
    }
    @MainActor private func persist() {
        player.pause()
        player.replaceCurrentItem(with: nil)
        do {
            try ProjectDisk.save(project)
            try ProjectDisk.clean(keeping: project.clips + undo.flatMap(\.clips) + redo.flatMap(\.clips))
            status = "Saved • Preview to play"
        } catch { status = error.localizedDescription }
    }
    private func change(_ action: (inout EditingProject) -> Void) {
        var next = project
        action(&next)
        guard next != project else { return }
        undo.append(project)
        if undo.count > 60 { undo.removeFirst() }
        redo.removeAll()
        project = next
        persist()
    }
    private func editClip(_ id: UUID, _ action: (inout Clip) -> Void) {
        change { p in if let i = p.clips.firstIndex(where: { $0.id == id }) { action(&p.clips[i]) } }
    }
    private func split(_ id: UUID) {
        change { p in
            guard let i = p.clips.firstIndex(where: { $0.id == id }), p.clips[i].end - p.clips[i].start >= 0.1 else { return }
            var right = p.clips[i]
            right.id = UUID()
            let midpoint = (right.start + right.end) / 2
            right.start = midpoint
            p.clips[i].end = midpoint
            p.clips.insert(right, at: i + 1)
        }
    }
    private func duplicate(_ id: UUID) {
        change { p in
            guard let i = p.clips.firstIndex(where: { $0.id == id }) else { return }
            var copy = p.clips[i]; copy.id = UUID()
            p.clips.insert(copy, at: i + 1)
        }
    }
    @MainActor private func importMovies(_ items: [PhotosPickerItem]) async {
        busy = true
        defer { picks = []; busy = false }
        var imported: [Clip] = []
        var failures = 0
        for item in items {
            do {
                guard let movie = try await item.loadTransferable(type: ImportedMovie.self) else { throw EditorError.invalidMedia }
                do {
                    let duration = try await AVURLAsset(url: movie.url).load(.duration).seconds
                    guard duration.isFinite, duration >= 0.05 else { throw EditorError.invalidMedia }
                    imported.append(Clip(file: movie.url.lastPathComponent, duration: duration, end: duration))
                } catch { try? FileManager.default.removeItem(at: movie.url); throw error }
            } catch { failures += 1 }
        }
        if !imported.isEmpty { change { $0.clips.append(contentsOf: imported) }; selected = imported.first?.id }
        if failures > 0 { status = "\(failures) imports failed" }
    }
    @MainActor private func preview() async {
        busy = true; defer { busy = false }
        do {
            let result = try await TimelineEngine.build(project.clips)
            let item = AVPlayerItem(asset: result.composition)
            item.videoComposition = result.video
            player.replaceCurrentItem(with: item)
            player.play()
            status = "Preview"
        } catch { status = error.localizedDescription }
    }
    @MainActor private func export() async {
        busy = true; defer { busy = false }
        player.pause()
        do { try await TimelineEngine.export(project.clips); status = "Saved to Photos" }
        catch { status = error.localizedDescription }
    }
}
