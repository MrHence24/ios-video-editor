import UIKit
import AVFoundation
import CoreVideo

enum StillMovie {
    static func make(_ image: UIImage) async throws -> Clip {
        let url = try ProjectDisk.folder().appendingPathComponent(UUID().uuidString + ".mov")
        var success = false
        defer { if !success { try? FileManager.default.removeItem(at: url) } }
        let ratio = image.size.width / max(1, image.size.height)
        let width = max(2, Int(min(1920, 1920 * ratio)) / 2 * 2)
        let height = max(2, Int(min(1920, 1920 / ratio)) / 2 * 2)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 2_000_000]
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ])
        guard writer.canAdd(input) else { throw EditorError.exportFailed }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? EditorError.exportFailed }
        writer.startSession(atSourceTime: .zero)
        guard let pool = adaptor.pixelBufferPool else { writer.cancelWriting(); throw EditorError.exportFailed }
        var buffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else { writer.cancelWriting(); throw EditorError.exportFailed }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let normalized = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { ctx in
            UIColor.black.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            image.draw(in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        CVPixelBufferLockBaseAddress(buffer, [])
        let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue)
        if let cg = normalized.cgImage { context?.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height)) }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        guard context != nil else { writer.cancelWriting(); throw EditorError.exportFailed }
        do {
            for frame in 0..<30 {
                var waits = 0
                while !input.isReadyForMoreMediaData {
                    guard writer.status == .writing, waits < 500 else { throw writer.error ?? EditorError.exportFailed }
                    try await Task.sleep(nanoseconds: 10_000_000)
                    waits += 1
                }
                guard adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(frame), timescale: 30)) else { throw writer.error ?? EditorError.exportFailed }
            }
            writer.endSession(atSourceTime: CMTime(seconds: 1, preferredTimescale: 600))
            input.markAsFinished()
            await writer.finishWriting()
            guard writer.status == .completed else { throw writer.error ?? EditorError.exportFailed }
            let duration = try await AVURLAsset(url: url).load(.duration).seconds
            guard duration.isFinite, duration > 0.05 else { throw EditorError.invalidMedia }
            success = true
            return Clip(file: url.lastPathComponent, duration: duration, end: duration, speed: duration / 3, muted: true, still: true)
        } catch { writer.cancelWriting(); throw error }
    }
}
