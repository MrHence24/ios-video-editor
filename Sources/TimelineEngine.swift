import AVFoundation
import Photos
import Foundation

struct TimelineResult {
    let composition: AVMutableComposition
    let video: AVMutableVideoComposition
    let audio: AVMutableAudioMix
}
enum TimelineEngine {
    static func build(_ clips: [Clip], portrait: Bool = false, layers: [AudioLayer] = []) async throws -> TimelineResult {
        let composition = AVMutableComposition()
        guard let videoTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw EditorError.exportFailed }
        let canvas = portrait ? CGSize(width: 1080, height: 1920) : CGSize(width: 1920, height: 1080)
        var cursor = CMTime.zero
        var instructions: [AVVideoCompositionInstructionProtocol] = []
        var mixInputs: [AVAudioMixInputParameters] = []
        for clip in clips {
            let asset = AVURLAsset(url: try ProjectDisk.folder().appendingPathComponent(clip.file))
            guard let source = try await asset.loadTracks(withMediaType: .video).first else { throw EditorError.invalidMedia }
            let range = try MovieExporter.range(start: clip.start, end: clip.end, duration: try await asset.load(.duration).seconds)
            let length = CMTime(seconds: clip.length, preferredTimescale: 600)
            try videoTrack.insertTimeRange(range, of: source, at: cursor)
            videoTrack.scaleTimeRange(CMTimeRange(start: cursor, duration: range.duration), toDuration: length)
            if !clip.muted, let audio = try await asset.loadTracks(withMediaType: .audio).first {
                let available = try await audio.load(.timeRange)
                let intersection = CMTimeRangeGetIntersection(range, otherRange: available)
                if intersection.duration > .zero, let audioTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                    let offset = CMTimeSubtract(intersection.start, range.start)
                    let insertion = CMTimeAdd(cursor, CMTimeMultiplyByFloat64(offset, multiplier: 1 / clip.speed))
                    try audioTrack.insertTimeRange(intersection, of: audio, at: insertion)
                    let played = CMTimeMultiplyByFloat64(intersection.duration, multiplier: 1 / clip.speed)
                    audioTrack.scaleTimeRange(CMTimeRange(start: insertion, duration: intersection.duration), toDuration: played)
                    mixInputs.append(parameters(track: audioTrack, start: insertion, duration: played, volume: clip.volume ?? 1, fadeIn: clip.fadeIn ?? 0, fadeOut: clip.fadeOut ?? 0))
                }
            }
            let size = try await source.load(.naturalSize)
            var transform = try await source.load(.preferredTransform)
            transform = transform.concatenating(CGAffineTransform(rotationAngle: CGFloat(clip.rotation ?? 0) * .pi / 2))
            if clip.flipped == true { transform = transform.concatenating(CGAffineTransform(scaleX: -1, y: 1)) }
            let bounds = CGRect(origin: .zero, size: size).applying(transform).standardized
            let scale = min(canvas.width / bounds.width, canvas.height / bounds.height) * CGFloat(clip.zoom ?? 1)
            let fitted = transform.concatenating(CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY))
                .concatenating(CGAffineTransform(scaleX: scale, y: scale))
                .concatenating(CGAffineTransform(translationX: (canvas.width - bounds.width * scale) / 2 + CGFloat(clip.panX ?? 0) * max(0, bounds.width * scale - canvas.width) / 2, y: (canvas.height - bounds.height * scale) / 2 + CGFloat(clip.panY ?? 0) * max(0, bounds.height * scale - canvas.height) / 2))
            let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: videoTrack)
            layer.setTransform(fitted, at: cursor)
            let instruction = AVMutableVideoCompositionInstruction()
            instruction.timeRange = CMTimeRange(start: cursor, duration: length)
            instruction.layerInstructions = [layer]
            instructions.append(instruction)
            cursor = CMTimeAdd(cursor, length)
        }
        for layer in layers where !layer.muted {
            guard layer.offset >= 0, layer.offset < cursor.seconds, layer.speed > 0 else { continue }
            let asset = AVURLAsset(url: try ProjectDisk.folder().appendingPathComponent(layer.file))
            guard let source = try await asset.loadTracks(withMediaType: .audio).first else { throw EditorError.invalidMedia }
            let available = try await source.load(.timeRange)
            let desired = CMTimeRange(start: CMTime(seconds: layer.sourceStart, preferredTimescale: 600), duration: CMTime(seconds: min(layer.sourceDuration, (cursor.seconds - layer.offset) * layer.speed), preferredTimescale: 600))
            let range = CMTimeRangeGetIntersection(desired, otherRange: available)
            guard range.duration.seconds.isFinite, range.duration.seconds > 0 else { continue }
            guard let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw EditorError.exportFailed }
            let start = CMTime(seconds: layer.offset, preferredTimescale: 600)
            try track.insertTimeRange(range, of: source, at: start)
            let played = CMTimeMultiplyByFloat64(range.duration, multiplier: 1 / layer.speed)
            track.scaleTimeRange(CMTimeRange(start: start, duration: range.duration), toDuration: played)
            mixInputs.append(parameters(track: track, start: start, duration: played, volume: layer.volume, fadeIn: layer.fadeIn, fadeOut: layer.fadeOut))
        }
        let mix = AVMutableAudioMix()
        mix.inputParameters = mixInputs
        let video = AVMutableVideoComposition()
        video.renderSize = canvas
        video.frameDuration = CMTime(value: 1, timescale: 30)
        video.instructions = instructions
        return TimelineResult(composition: composition, video: video, audio: mix)
    }
    static func parameters(track: AVCompositionTrack, start: CMTime, duration: CMTime, volume: Double, fadeIn: Double, fadeOut: Double) -> AVMutableAudioMixInputParameters {
        let p = AVMutableAudioMixInputParameters(track: track)
        let gain = Float(max(0, min(1, volume)))
        let a = min(max(0, fadeIn), duration.seconds / 2)
        let b = min(max(0, fadeOut), duration.seconds / 2)
        p.setVolume(a > 0 ? 0 : gain, at: start)
        if a > 0 { p.setVolumeRamp(fromStartVolume: 0, toEndVolume: gain, timeRange: CMTimeRange(start: start, duration: CMTime(seconds: a, preferredTimescale: 600))) }
        if b > 0 {
            let d = CMTime(seconds: b, preferredTimescale: 600)
            p.setVolumeRamp(fromStartVolume: gain, toEndVolume: 0, timeRange: CMTimeRange(start: CMTimeSubtract(CMTimeAdd(start, duration), d), duration: d))
        }
        return p
    }
    static func export(_ clips: [Clip], portrait: Bool = false, layers: [AudioLayer] = []) async throws {
        let result = try await build(clips, portrait: portrait, layers: layers)
        let authorization = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard authorization == .authorized || authorization == .limited else { throw EditorError.permissionDenied }
        guard let session = AVAssetExportSession(asset: result.composition, presetName: AVAssetExportPresetHighestQuality) else { throw EditorError.exportFailed }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        session.videoComposition = result.video
        session.audioMix = result.audio
        session.outputURL = url
        session.outputFileType = AVFileType.mp4
        await session.export()
        guard session.status == AVAssetExportSession.Status.completed else { throw session.error ?? EditorError.exportFailed }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
        }
    }
}
