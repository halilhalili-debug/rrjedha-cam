import Foundation
import AVFoundation
import CoreMedia

struct EncodedAudioPacket {
    let data: Data       // një kuadër AAC i papërpunuar (pa ADTS)
    let pts: CMTime
}

struct AudioStreamInfo: Equatable {
    let sampleRate: Double
    let channels: Int
    let bitrate: Int
    let audioSpecificConfig: Data
}

/// Enkoder AAC-LC me AVAudioConverter. Thirret vetëm në radhën e audios së kamerës.
final class AudioEncoder {
    var onPacket: ((EncodedAudioPacket) -> Void)?
    var onFormat: ((AudioStreamInfo) -> Void)?

    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?
    private var outputFormat: AVAudioFormat?
    private var pending: [AVAudioPCMBuffer] = []
    private var basePTS = CMTime.invalid
    private var expectedNextPTS = CMTime.invalid
    private var packetIndex: Int64 = 0
    private var targetBitrate = 128_000
    private var isActive = false

    func start(bitrate: Int) {
        targetBitrate = bitrate
        reset()
        isActive = true
    }

    func stop() {
        isActive = false
        reset()
    }

    private func reset() {
        converter = nil
        inputFormat = nil
        outputFormat = nil
        pending.removeAll()
        basePTS = .invalid
        expectedNextPTS = .invalid
        packetIndex = 0
    }

    func encode(_ sampleBuffer: CMSampleBuffer) {
        guard isActive, let description = CMSampleBufferGetFormatDescription(sampleBuffer) else { return }
        let frameCount = CMSampleBufferGetNumSamples(sampleBuffer)
        guard frameCount > 0 else { return }

        let format = AVAudioFormat(cmAudioFormatDescription: description)
        if inputFormat == nil || inputFormat != format {
            configure(for: format)
        }
        guard let converter, let inputFormat,
              let pcm = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(frameCount)) else { return }
        pcm.frameLength = AVAudioFrameCount(frameCount)
        let copyStatus = CMSampleBufferCopyPCMDataIntoAudioBufferList(sampleBuffer, at: 0,
                                                                      frameCount: Int32(frameCount),
                                                                      into: pcm.mutableAudioBufferList)
        guard copyStatus == noErr else { return }

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        var discontinuity = false
        if expectedNextPTS.isValid {
            let drift = CMTimeGetSeconds(CMTimeSubtract(pts, expectedNextPTS))
            discontinuity = abs(drift) > 0.25
        }
        if !basePTS.isValid || discontinuity {
            // Fillim ose ndërprerje e mikrofonit: rinis kohëmatjen e paketave.
            converter.reset()
            pending.removeAll()
            basePTS = pts
            packetIndex = 0
        }
        let rate = CMTimeScale(max(1, inputFormat.sampleRate.rounded()))
        expectedNextPTS = CMTimeAdd(pts, CMTime(value: CMTimeValue(frameCount), timescale: rate))

        pending.append(pcm)
        drain(converter)
    }

    private func configure(for input: AVAudioFormat) {
        inputFormat = input
        converter = nil
        pending.removeAll()
        basePTS = .invalid

        let supportedRates: [Double] = [48000, 44100, 32000, 24000, 22050, 16000]
        let sampleRate = supportedRates.contains(input.sampleRate) ? input.sampleRate : 48000
        let channels = AVAudioChannelCount(max(1, min(Int(input.channelCount), 2)))
        var description = AudioStreamBasicDescription(mSampleRate: sampleRate,
                                                      mFormatID: kAudioFormatMPEG4AAC,
                                                      mFormatFlags: 0,
                                                      mBytesPerPacket: 0,
                                                      mFramesPerPacket: 1024,
                                                      mBytesPerFrame: 0,
                                                      mChannelsPerFrame: channels,
                                                      mBitsPerChannel: 0,
                                                      mReserved: 0)
        guard let output = AVAudioFormat(streamDescription: &description),
              let newConverter = AVAudioConverter(from: input, to: output) else { return }

        let wanted = targetBitrate
        if let allowed = newConverter.applicableEncodeBitRates?.map({ $0.intValue }), !allowed.isEmpty {
            newConverter.bitRate = allowed.min(by: { abs($0 - wanted) < abs($1 - wanted) }) ?? wanted
        } else {
            newConverter.bitRate = wanted
        }
        converter = newConverter
        outputFormat = output

        let info = AudioStreamInfo(sampleRate: sampleRate,
                                   channels: Int(channels),
                                   bitrate: newConverter.bitRate,
                                   audioSpecificConfig: FLV.audioSpecificConfig(sampleRate: sampleRate, channels: Int(channels)))
        onFormat?(info)
    }

    private func drain(_ converter: AVAudioConverter) {
        guard let outputFormat else { return }
        let rate = CMTimeScale(outputFormat.sampleRate.rounded())
        while true {
            let output = AVAudioCompressedBuffer(format: outputFormat,
                                                 packetCapacity: 1,
                                                 maximumPacketSize: max(converter.maximumOutputPacketSize, 1536))
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { [weak self] _, inputStatus in
                guard let self, !self.pending.isEmpty else {
                    inputStatus.pointee = .noDataNow
                    return nil
                }
                inputStatus.pointee = .haveData
                return self.pending.removeFirst()
            }
            // .inputRanDry mund të vijë bashkë me një paketë të plotë: e dërgojmë dhe presim më shumë PCM.
            guard status != .error, output.packetCount > 0, output.byteLength > 0 else { return }
            let data = Data(bytes: output.data, count: Int(output.byteLength))
            let pts = CMTimeAdd(basePTS, CMTime(value: packetIndex * 1024, timescale: rate))
            packetIndex += 1
            onPacket?(EncodedAudioPacket(data: data, pts: pts))
            if status != .haveData { return }
        }
    }
}

/// Ndihmës për të dhënat PCM nga mikrofoni.
enum AudioUtil {
    /// Niveli maksimal (0...1) i një buffer-i PCM (16-bit ose float32).
    static func peakLevel(_ sampleBuffer: CMSampleBuffer) -> Float {
        guard let description = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPointer = CMAudioFormatDescriptionGetStreamBasicDescription(description),
              let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return 0 }
        let asbd = asbdPointer.pointee
        var length = 0
        var pointer: UnsafeMutablePointer<CChar>?
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: &length,
                                          totalLengthOut: nil, dataPointerOut: &pointer) == noErr,
              let pointer, length > 0 else { return 0 }

        let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        var peak: Float = 0
        if isFloat && asbd.mBitsPerChannel == 32 {
            let count = length / MemoryLayout<Float>.size
            pointer.withMemoryRebound(to: Float.self, capacity: count) { samples in
                for i in stride(from: 0, to: count, by: 2) { peak = max(peak, abs(samples[i])) }
            }
        } else if asbd.mBitsPerChannel == 16 {
            let count = length / MemoryLayout<Int16>.size
            pointer.withMemoryRebound(to: Int16.self, capacity: count) { samples in
                for i in stride(from: 0, to: count, by: 2) { peak = max(peak, abs(Float(samples[i])) / 32768) }
            }
        }
        return min(peak, 1)
    }

    /// Zëvendëson audion me heshtje (për butonin "mute"), në vend që të ndalet rrjedha audio.
    static func silence(_ sampleBuffer: CMSampleBuffer) {
        guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        let total = CMBlockBufferGetDataLength(block)
        var offset = 0
        while offset < total {
            var length = 0
            var pointer: UnsafeMutablePointer<CChar>?
            guard CMBlockBufferGetDataPointer(block, atOffset: offset, lengthAtOffsetOut: &length,
                                              totalLengthOut: nil, dataPointerOut: &pointer) == noErr,
                  let pointer, length > 0 else { return }
            _ = memset(pointer, 0, length)
            offset += length
        }
    }
}
