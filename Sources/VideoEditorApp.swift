import SwiftUI
import UIKit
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
    @State private var showAudio = false
    @State private var audioPicker = false
    @State private var recorder: AVAudioRecorder?
    @State private var recordingURL: URL?
    @State private var picks: [PhotosPickerItem] = []
    @State private var project = EditingProject()
    @State private var library: ProjectLibrary?
    @State private var projectName = ""
    @State private var showProjects = false
    @State private var confirmDelete = false
    @State private var undo: [EditingProject] = []
    @State private var redo: [EditingProject] = []
    @State private var selected: UUID?
    @State private var splitFraction = 0.5
    @State private var player = AVPlayer()
    @State private var busy = false
    @State private var ready = false
    @State private var status = "Choose videos"
    var index: Int? { project.clips.firstIndex { $0.id == selected } }
    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                Button(library?.entries.first(where: { $0.id == library?.active })?.name ?? "Projects") { showProjects = true }
                VideoPlayer(player: player).frame(height: 220)
                HStack {
                    PhotosPicker("Add media", selection: $picks, maxSelectionCount: 20, matching: .any(of: [.videos, .images]))
                    Spacer()
                    Button("Preview") { Task { await preview() } }.disabled(project.clips.isEmpty)
                    Button("Export") { Task { await export() } }.buttonStyle(.borderedProminent).disabled(project.clips.isEmpty)
                }
                Button("Audio tracks") { showAudio = true }
                Picker("Format", selection: Binding(get: { project.portrait ?? false }, set: { value in change { $0.portrait = value } })) {
                    Text("16:9").tag(false)
                    Text("9:16").tag(true)
                }.pickerStyle(.segmented)
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(Array(project.clips.enumerated()), id: \.element.id) { i, clip in
                            Button { selected = clip.id; splitFraction = 0.5 } label: {
                                VStack { ClipThumbnail(clip: clip).frame(height: 28); Text("Clip \(i + 1)"); Text(String(format: "%.1fs", clip.length)).font(.caption) }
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
                            if c.still != true {
                                Text("Clip volume")
                                Slider(value: Binding(get: { c.volume ?? 1 }, set: { v in editClip(c.id) { $0.volume = v } }), in: 0...1)
                                Text("Clip fade in / out")
                                Slider(value: Binding(get: { c.fadeIn ?? 0 }, set: { v in editClip(c.id) { $0.fadeIn = v } }), in: 0...5)
                                Slider(value: Binding(get: { c.fadeOut ?? 0 }, set: { v in editClip(c.id) { $0.fadeOut = v } }), in: 0...5)
                                Button("Extract clip audio") { Task { await extractAudio(c) } }
                            }
                            HStack {
                                Button("Rotate 90°") { editClip(c.id) { $0.rotation = (($0.rotation ?? 0) + 1) % 4 } }
                                Button("Flip") { editClip(c.id) { $0.flipped = !($0.flipped ?? false) } }
                            }.buttonStyle(.bordered)
                            Text("Zoom / crop")
                            Slider(value: Binding(get: { c.zoom ?? 1 }, set: { v in editClip(c.id) { $0.zoom = v } }), in: 1...3)
                            Text("Crop position")
                            Slider(value: Binding(get: { c.panX ?? 0 }, set: { v in editClip(c.id) { $0.panX = v } }), in: -1...1)
                            Slider(value: Binding(get: { c.panY ?? 0 }, set: { v in editClip(c.id) { $0.panY = v } }), in: -1...1)
                            if c.still == true {
                                Text("Still duration: \(c.length, specifier: "%.1f")s")
                                Slider(value: Binding(get: { c.length }, set: { v in editClip(c.id) { $0.speed = ($0.end - $0.start) / v } }), in: 0.5...15)
                            } else {
                                Button("Freeze selected frame") { Task { await freeze(c) } }
                            }
                            Text("Split at \(c.start + (c.end - c.start) * splitFraction, specifier: "%.2f")s")
                            Slider(value: $splitFraction, in: 0...1)
                            HStack {
                                Button("Split") { split(c.id) }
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
                .task { if !ready { do { let loaded = try ProjectDisk.library(); library = loaded; project = loaded.entries.first(where: { $0.id == loaded.active })?.project ?? EditingProject(); ready = true; status = "Project restored"; try ProjectDisk.clean(keeping: loaded.entries.flatMap { $0.project.mediaNames }) } catch { status = "Project recovery failed: " + error.localizedDescription } } }
                .sheet(isPresented: $showAudio) {
                    NavigationStack {
                        List {
                            Section("Add audio") {
                                Button("Import music or audio") { audioPicker = true }.disabled(recorder != nil || busy)
                                Button(recorder == nil ? "Record voiceover" : "Stop and save voiceover") { Task { await toggleRecording() } }.disabled(busy)
                                Text(status).font(.caption)
                            }
                            ForEach(project.audio ?? []) { layer in
                                Section(layer.name) {
                                    Text("Start: \(layer.offset, specifier: "%.1f")s")
                                    Slider(value: Binding(get: { layer.offset }, set: { v in editAudio(layer.id) { $0.offset = v } }), in: 0...max(0.1, project.clips.reduce(0) { $0 + $1.length }))
                                    Text("Volume: \(Int(layer.volume * 100))%")
                                    Slider(value: Binding(get: { layer.volume }, set: { v in editAudio(layer.id) { $0.volume = v } }), in: 0...1)
                                    Toggle("Mute", isOn: Binding(get: { layer.muted }, set: { v in editAudio(layer.id) { $0.muted = v } }))
                                    Text("Fade in: \(layer.fadeIn, specifier: "%.1f")s")
                                    Slider(value: Binding(get: { layer.fadeIn }, set: { v in editAudio(layer.id) { $0.fadeIn = v } }), in: 0...5)
                                    Text("Fade out: \(layer.fadeOut, specifier: "%.1f")s")
                                    Slider(value: Binding(get: { layer.fadeOut }, set: { v in editAudio(layer.id) { $0.fadeOut = v } }), in: 0...5)
                                    Button("Remove audio", role: .destructive) { change { $0.audio?.removeAll { $0.id == layer.id } } }.disabled(recorder != nil || busy)
                                }.disabled(recorder != nil || busy)
                            }
                        }.navigationTitle("Audio tracks")
                        .toolbar { Button("Done") { showAudio = false }.disabled(recorder != nil || busy) }
                        .interactiveDismissDisabled(recorder != nil || busy)
                        .fileImporter(isPresented: $audioPicker, allowedContentTypes: [.audio]) { result in
                            switch result {
                            case .success(let url): Task { await importAudio(url) }
                            case .failure(let error): status = error.localizedDescription
                            }
                        }
                    }
                }
                .sheet(isPresented: $showProjects) {
                    NavigationStack {
                        List {
                            Section("Saved projects") {
                                ForEach(library?.entries ?? []) { entry in
                                    Button(entry.name) { switchProject(entry.id); showProjects = false }
                                }
                            }
                            Section("Manage") {
                                TextField("Project name", text: $projectName)
                                Button("New project") { newProject(); showProjects = false }.disabled(projectName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                Button("Rename current") { renameProject() }.disabled(projectName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                Button("Delete current", role: .destructive) { confirmDelete = true }.disabled((library?.entries.count ?? 0) < 2)
                            }
                        }.navigationTitle("Projects")
                        .toolbar { Button("Done") { showProjects = false } }
                        .confirmationDialog("Delete current project?", isPresented: $confirmDelete, titleVisibility: .visible) {
                            Button("Delete project", role: .destructive) { deleteProject(); showProjects = false }
                        }
                    }
                }
                .onChange(of: picks) { _, items in if !items.isEmpty { Task { await importMovies(items) } } }
        }
    }
    @MainActor private func persist() {
        player.pause()
        player.replaceCurrentItem(with: nil)
        do {
            guard var next = library, let i = next.entries.firstIndex(where: { $0.id == next.active }) else { throw EditorError.invalidMedia }
            next.entries[i].project = project
            try ProjectDisk.saveLibrary(next)
            library = next
            try ProjectDisk.clean(keeping: next.entries.flatMap { $0.project.mediaNames } + undo.flatMap(\.mediaNames) + redo.flatMap(\.mediaNames))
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
            let midpoint = right.start + (right.end - right.start) * splitFraction
            guard midpoint - right.start >= 0.05, right.end - midpoint >= 0.05 else { return }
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
                if !item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
                    guard let data = try await item.loadTransferable(type: Data.self), let image = UIImage(data: data) else { throw EditorError.invalidMedia }
                    imported.append(try await StillMovie.make(image))
                    continue
                }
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
    @MainActor private func freeze(_ clip: Clip) async {
        busy = true; defer { busy = false }
        do {
            let asset = AVURLAsset(url: try ProjectDisk.folder().appendingPathComponent(clip.file))
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 1920, height: 1920)
            let time = min(clip.end - 0.04, clip.start + (clip.end - clip.start) * splitFraction)
            let image = try await generator.image(at: CMTime(seconds: max(clip.start, time), preferredTimescale: 600))
            var still = try await StillMovie.make(UIImage(cgImage: image.image))
            still.rotation = clip.rotation; still.flipped = clip.flipped; still.zoom = clip.zoom; still.panX = clip.panX; still.panY = clip.panY
            change { p in if let i = p.clips.firstIndex(where: { $0.id == clip.id }) { p.clips.insert(still, at: i + 1) } }
            selected = still.id
        } catch { status = error.localizedDescription }
    }
    @MainActor private func switchProject(_ id: UUID) {
        guard var next = library, let entry = next.entries.first(where: { $0.id == id }) else { return }
        next.active = id
        adopt(next, entry.project)
    }
    @MainActor private func newProject() {
        guard var next = library else { return }
        let entry = NamedProject(name: projectName.trimmingCharacters(in: .whitespacesAndNewlines), project: EditingProject())
        next.entries.append(entry); next.active = entry.id
        adopt(next, entry.project)
    }
    @MainActor private func renameProject() {
        guard var next = library, let i = next.entries.firstIndex(where: { $0.id == next.active }) else { return }
        next.entries[i].name = projectName.trimmingCharacters(in: .whitespacesAndNewlines)
        do { try ProjectDisk.saveLibrary(next); library = next; projectName = "" }
        catch { status = error.localizedDescription }
    }
    @MainActor private func deleteProject() {
        guard var next = library, next.entries.count > 1 else { return }
        let old = next.active
        next.entries.removeAll { $0.id == old }
        guard let entry = next.entries.first else { return }
        next.active = entry.id
        adopt(next, entry.project)
    }
    @MainActor private func adopt(_ next: ProjectLibrary, _ value: EditingProject) {
        do {
            try ProjectDisk.saveLibrary(next)
            player.pause(); player.replaceCurrentItem(with: nil)
            library = next; project = value
            undo = []; redo = []; selected = nil; projectName = ""
            try ProjectDisk.clean(keeping: next.entries.flatMap { $0.project.mediaNames })
            status = "Project opened"
        } catch { status = error.localizedDescription }
    }
    private func editAudio(_ id: UUID, _ action: (inout AudioLayer) -> Void) {
        change { p in
            guard var layers = p.audio, let i = layers.firstIndex(where: { $0.id == id }) else { return }
            action(&layers[i]); p.audio = layers
        }
    }
    private func addAudio(_ layer: AudioLayer) {
        change { p in var layers = p.audio ?? []; layers.append(layer); p.audio = layers }
    }
    @MainActor private func importAudio(_ source: URL) async {
        busy = true; defer { busy = false }
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        var copied: URL?
        do {
            let target = try ProjectDisk.folder().appendingPathComponent(UUID().uuidString).appendingPathExtension(source.pathExtension.isEmpty ? "m4a" : source.pathExtension)
            try FileManager.default.copyItem(at: source, to: target)
            copied = target
            let asset = AVURLAsset(url: target)
            guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw EditorError.invalidMedia }
            let range = try await track.load(.timeRange)
            guard range.duration.seconds.isFinite, range.duration.seconds > 0 else { throw EditorError.invalidMedia }
            addAudio(AudioLayer(file: target.lastPathComponent, name: source.lastPathComponent, sourceStart: range.start.seconds, sourceDuration: range.duration.seconds))
            copied = nil
        } catch { if let copied { try? FileManager.default.removeItem(at: copied) }; status = error.localizedDescription }
    }
    @MainActor private func extractAudio(_ clip: Clip) async {
        busy = true; defer { busy = false }
        do {
            let asset = AVURLAsset(url: try ProjectDisk.folder().appendingPathComponent(clip.file))
            guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw EditorError.invalidMedia }
            let available = try await track.load(.timeRange)
            let range = CMTimeRangeGetIntersection(available, otherRange: CMTimeRange(start: CMTime(seconds: clip.start, preferredTimescale: 600), end: CMTime(seconds: clip.end, preferredTimescale: 600)))
            guard range.duration.seconds.isFinite, range.duration.seconds > 0 else { throw EditorError.invalidMedia }
            let offset = project.clips.prefix(while: { $0.id != clip.id }).reduce(0) { $0 + $1.length } + (range.start.seconds - clip.start) / clip.speed
            let layer = AudioLayer(file: clip.file, name: "Extracted audio", sourceStart: range.start.seconds, sourceDuration: range.duration.seconds, offset: offset, volume: clip.volume ?? 1, fadeIn: clip.fadeIn ?? 0, fadeOut: clip.fadeOut ?? 0, speed: clip.speed)
            change { p in
                var layers = p.audio ?? []; layers.append(layer); p.audio = layers
                if let i = p.clips.firstIndex(where: { $0.id == clip.id }) { p.clips[i].muted = true }
            }
            showAudio = true
        } catch { status = error.localizedDescription }
    }
    @MainActor private func toggleRecording() async {
        if let recorder {
            recorder.stop()
            self.recorder = nil
            try? AVAudioSession.sharedInstance().setActive(false)
            if let url = recordingURL {
                recordingURL = nil
                busy = true; defer { busy = false }
                do {
                    let duration = try await AVURLAsset(url: url).load(.duration).seconds
                    guard duration.isFinite, duration > 0.05 else { throw EditorError.invalidMedia }
                    addAudio(AudioLayer(file: url.lastPathComponent, name: "Voiceover", sourceDuration: duration))
                } catch { try? FileManager.default.removeItem(at: url); status = error.localizedDescription }
            }
            return
        }
        busy = true; defer { busy = false }
        guard await AVAudioApplication.requestRecordPermission() else { status = "Microphone permission denied"; return }
        do {
            player.pause()
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try session.setActive(true)
            let url = try ProjectDisk.folder().appendingPathComponent(UUID().uuidString + ".m4a")
            recordingURL = url
            let r = try AVAudioRecorder(url: url, settings: [AVFormatIDKey: Int(kAudioFormatMPEG4AAC), AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96000])
            guard r.record() else { throw EditorError.exportFailed }
            recorder = r
            status = "Recording voiceover"
        } catch {
            if let url = recordingURL { try? FileManager.default.removeItem(at: url) }
            recordingURL = nil
            try? AVAudioSession.sharedInstance().setActive(false)
            status = error.localizedDescription
        }
    }
    @MainActor private func preview() async {
        busy = true; defer { busy = false }
        do {
            let result = try await TimelineEngine.build(project.clips, portrait: project.portrait ?? false, layers: project.audio ?? [])
            let item = AVPlayerItem(asset: result.composition)
            item.videoComposition = result.video
            item.audioMix = result.audio
            player.replaceCurrentItem(with: item)
            player.play()
            status = "Preview"
        } catch { status = error.localizedDescription }
    }
    @MainActor private func export() async {
        busy = true; defer { busy = false }
        player.pause()
        do { try await TimelineEngine.export(project.clips, portrait: project.portrait ?? false); status = "Saved to Photos" }
        catch { status = error.localizedDescription }
    }
}

struct ClipThumbnail: View {
    let clip: Clip
    @State private var thumbnail: UIImage?
    var body: some View {
        Group {
            if let thumbnail { Image(uiImage: thumbnail).resizable().scaledToFit() }
            else { Image(systemName: "film") }
        }.task(id: "\(clip.file)-\(clip.start)") {
            thumbnail = nil
            guard let folder = try? ProjectDisk.folder() else { return }
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: folder.appendingPathComponent(clip.file)))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 160, height: 90)
            if let image = try? await generator.image(at: CMTime(seconds: clip.start, preferredTimescale: 600)), !Task.isCancelled {
                thumbnail = UIImage(cgImage: image.image)
            }
        }
    }
}
