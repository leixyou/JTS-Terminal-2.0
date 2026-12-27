#if ENABLE_RDP_2
import AppKit
import CoreImage
import CoreVideo
import ImageIO
import VideoToolbox
import UniformTypeIdentifiers
import JTSCompanionClient

/// Zero-copy display surface produced by background desktop decoding.
/// Both CVPixelBuffer (IOSurface-backed) and CGImage are thread-safe immutable CF objects.
enum CompanionDesktopSurface: @unchecked Sendable {
    case pixelBuffer(CVPixelBuffer)
    case cgImage(CGImage)
}

/// Lightweight direct frame delivery sink so video frames update the AppKit CALayer
/// without invalidating SwiftUI's view graph on every frame.
@MainActor
final class CompanionDesktopFrameSink {
    private(set) var latestSurface: CompanionDesktopSurface?
    private(set) var remoteSize: CGSize = .zero
    var onFrame: ((CompanionDesktopSurface, CGSize) -> Void)?

    func deliver(_ surface: CompanionDesktopSurface, width: Int, height: Int) {
        let size = CGSize(width: width, height: height)
        latestSurface = surface
        remoteSize = size
        onFrame?(surface, size)
    }

    func clear() {
        latestSurface = nil
        remoteSize = .zero
    }
}

/// Dedicated off-MainActor decoder for streamed Companion desktop video.
/// Outputs IOSurface-backed BGRA CVPixelBuffers directly from VideoToolbox without GPU->CPU readback.
actor CompanionDesktopStreamDecoder {
    private var decompressor: VTDecompressionSession?
    private var format: CMVideoFormatDescription?
    private var parameters: [Data] = []

    deinit {
        if let decompressor { VTDecompressionSessionInvalidate(decompressor) }
    }

    func reset() {
        if let decompressor { VTDecompressionSessionInvalidate(decompressor) }
        decompressor = nil
        format = nil
        parameters = []
    }

    func decode(_ observation: CompanionDesktopObservation) throws -> CompanionDesktopSurface {
        if observation.codec == "jpeg" {
            return .cgImage(try CompanionDesktopFrameDecoder.decodeJPEG(observation))
        }
        let nals = try CompanionDesktopFrameDecoder.annexBNALs(observation.bytes)
        let sps = nals.first { $0.first.map { $0 & 31 == 7 } ?? false }
        let pps = nals.first { $0.first.map { $0 & 31 == 8 } ?? false }
        if let sps, let pps, [sps, pps] != parameters {
            reset()
            let (nextFormat, nextDecompressor) = try CompanionDesktopFrameDecoder.makeDecompressor(
                sps: sps, pps: pps, width: observation.width, height: observation.height
            )
            format = nextFormat
            parameters = [sps, pps]
            decompressor = nextDecompressor
        }
        guard let format, let decompressor else { throw CompanionDesktopError.invalidFrame }
        let pixel = try CompanionDesktopFrameDecoder.decodeH264PixelBuffer(
            nals: nals, format: format, decompressor: decompressor
        )
        return .pixelBuffer(pixel)
    }
}

/// Encoded AI observation PNG plus both returned-image and native remote screen dimensions.
struct CompanionDesktopSnapshotImage: Sendable {
    let pngData: Data
    let width: Int
    let height: Int
    let nativeWidth: Int
    let nativeHeight: Int
}

/// Decoder resources are scoped to one Windows session generation.
@MainActor
final class CompanionDesktopFrameDecoder {
    nonisolated static let defaultObserveMaxWidth = 1_280

    static func snapshotPNG(_ observation: CompanionDesktopObservation) throws -> Data {
        try snapshotImage(observation, maxWidth: nil).pngData
    }

    nonisolated static func snapshotImage(_ observation: CompanionDesktopObservation, maxWidth: Int?) throws -> CompanionDesktopSnapshotImage {
        guard observation.codec == "jpeg" else { throw CompanionDesktopError.invalidFrame }
        let decoded = try decodeJPEG(observation)
        let targetImage: CGImage
        let targetWidth: Int
        let targetHeight: Int
        if let maxWidth, maxWidth > 0, observation.width > maxWidth {
            targetWidth = maxWidth
            targetHeight = max(1, Int((Double(observation.height) * Double(maxWidth) / Double(observation.width)).rounded()))
            let colorSpace = decoded.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
            guard let context = CGContext(
                data: nil,
                width: targetWidth,
                height: targetHeight,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else {
                throw CompanionDesktopError.invalidFrame
            }
            context.interpolationQuality = .high
            context.draw(decoded, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
            guard let scaled = context.makeImage() else { throw CompanionDesktopError.invalidFrame }
            targetImage = scaled
        } else {
            targetImage = decoded
            targetWidth = observation.width
            targetHeight = observation.height
        }
        let bytes = NSMutableData()
        guard let output = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil) else {
            throw CompanionDesktopError.invalidFrame
        }
        CGImageDestinationAddImage(output, targetImage, nil)
        guard CGImageDestinationFinalize(output) else { throw CompanionDesktopError.invalidFrame }
        return CompanionDesktopSnapshotImage(
            pngData: bytes as Data,
            width: targetWidth,
            height: targetHeight,
            nativeWidth: observation.width,
            nativeHeight: observation.height
        )
    }

    private var decompressor: VTDecompressionSession?
    private var format: CMVideoFormatDescription?
    private var parameters: [Data] = []
    private let images = CIContext(options: [.cacheIntermediates: false])

    func reset() {
        if let decompressor { VTDecompressionSessionInvalidate(decompressor) }
        decompressor = nil; format = nil; parameters = []
    }

    func decode(_ observation: CompanionDesktopObservation) throws -> CGImage {
        if observation.codec == "jpeg" {
            return try Self.decodeJPEG(observation)
        }
        let nals = try Self.annexBNALs(observation.bytes)
        let sps = nals.first { $0.first.map { $0 & 31 == 7 } ?? false }
        let pps = nals.first { $0.first.map { $0 & 31 == 8 } ?? false }
        if let sps, let pps, [sps, pps] != parameters {
            reset()
            let (nextFormat, nextDecompressor) = try Self.makeDecompressor(
                sps: sps, pps: pps, width: observation.width, height: observation.height
            )
            format = nextFormat; parameters = [sps, pps]; decompressor = nextDecompressor
        }
        guard let format, let decompressor else { throw CompanionDesktopError.invalidFrame }
        let pixel = try Self.decodeH264PixelBuffer(nals: nals, format: format, decompressor: decompressor)
        guard let image = images.createCGImage(
            CIImage(cvPixelBuffer: pixel),
            from: CGRect(x: 0, y: 0, width: observation.width, height: observation.height)
        ) else { throw CompanionDesktopError.invalidFrame }
        return image
    }

    nonisolated static func decodeJPEG(_ observation: CompanionDesktopObservation) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(observation.bytes as CFData, nil),
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              properties[kCGImagePropertyPixelWidth] as? Int == observation.width,
              properties[kCGImagePropertyPixelHeight] as? Int == observation.height,
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: true] as CFDictionary) else {
            throw CompanionDesktopError.invalidFrame
        }
        return image
    }

    nonisolated static func makeDecompressor(sps: Data, pps: Data, width: Int, height: Int) throws
        -> (CMVideoFormatDescription, VTDecompressionSession) {
        var next: CMFormatDescription?
        let result = sps.withUnsafeBytes { spsBytes in pps.withUnsafeBytes { ppsBytes in
            let pointers = [spsBytes.bindMemory(to: UInt8.self).baseAddress!, ppsBytes.bindMemory(to: UInt8.self).baseAddress!]
            return pointers.withUnsafeBufferPointer { ptr in
                let sizes = [sps.count, pps.count]
                return sizes.withUnsafeBufferPointer { lengths in
                    CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: kCFAllocatorDefault,
                        parameterSetCount: 2, parameterSetPointers: ptr.baseAddress!, parameterSetSizes: lengths.baseAddress!,
                        nalUnitHeaderLength: 4, formatDescriptionOut: &next)
                }
            }
        } }
        guard result == noErr, let next else { throw CompanionDesktopError.invalidFrame }
        let dimensions = CMVideoFormatDescriptionGetDimensions(next)
        guard dimensions.width == width, dimensions.height == height else { throw CompanionDesktopError.invalidFrame }
        let imageBufferAttributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any],
            kCVPixelBufferMetalCompatibilityKey: true,
        ]
        var session: VTDecompressionSession?
        guard VTDecompressionSessionCreate(allocator: kCFAllocatorDefault, formatDescription: next,
            decoderSpecification: nil, imageBufferAttributes: imageBufferAttributes as CFDictionary,
            outputCallback: nil, decompressionSessionOut: &session) == noErr,
            let session else { throw CompanionDesktopError.invalidFrame }
        _ = VTSessionSetProperty(session, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        return (next, session)
    }

    nonisolated static func decodeH264PixelBuffer(nals: [Data], format: CMVideoFormatDescription,
                                                  decompressor: VTDecompressionSession) throws -> CVPixelBuffer {
        var totalBytes = 0
        for nal in nals where nal.first.map({ ![7, 8, 9].contains($0 & 31) }) ?? false {
            totalBytes += 4 + nal.count
        }
        guard totalBytes > 0 else { throw CompanionDesktopError.invalidFrame }
        var avcc = Data()
        avcc.reserveCapacity(totalBytes)
        for nal in nals where nal.first.map({ ![7, 8, 9].contains($0 & 31) }) ?? false {
            var length = UInt32(nal.count).bigEndian
            withUnsafeBytes(of: &length) { avcc.append(contentsOf: $0) }
            avcc.append(nal)
        }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil,
            blockLength: avcc.count, blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
            offsetToData: 0, dataLength: avcc.count, flags: 0, blockBufferOut: &block) == kCMBlockBufferNoErr,
            let block else { throw CompanionDesktopError.invalidFrame }
        let copy = avcc.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: avcc.count)
        }
        guard copy == kCMBlockBufferNoErr else { throw CompanionDesktopError.invalidFrame }
        var sample: CMSampleBuffer?
        var size = avcc.count
        guard CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
            sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil, sampleSizeEntryCount: 1,
            sampleSizeArray: &size, sampleBufferOut: &sample) == noErr, let sample else {
            throw CompanionDesktopError.invalidFrame
        }
        let output = CompanionDecodedPixel()
        let status = VTDecompressionSessionDecodeFrame(decompressor, sampleBuffer: sample, flags: [], infoFlagsOut: nil) {
            status, _, pixel, _, _ in if status == noErr { output.accept(pixel) }
        }
        guard status == noErr else { throw CompanionDesktopError.invalidFrame }
        VTDecompressionSessionWaitForAsynchronousFrames(decompressor)
        guard let pixel = output.pixel else { throw CompanionDesktopError.invalidFrame }
        return pixel
    }

    nonisolated static func annexBNALs(_ data: Data) throws -> [Data] {
        try data.withUnsafeBytes { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            let count = bytes.count
            var starts: [(Int, Int)] = []
            starts.reserveCapacity(8)
            var i = 0
            while i + 3 <= count {
                if bytes[i] == 0 && bytes[i + 1] == 0 {
                    if bytes[i + 2] == 1 {
                        starts.append((i, 3)); i += 3; continue
                    } else if i + 4 <= count && bytes[i + 2] == 0 && bytes[i + 3] == 1 {
                        starts.append((i, 4)); i += 4; continue
                    }
                }
                i += 1
            }
            guard !starts.isEmpty, starts[0].0 == 0, starts.count <= 256 else { throw CompanionDesktopError.invalidFrame }
            return try starts.enumerated().map { index, start in
                let end = index + 1 < starts.count ? starts[index + 1].0 : count
                let payloadStart = start.0 + start.1
                guard end > payloadStart else { throw CompanionDesktopError.invalidFrame }
                return data.subdata(in: payloadStart..<end)
            }
        }
    }
}

private final class CompanionDecodedPixel: @unchecked Sendable {
    private let lock = NSLock()
    private var value: CVPixelBuffer?
    func accept(_ pixel: CVPixelBuffer?) { lock.lock(); value = pixel; lock.unlock() }
    var pixel: CVPixelBuffer? { lock.lock(); defer { lock.unlock() }; return value }
}
#endif
