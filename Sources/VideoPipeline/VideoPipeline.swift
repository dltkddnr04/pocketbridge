import Foundation

import CoreMedia
import CoreVideo
@preconcurrency import VideoToolbox

import LiveView

public enum VideoCodec: Sendable, Equatable {
    case h264
    case hevc
    case unspecified
}

public struct VideoDecoderConfiguration: @unchecked Sendable {
    /// When concrete, this is checked against the codec identified by the
    /// access-unit parameter sets. `.unspecified` allows runtime detection.
    public let codec: VideoCodec

    /// Retained for source compatibility. The decoder builds a fresh format
    /// description from parameter sets carried by the encoded stream.
    public let formatDescription: CMVideoFormatDescription?

    public init(
        codec: VideoCodec,
        formatDescription: CMVideoFormatDescription? = nil
    ) {
        self.codec = codec
        self.formatDescription = formatDescription
    }
}

public struct DecodedFrame: @unchecked Sendable {
    public let pixelBuffer: CVPixelBuffer
    public let presentationTime: CMTime

    public init(pixelBuffer: CVPixelBuffer, presentationTime: CMTime) {
        self.pixelBuffer = pixelBuffer
        self.presentationTime = presentationTime
    }
}

public enum VideoDecoderError: Error, Sendable, Equatable {
    case notConfigured(reason: String)
    case unsupported(reason: String)
    case invalidAccessUnit(reason: String)
    case parameterSetsMissing(reason: String)
    case formatDescriptionCreationFailed(status: Int32)
    case sampleBufferCreationFailed(status: Int32)
    case sessionCreationFailed(status: Int32)
    case decodeFailed(status: Int32)
}

extension VideoDecoderError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case let .notConfigured(reason):
            return "Video decoder not configured: \(reason)"
        case let .unsupported(reason):
            return "Video decoder unsupported: \(reason)"
        case let .invalidAccessUnit(reason):
            return "Invalid encoded video access unit: \(reason)"
        case let .parameterSetsMissing(reason):
            return "Video decoder parameter sets missing: \(reason)"
        case let .formatDescriptionCreationFailed(status):
            return "Video format description creation failed with status \(status)."
        case let .sampleBufferCreationFailed(status):
            return "Video sample buffer creation failed with status \(status)."
        case let .sessionCreationFailed(status):
            return "VideoToolbox session creation failed with status \(status)."
        case let .decodeFailed(status):
            return "VideoToolbox decode failed with status \(status)."
        }
    }
}

public protocol VideoDecoder: Sendable {
    func configure(_ configuration: VideoDecoderConfiguration) async throws
    func decode(_ frame: EncodedVideoFrame) async throws -> [DecodedFrame]
    func reset() async
}

public actor UnconfiguredVideoDecoder: VideoDecoder {
    public init() {}

    public func configure(_ configuration: VideoDecoderConfiguration) async throws {
        throw VideoDecoderError.notConfigured(
            reason: "No decoder implementation has been configured for this host."
        )
    }

    public func decode(_ frame: EncodedVideoFrame) async throws -> [DecodedFrame] {
        throw VideoDecoderError.notConfigured(
            reason: "No decoder implementation has been configured for this host."
        )
    }

    public func reset() async {}
}

/// VideoToolbox decoder that identifies AVC or HEVC from in-band parameter
/// sets and creates the native format description from those bytes.
public actor VideoToolboxDecoder: VideoDecoder {
    private var session: VTDecompressionSession?
    private var configuration: VideoDecoderConfiguration?
    private var parameterSetDetector = AnnexBParameterSetDetector()
    private var activeCodec: VideoCodec?
    private var activeParameterSets: [Data]?
    private var activeFormatDescription: CMVideoFormatDescription?
    private var callbackCollector: DecompressionOutputCollector?
    private var callbackContextPointer: UnsafeMutableRawPointer?

    public init() {}

    public func configure(_ configuration: VideoDecoderConfiguration) async throws {
        invalidateSession()
        parameterSetDetector.reset()
        activeCodec = nil
        activeParameterSets = nil
        self.configuration = configuration
    }

    public func decode(_ frame: EncodedVideoFrame) async throws -> [DecodedFrame] {
        guard !frame.data.isEmpty else {
            throw VideoDecoderError.invalidAccessUnit(reason: "The access unit is empty.")
        }
        guard frame.data.count <= AnnexBNALParser.maximumAccessUnitLength else {
            throw VideoDecoderError.invalidAccessUnit(reason: "The access unit exceeds the decoder's bounded input size.")
        }

        let nalUnits = try AnnexBNALParser.parse(frame.data)
        parameterSetDetector.consume(nalUnits: nalUnits)
        guard let codec = parameterSetDetector.detectedCodec,
              let parameterSets = parameterSetDetector.parameterSets(for: codec) else {
            invalidateSession()
            throw VideoDecoderError.parameterSetsMissing(
                reason: "A complete AVC SPS/PPS or HEVC VPS/SPS/PPS set has not arrived."
            )
        }
        guard configuration?.codec == nil || configuration?.codec == .unspecified || configuration?.codec == codec else {
            invalidateSession()
            throw VideoDecoderError.unsupported(
                reason: "The configured codec expectation does not match the bitstream parameter sets."
            )
        }

        try createSessionIfNeeded(codec: codec, parameterSets: parameterSets)
        guard let session, let callbackCollector, let activeFormatDescription else {
            throw VideoDecoderError.notConfigured(reason: "The VideoToolbox session could not be retained.")
        }

        let sampleBytes = try Self.makeLengthPrefixedAccessUnit(nalUnits)
        let sampleBuffer = try Self.makeSampleBuffer(
            bytes: sampleBytes,
            formatDescription: activeFormatDescription,
            presentationTime: Self.coreMediaTime(frame.presentationTime)
        )

        callbackCollector.prepareForDecode()
        var infoFlags = VTDecodeInfoFlags()
        let decodeStatus = VTDecompressionSessionDecodeFrame(
            session,
            sampleBuffer: sampleBuffer,
            flags: [],
            frameRefcon: nil,
            infoFlagsOut: &infoFlags
        )
        guard decodeStatus == noErr else {
            throw VideoDecoderError.decodeFailed(status: decodeStatus)
        }

        let waitStatus = VTDecompressionSessionWaitForAsynchronousFrames(session)
        guard waitStatus == noErr else {
            throw VideoDecoderError.decodeFailed(status: waitStatus)
        }
        let (callbackStatus, decodedFrames) = callbackCollector.takeResults()
        if let callbackStatus {
            throw VideoDecoderError.decodeFailed(status: callbackStatus)
        }
        return decodedFrames
    }

    public func reset() async {
        invalidateSession()
        parameterSetDetector.reset()
        configuration = nil
        activeCodec = nil
        activeParameterSets = nil
    }

    private func createSessionIfNeeded(codec: VideoCodec, parameterSets: [Data]) throws {
        guard activeCodec != codec || activeParameterSets != parameterSets || session == nil else {
            return
        }
        invalidateSession()

        let formatDescription = try Self.makeFormatDescription(
            codec: codec,
            parameterSets: parameterSets
        )
        let collector = DecompressionOutputCollector()
        let retainedContext = Unmanaged.passRetained(collector)
        let contextPointer = retainedContext.toOpaque()
        var callbackRecord = VTDecompressionOutputCallbackRecord(
            decompressionOutputCallback: videoToolboxOutputCallback,
            decompressionOutputRefCon: contextPointer
        )
        var createdSession: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: formatDescription,
            decoderSpecification: nil,
            imageBufferAttributes: nil,
            outputCallback: &callbackRecord,
            decompressionSessionOut: &createdSession
        )
        guard status == noErr, let createdSession else {
            retainedContext.release()
            throw VideoDecoderError.sessionCreationFailed(status: status)
        }

        session = createdSession
        callbackCollector = collector
        callbackContextPointer = contextPointer
        activeCodec = codec
        activeParameterSets = parameterSets
        activeFormatDescription = formatDescription
    }

    private func invalidateSession() {
        if let session {
            VTDecompressionSessionFinishDelayedFrames(session)
            VTDecompressionSessionWaitForAsynchronousFrames(session)
            VTDecompressionSessionInvalidate(session)
        }
        session = nil
        callbackCollector = nil
        activeFormatDescription = nil
        if let callbackContextPointer {
            Unmanaged<DecompressionOutputCollector>.fromOpaque(callbackContextPointer).release()
        }
        callbackContextPointer = nil
        activeCodec = nil
        activeParameterSets = nil
    }

    private static func makeFormatDescription(
        codec: VideoCodec,
        parameterSets: [Data]
    ) throws -> CMVideoFormatDescription {
        guard let first = parameterSets.first, first.count > 0 else {
            throw VideoDecoderError.parameterSetsMissing(reason: "A parameter set is empty.")
        }
        var formatDescription: CMVideoFormatDescription?
        let status: OSStatus = withParameterSetPointers(parameterSets) { pointers in
            let sizes = parameterSets.map(\.count)
            return pointers.withUnsafeBufferPointer { pointerBuffer in
                sizes.withUnsafeBufferPointer { sizeBuffer in
                    guard let pointerBase = pointerBuffer.baseAddress,
                          let sizeBase = sizeBuffer.baseAddress else {
                        return OSStatus(-50)
                    }
                    switch codec {
                    case .h264:
                        guard parameterSets.count == 2 else { return OSStatus(-50) }
                        return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                            allocator: kCFAllocatorDefault,
                            parameterSetCount: parameterSets.count,
                            parameterSetPointers: pointerBase,
                            parameterSetSizes: sizeBase,
                            nalUnitHeaderLength: 4,
                            formatDescriptionOut: &formatDescription
                        )
                    case .hevc:
                        guard parameterSets.count == 3 else { return OSStatus(-50) }
                        return CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                            allocator: kCFAllocatorDefault,
                            parameterSetCount: parameterSets.count,
                            parameterSetPointers: pointerBase,
                            parameterSetSizes: sizeBase,
                            nalUnitHeaderLength: 4,
                            extensions: nil,
                            formatDescriptionOut: &formatDescription
                        )
                    case .unspecified:
                        return OSStatus(-50)
                    }
                }
            }
        }
        guard status == noErr, let formatDescription else {
            throw VideoDecoderError.formatDescriptionCreationFailed(status: status)
        }
        return formatDescription
    }

    private static func makeLengthPrefixedAccessUnit(_ nalUnits: [Data]) throws -> Data {
        var result = Data()
        result.reserveCapacity(nalUnits.reduce(0) { $0 + $1.count + 4 })
        for nalUnit in nalUnits {
            guard !nalUnit.isEmpty, nalUnit.count <= Int(UInt32.max) else {
                throw VideoDecoderError.invalidAccessUnit(reason: "An Annex-B NAL unit has an invalid length.")
            }
            let length = UInt32(nalUnit.count)
            result.append(UInt8((length >> 24) & 0xFF))
            result.append(UInt8((length >> 16) & 0xFF))
            result.append(UInt8((length >> 8) & 0xFF))
            result.append(UInt8(length & 0xFF))
            result.append(nalUnit)
        }
        return result
    }

    private static func makeSampleBuffer(
        bytes: Data,
        formatDescription: CMVideoFormatDescription,
        presentationTime: CMTime
    ) throws -> CMSampleBuffer {
        var blockBuffer: CMBlockBuffer?
        let blockStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: bytes.count,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: bytes.count,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard blockStatus == kCMBlockBufferNoErr, let blockBuffer else {
            throw VideoDecoderError.sampleBufferCreationFailed(status: blockStatus)
        }
        let copyStatus = bytes.withUnsafeBytes { buffer in
            guard let baseAddress = buffer.baseAddress else { return OSStatus(-50) }
            return CMBlockBufferReplaceDataBytes(
                with: baseAddress,
                blockBuffer: blockBuffer,
                offsetIntoDestination: 0,
                dataLength: bytes.count
            )
        }
        guard copyStatus == kCMBlockBufferNoErr else {
            throw VideoDecoderError.sampleBufferCreationFailed(status: copyStatus)
        }

        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: presentationTime,
            decodeTimeStamp: .invalid
        )
        var sampleSize = bytes.count
        var sampleBuffer: CMSampleBuffer?
        let sampleStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: formatDescription,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        guard sampleStatus == noErr, let sampleBuffer else {
            throw VideoDecoderError.sampleBufferCreationFailed(status: sampleStatus)
        }
        return sampleBuffer
    }

    private static func coreMediaTime(_ duration: Duration?) -> CMTime {
        guard let duration else { return .zero }
        let components = duration.components
        let seconds = Double(components.seconds) + Double(components.attoseconds) / 1_000_000_000_000_000_000
        return CMTime(seconds: seconds, preferredTimescale: 1_000_000_000)
    }
}

private final class DecompressionOutputCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var frames: [DecodedFrame] = []
    private var callbackStatus: Int32?

    func prepareForDecode() {
        lock.lock()
        frames.removeAll(keepingCapacity: true)
        callbackStatus = nil
        lock.unlock()
    }

    func record(status: OSStatus, imageBuffer: CVPixelBuffer?, presentationTime: CMTime) {
        lock.lock()
        defer { lock.unlock() }
        if status != noErr {
            callbackStatus = Int32(status)
        } else if let imageBuffer {
            frames.append(DecodedFrame(pixelBuffer: imageBuffer, presentationTime: presentationTime))
        }
    }

    func takeResults() -> (Int32?, [DecodedFrame]) {
        lock.lock()
        defer { lock.unlock() }
        let results = (callbackStatus, frames)
        frames.removeAll(keepingCapacity: true)
        callbackStatus = nil
        return results
    }
}

private func videoToolboxOutputCallback(
    _ decompressionOutputRefCon: UnsafeMutableRawPointer?,
    _ sourceFrameRefCon: UnsafeMutableRawPointer?,
    _ status: OSStatus,
    _ infoFlags: VTDecodeInfoFlags,
    _ imageBuffer: CVImageBuffer?,
    _ presentationTimeStamp: CMTime,
    _ presentationDuration: CMTime
) {
    guard let decompressionOutputRefCon else { return }
    let collector = Unmanaged<DecompressionOutputCollector>
        .fromOpaque(decompressionOutputRefCon)
        .takeUnretainedValue()
    collector.record(
        status: status,
        imageBuffer: imageBuffer,
        presentationTime: presentationTimeStamp
    )
}

private func withParameterSetPointers<Result>(
    _ parameterSets: [Data],
    index: Int = 0,
    pointers: [UnsafePointer<UInt8>] = [],
    body: ([UnsafePointer<UInt8>]) -> Result
) -> Result {
    guard index < parameterSets.count else { return body(pointers) }
    return parameterSets[index].withUnsafeBytes { bytes in
        guard let baseAddress = bytes.baseAddress else { return body(pointers) }
        return withParameterSetPointers(
            parameterSets,
            index: index + 1,
            pointers: pointers + [baseAddress.assumingMemoryBound(to: UInt8.self)],
            body: body
        )
    }
}

struct AnnexBNALParser {
    static let maximumAccessUnitLength = 16 * 1024 * 1024
    private static let maximumNALUnitCount = 4_096

    static func parse(_ accessUnit: Data) throws -> [Data] {
        let bytes = [UInt8](accessUnit)
        var startCodes: [(offset: Int, length: Int)] = []
        var cursor = 0
        while cursor + 2 < bytes.count {
            if cursor + 3 < bytes.count,
               bytes[cursor] == 0,
               bytes[cursor + 1] == 0,
               bytes[cursor + 2] == 0,
               bytes[cursor + 3] == 1 {
                startCodes.append((cursor, 4))
                cursor += 4
            } else if bytes[cursor] == 0,
                      bytes[cursor + 1] == 0,
                      bytes[cursor + 2] == 1 {
                startCodes.append((cursor, 3))
                cursor += 3
            } else {
                cursor += 1
            }
            guard startCodes.count <= maximumNALUnitCount else {
                throw VideoDecoderError.invalidAccessUnit(reason: "The access unit contains too many NAL units.")
            }
        }

        guard let firstStart = startCodes.first else {
            throw VideoDecoderError.invalidAccessUnit(reason: "The access unit contains no Annex-B start code.")
        }
        guard bytes[..<firstStart.offset].allSatisfy({ $0 == 0 }) else {
            throw VideoDecoderError.invalidAccessUnit(reason: "Unexpected bytes precede the first Annex-B NAL unit.")
        }

        var nalUnits: [Data] = []
        for index in startCodes.indices {
            let start = startCodes[index].offset + startCodes[index].length
            var end = index + 1 < startCodes.count ? startCodes[index + 1].offset : bytes.count
            while end > start, bytes[end - 1] == 0 { end -= 1 }
            guard end > start else { continue }
            nalUnits.append(Data(bytes[start..<end]))
        }
        guard !nalUnits.isEmpty else {
            throw VideoDecoderError.invalidAccessUnit(reason: "The access unit contains no non-empty NAL units.")
        }
        return nalUnits
    }
}

struct AnnexBParameterSetDetector {
    private(set) var detectedCodec: VideoCodec?
    private var h264SPS: Data?
    private var h264PPS: Data?
    private var hevcVPS: Data?
    private var hevcSPS: Data?
    private var hevcPPS: Data?

    mutating func inspect(accessUnit: Data) throws -> VideoCodec? {
        consume(nalUnits: try AnnexBNALParser.parse(accessUnit))
        return detectedCodec
    }

    mutating func consume(nalUnits: [Data]) {
        let validNALs = nalUnits.filter { !$0.isEmpty && ($0[0] & 0x80) == 0 }
        let hevcParameters = validNALs.filter { nalUnit in
            guard nalUnit.count >= 2, nalUnit[1] & 0x07 != 0 else { return false }
            let type = (nalUnit[0] >> 1) & 0x3F
            return type == 32 || type == 33 || type == 34
        }

        if !hevcParameters.isEmpty {
            if detectedCodec == .h264 {
                hevcVPS = nil
                hevcSPS = nil
                hevcPPS = nil
            }
            h264SPS = nil
            h264PPS = nil
            for nalUnit in hevcParameters {
                let type = (nalUnit[0] >> 1) & 0x3F
                switch type {
                case 32: hevcVPS = nalUnit
                case 33: hevcSPS = nalUnit
                case 34: hevcPPS = nalUnit
                default: break
                }
            }
            detectedCodec = hevcVPS != nil && hevcSPS != nil && hevcPPS != nil ? .hevc : nil
            return
        }

        let h264SPSUnits = validNALs.filter { $0[0] & 0x1F == 7 }
        let h264PPSUnits = validNALs.filter {
            $0[0] & 0x1F == 8 && ($0[0] != 0x28 || h264SPS != nil || !h264SPSUnits.isEmpty)
        }
        guard !h264SPSUnits.isEmpty || !h264PPSUnits.isEmpty else { return }

        if !h264SPSUnits.isEmpty {
            if detectedCodec == .hevc {
                h264PPS = nil
            }
            hevcVPS = nil
            hevcSPS = nil
            hevcPPS = nil
            h264SPS = h264SPSUnits.last
        }
        for nalUnit in h264PPSUnits {
            // 0x28 is also an HEVC IDR_N_LP header. Treat it as AVC PPS only
            // after an AVC SPS has established that interpretation.
            if nalUnit[0] != 0x28 || h264SPS != nil {
                h264PPS = nalUnit
            }
        }
        detectedCodec = h264SPS != nil && h264PPS != nil ? .h264 : nil
    }

    func parameterSets(for codec: VideoCodec) -> [Data]? {
        switch codec {
        case .h264:
            guard let h264SPS, let h264PPS else { return nil }
            return [h264SPS, h264PPS]
        case .hevc:
            guard let hevcVPS, let hevcSPS, let hevcPPS else { return nil }
            return [hevcVPS, hevcSPS, hevcPPS]
        case .unspecified:
            return nil
        }
    }

    mutating func reset() {
        detectedCodec = nil
        h264SPS = nil
        h264PPS = nil
        hevcVPS = nil
        hevcSPS = nil
        hevcPPS = nil
    }
}

/// Supplies decoded frames to a host or a future virtual-camera bridge.
public protocol FrameProvider: Sendable {
    var deviceIdentifier: UUID { get }
    func nextFrame() async throws -> DecodedFrame?
}

public enum FrameProviderError: Error, Sendable, Equatable {
    case unavailable(reason: String)
}

extension FrameProviderError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case let .unavailable(reason):
            return "Frame provider unavailable: \(reason)"
        }
    }
}
