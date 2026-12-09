import Foundation
import CoreMedia

/// Paketimi i trupit të tag-eve FLV që dërgohen si mesazhe RTMP audio/video.
enum FLV {
    // MARK: Audio (AAC)

    /// 0xAF = SoundFormat 10 (AAC), 44 kHz, 16-bit, stereo (vlerat fikse që kërkon specifikimi për AAC).
    static let aacSoundHeader: UInt8 = 0xAF

    static func aacSequenceHeader(_ audioSpecificConfig: Data) -> Data {
        var data = Data([aacSoundHeader, 0x00])
        data.append(audioSpecificConfig)
        return data
    }

    static func aacRawFrame(_ frame: Data) -> Data {
        var data = Data([aacSoundHeader, 0x01])
        data.append(frame)
        return data
    }

    /// AudioSpecificConfig (ISO 14496-3) për AAC-LC.
    static func audioSpecificConfig(sampleRate: Double, channels: Int) -> Data {
        let rates: [Double] = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]
        let index = UInt8(rates.firstIndex(of: sampleRate) ?? 3)
        let objectType: UInt8 = 2 // AAC-LC
        let channelConfig = UInt8(max(1, min(channels, 7)))
        let byte0 = (objectType << 3) | (index >> 1)
        let byte1 = ((index & 0x01) << 7) | (channelConfig << 3)
        return Data([byte0, byte1])
    }

    // MARK: Video H.264 (FLV klasik, CodecID 7)

    static func avcSequenceHeader(_ avcC: Data) -> Data {
        var data = Data([0x17, 0x00, 0x00, 0x00, 0x00])
        data.append(avcC)
        return data
    }

    static func avcFrame(_ nalus: Data, keyframe: Bool, compositionTime: Int32 = 0) -> Data {
        var w = ByteWriter(capacity: nalus.count + 5)
        w.writeUInt8(keyframe ? 0x17 : 0x27)
        w.writeUInt8(0x01) // AVC NALU
        w.writeInt24(compositionTime)
        w.write(nalus)
        return w.data
    }

    // MARK: Video HEVC (Enhanced RTMP, FourCC "hvc1")

    static let hevcFourCC: [UInt8] = Array("hvc1".utf8)

    static func hevcSequenceHeader(_ hvcC: Data) -> Data {
        var w = ByteWriter(capacity: hvcC.count + 5)
        let frameType: UInt8 = 1
        w.writeUInt8(0x80 | (frameType << 4) | 0x00) // IsExHeader | keyframe | SequenceStart
        w.write(hevcFourCC)
        w.write(hvcC)
        return w.data
    }

    static func hevcFrame(_ nalus: Data, keyframe: Bool, compositionTime: Int32 = 0) -> Data {
        var w = ByteWriter(capacity: nalus.count + 8)
        let frameType: UInt8 = keyframe ? 1 : 2
        w.writeUInt8(0x80 | (frameType << 4) | 0x01) // IsExHeader | frameType | CodedFrames
        w.write(hevcFourCC)
        w.writeInt24(compositionTime)
        w.write(nalus)
        return w.data
    }

    static func fourCCValue(_ code: String) -> UInt32 {
        var value: UInt32 = 0
        for byte in code.utf8.prefix(4) { value = value << 8 | UInt32(byte) }
        return value
    }

    // MARK: Metadata

    static func metadata(width: Int, height: Int, fps: Double, videoBitrateKbps: Int, codec: VideoCodec,
                         audio: AudioStreamInfo?) -> Data {
        let codecId: Double = codec == .hevc ? Double(fourCCValue("hvc1")) : 7
        var entries: [AMFEntry] = [
            AMFEntry("duration", .number(0)),
            AMFEntry("width", .number(Double(width))),
            AMFEntry("height", .number(Double(height))),
            AMFEntry("videodatarate", .number(Double(videoBitrateKbps))),
            AMFEntry("framerate", .number(fps)),
            AMFEntry("videocodecid", .number(codecId))
        ]
        if let audio {
            entries.append(AMFEntry("audiodatarate", .number(Double(audio.bitrate) / 1000)))
            entries.append(AMFEntry("audiosamplerate", .number(audio.sampleRate)))
            entries.append(AMFEntry("audiosamplesize", .number(16)))
            entries.append(AMFEntry("stereo", .boolean(audio.channels > 1)))
            entries.append(AMFEntry("audiocodecid", .number(10)))
        }
        entries.append(AMFEntry("encoder", .string("Rrjedha Cam 1.0")))
        return AMF0.encode([.string("@setDataFrame"), .string("onMetaData"), .ecmaArray(entries)])
    }

    // MARK: Konfigurimi i dekoderit (avcC / hvcC)

    /// Merr AVCDecoderConfigurationRecord ose HEVCDecoderConfigurationRecord nga
    /// formati që prodhon VideoToolbox.
    static func decoderConfigurationRecord(from format: CMFormatDescription, codec: VideoCodec) -> Data? {
        let atomKey = codec == .hevc ? "hvcC" : "avcC"
        if let atoms = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any],
           let record = atoms[atomKey] as? Data, !record.isEmpty {
            return record
        }
        return codec == .h264 ? buildAVCC(from: format) : nil
    }

    private static func buildAVCC(from format: CMFormatDescription) -> Data? {
        var count = 0
        var nalHeaderLength: Int32 = 4
        guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: 0,
                                                                 parameterSetPointerOut: nil,
                                                                 parameterSetSizeOut: nil,
                                                                 parameterSetCountOut: &count,
                                                                 nalUnitHeaderLengthOut: &nalHeaderLength) == noErr,
              count > 0 else { return nil }

        var parameterSets: [Data] = []
        for index in 0..<count {
            var pointer: UnsafePointer<UInt8>?
            var size = 0
            guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: index,
                                                                     parameterSetPointerOut: &pointer,
                                                                     parameterSetSizeOut: &size,
                                                                     parameterSetCountOut: nil,
                                                                     nalUnitHeaderLengthOut: nil) == noErr,
                  let pointer else { return nil }
            parameterSets.append(Data(bytes: pointer, count: size))
        }
        let spsList = parameterSets.filter { (($0.first ?? 0) & 0x1F) == 7 }
        let ppsList = parameterSets.filter { (($0.first ?? 0) & 0x1F) == 8 }
        guard let sps = spsList.first, sps.count >= 4, !ppsList.isEmpty else { return nil }
        let spsBytes = [UInt8](sps)

        var w = ByteWriter(capacity: 64)
        w.writeUInt8(1)               // configurationVersion
        w.writeUInt8(spsBytes[1])     // AVCProfileIndication
        w.writeUInt8(spsBytes[2])     // profile_compatibility
        w.writeUInt8(spsBytes[3])     // AVCLevelIndication
        let lengthSizeMinusOne = UInt8(max(1, min(4, Int(nalHeaderLength))) - 1)
        w.writeUInt8(0xFC | lengthSizeMinusOne)
        w.writeUInt8(0xE0 | UInt8(spsList.count & 0x1F))
        for item in spsList {
            w.writeUInt16(UInt16(item.count))
            w.write(item)
        }
        w.writeUInt8(UInt8(ppsList.count & 0xFF))
        for item in ppsList {
            w.writeUInt16(UInt16(item.count))
            w.write(item)
        }
        return w.data
    }
}
