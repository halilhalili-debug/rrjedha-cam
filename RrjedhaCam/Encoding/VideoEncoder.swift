import Foundation
import VideoToolbox
import CoreMedia

struct EncodedVideoFrame {
    let data: Data                    // NALU me gjatësi 4-bajtëshe (format AVCC/HVCC)
    let pts: CMTime
    let isKeyframe: Bool
    let formatDescription: CMFormatDescription
    let codec: VideoCodec
}

/// Enkoder hardware H.264/HEVC me VideoToolbox.
///
/// `encode(_:)` thirret në radhën e kamerës (`queue`); të gjitha ndryshimet e konfigurimit
/// kalojnë në të njëjtën radhë, kështu që sesioni VT nuk preket nga dy threade njëkohësisht.
final class VideoEncoder {
    struct Config: Equatable {
        var width: Int32
        var height: Int32
        var fps: Double
        var bitrate: Int
        var keyframeInterval: Double
        var codec: VideoCodec
    }

    /// Thirret nga thread-i i VideoToolbox për çdo kuadër të enkoduar.
    var onFrame: ((EncodedVideoFrame) -> Void)?
    var onMessage: ((String) -> Void)?

    private let queue: DispatchQueue
    private var session: VTCompressionSession?
    private var config: Config
    private var isActive = false
    private var needsRebuild = true
    private var forceKeyframe = true
    private var lastFramePTS = CMTime.invalid

    init(queue: DispatchQueue) {
        self.queue = queue
        self.config = Config(width: 1920, height: 1080, fps: 30, bitrate: 4_000_000, keyframeInterval: 2, codec: .h264)
    }

    // MARK: - Kontrolli (nga çdo radhë)

    func start(_ newConfig: Config) {
        queue.async {
            self.config = newConfig
            self.needsRebuild = true
            self.forceKeyframe = true
            self.lastFramePTS = .invalid
            self.isActive = true
        }
    }

    func stop() {
        queue.async {
            self.isActive = false
            self.invalidateSession()
        }
    }

    func setBitrate(_ bitsPerSecond: Int) {
        queue.async {
            self.config.bitrate = bitsPerSecond
            if let session = self.session {
                self.applyBitrate(session, bitsPerSecond)
            }
        }
    }

    /// Ndryshon rezolucionin dhe/ose fps-në (adaptive). Rezolucioni i ri kërkon sesion të ri.
    func setLevel(width: Int32, height: Int32, fps: Double) {
        queue.async {
            if width != self.config.width || height != self.config.height {
                self.config.width = width
                self.config.height = height
                self.config.fps = fps
                self.needsRebuild = true
            } else if fps != self.config.fps {
                self.config.fps = fps
                if let session = self.session { self.applyFrameRate(session) }
            }
        }
    }

    func requestKeyframe() {
        queue.async { self.forceKeyframe = true }
    }

    // MARK: - Enkodimi (në `queue`)

    func encode(_ sampleBuffer: CMSampleBuffer) {
        guard isActive, let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)

        // Ulja e fps-së: kapërce kuadrot që vijnë më shpejt se fps-ja e synuar.
        if lastFramePTS.isValid {
            let elapsed = CMTimeGetSeconds(CMTimeSubtract(pts, lastFramePTS))
            if elapsed < 0.8 / config.fps { return }
        }

        if needsRebuild || session == nil {
            rebuildSession()
        }
        guard let session else { return }

        var properties: CFDictionary?
        if forceKeyframe {
            properties = [kVTEncodeFrameOptionKey_ForceKeyFrame as String: true] as CFDictionary
            forceKeyframe = false
        }
        let codec = config.codec
        let status = VTCompressionSessionEncodeFrame(session,
                                                     imageBuffer: pixelBuffer,
                                                     presentationTimeStamp: pts,
                                                     duration: .invalid,
                                                     frameProperties: properties,
                                                     infoFlagsOut: nil) { [weak self] encodeStatus, _, sample in
            guard encodeStatus == noErr, let sample, let self else { return }
            self.deliver(sample, codec: codec)
        }
        if status == noErr {
            lastFramePTS = pts
        } else if status == OSStatus(kVTInvalidSessionErr) {
            // Ndodh p.sh. pas kthimit nga sfondi: krijo sesion të ri.
            needsRebuild = true
            forceKeyframe = true
        }
    }

    private func deliver(_ sample: CMSampleBuffer, codec: VideoCodec) {
        guard CMSampleBufferDataIsReady(sample),
              let format = CMSampleBufferGetFormatDescription(sample),
              let block = CMSampleBufferGetDataBuffer(sample) else { return }
        let length = CMBlockBufferGetDataLength(block)
        guard length > 0 else { return }
        var data = Data(count: length)
        let copyStatus = data.withUnsafeMutableBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return -1 }
            return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: base)
        }
        guard copyStatus == noErr else { return }
        let frame = EncodedVideoFrame(data: data,
                                      pts: CMSampleBufferGetPresentationTimeStamp(sample),
                                      isKeyframe: Self.isKeyframe(sample),
                                      formatDescription: format,
                                      codec: codec)
        onFrame?(frame)
    }

    static func isKeyframe(_ sample: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [NSDictionary],
              let first = attachments.first else { return true }
        if let notSync = first[kCMSampleAttachmentKey_NotSync as String] as? Bool {
            return !notSync
        }
        return true
    }

    // MARK: - Sesioni VideoToolbox

    private func invalidateSession() {
        if let session {
            VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(session)
        }
        session = nil
    }

    private func rebuildSession() {
        invalidateSession()
        needsRebuild = false
        forceKeyframe = true

        var newSession: VTCompressionSession?
        let codecType: CMVideoCodecType = config.codec == .hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264
        let status = VTCompressionSessionCreate(allocator: kCFAllocatorDefault,
                                                width: config.width,
                                                height: config.height,
                                                codecType: codecType,
                                                encoderSpecification: nil,
                                                imageBufferAttributes: nil,
                                                compressedDataAllocator: nil,
                                                outputCallback: nil,
                                                refcon: nil,
                                                compressionSessionOut: &newSession)
        guard status == noErr, let created = newSession else {
            if config.codec == .hevc {
                onMessage?("Ky iPhone nuk mund të enkodojë HEVC; po përdoret H.264.")
                config.codec = .h264
                rebuildSession()
            } else {
                onMessage?("Enkoderi video nuk u krijua (gabim \(status)).")
            }
            return
        }

        setProperty(created, kVTCompressionPropertyKey_RealTime, kCFBooleanTrue)
        setProperty(created, kVTCompressionPropertyKey_ProfileLevel,
                    config.codec == .hevc ? kVTProfileLevel_HEVC_Main_AutoLevel : kVTProfileLevel_H264_High_AutoLevel)
        // Pa B-frames: vonesë më e ulët dhe PTS == DTS (composition time = 0 në FLV).
        setProperty(created, kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse)
        if config.codec == .h264 {
            setProperty(created, kVTCompressionPropertyKey_H264EntropyMode, kVTH264EntropyMode_CABAC)
        }
        applyFrameRate(created)
        applyBitrate(created, config.bitrate)
        _ = VTCompressionSessionPrepareToEncodeFrames(created)
        session = created
    }

    private func applyFrameRate(_ session: VTCompressionSession) {
        setProperty(session, kVTCompressionPropertyKey_ExpectedFrameRate, NSNumber(value: config.fps))
        let interval = max(1, Int((config.fps * config.keyframeInterval).rounded()))
        setProperty(session, kVTCompressionPropertyKey_MaxKeyFrameInterval, NSNumber(value: interval))
        setProperty(session, kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, NSNumber(value: config.keyframeInterval))
    }

    private func applyBitrate(_ session: VTCompressionSession, _ bitsPerSecond: Int) {
        setProperty(session, kVTCompressionPropertyKey_AverageBitRate, NSNumber(value: bitsPerSecond))
        // Kufi i fortë: maksimumi 1.5× i mesatares brenda 1 sekonde (bajtë/sekondë).
        let bytesPerSecond = Double(bitsPerSecond) / 8 * 1.5
        let limits = [NSNumber(value: bytesPerSecond), NSNumber(value: 1.0)] as CFArray
        setProperty(session, kVTCompressionPropertyKey_DataRateLimits, limits)
    }

    private func setProperty(_ session: VTCompressionSession, _ key: CFString, _ value: CFTypeRef?) {
        // Disa veti (p.sh. DataRateLimits për HEVC në pajisje të vjetra) mund të mos mbështeten: injorohen.
        _ = VTSessionSetProperty(session, key: key, value: value)
    }
}
