import Foundation
import AVFoundation
import Photos

enum EditorError: LocalizedError {
    case invalidMedia, invalidRange, exportFailed, permissionDenied
    var errorDescription: String? {
        switch self {
        case .invalidMedia: return "Unable to open video."
        case .invalidRange: return "Choose a valid trim range."
        case .exportFailed: return "Video export failed."
        case .permissionDenied: return "Allow Photos access to save your video."
        }
    }
}

enum MovieExporter {
    static func range(start: Double, end: Double, duration: Double) throws -> CMTimeRange {
        guard start.isFinite, end.isFinite, duration.isFinite, start >= 0, end <= duration, end - start >= 0.05 else { throw EditorError.invalidRange }
        return CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600), end: CMTime(seconds: end, preferredTimescale: 600))
    }
    static func save(url: URL, start: Double, end: Double) async throws {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        let trim = try range(start: start, end: end, duration: duration)
        let authorization = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard authorization == .authorized || authorization == .limited else { throw EditorError.permissionDenied }
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPreset1920x1080) else { throw EditorError.exportFailed }
        let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: output) }
        session.outputURL = output
        session.outputFileType = .mp4
        session.timeRange = trim
        session.shouldOptimizeForNetworkUse = true
        await session.export()
        guard session.status == .completed else { throw session.error ?? EditorError.exportFailed }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: output)
        }
    }
}
