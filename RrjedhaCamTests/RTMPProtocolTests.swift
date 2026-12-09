import XCTest
@testable import RrjedhaCam

final class AMF0Tests: XCTestCase {
    func testNumberEncoding() {
        XCTAssertEqual([UInt8](AMF0.encode([.number(1.0)])), [0x00, 0x3F, 0xF0, 0, 0, 0, 0, 0, 0])
    }

    func testStringEncoding() {
        XCTAssertEqual([UInt8](AMF0.encode([.string("ab")])), [0x02, 0x00, 0x02, 0x61, 0x62])
    }

    func testObjectEncodingEndsWithObjectEnd() {
        let bytes = [UInt8](AMF0.encode([.object([AMFEntry("a", .boolean(true))])]))
        XCTAssertEqual(bytes, [0x03, 0x00, 0x01, 0x61, 0x01, 0x01, 0x00, 0x00, 0x09])
    }

    func testRoundTrip() throws {
        let values: [AMFValue] = [
            .string("connect"),
            .number(1),
            .object([
                AMFEntry("app", .string("live")),
                AMFEntry("tcUrl", .string("rtmp://example.com/live")),
                AMFEntry("fourCcList", .strictArray([.string("hvc1")]))
            ]),
            .null,
            .boolean(false),
            .ecmaArray([AMFEntry("width", .number(1920)), AMFEntry("stereo", .boolean(true))]),
            .undefined
        ]
        XCTAssertEqual(try AMF0.decodeAll(AMF0.encode(values)), values)
    }

    func testSubscriptReadsStatusCode() throws {
        let payload = AMF0.encode([
            .string("onStatus"), .number(0), .null,
            .object([AMFEntry("level", .string("status")), AMFEntry("code", .string("NetStream.Publish.Start"))])
        ])
        let values = try AMF0.decodeAll(payload)
        XCTAssertEqual(values[3]["code"]?.stringValue, "NetStream.Publish.Start")
    }
}

final class RTMPChunkTests: XCTestCase {
    func testSplitsPayloadIntoChunks() throws {
        var writer = RTMPChunkWriter()
        writer.chunkSize = 128
        let payload = Data((0..<300).map { UInt8($0 & 0xFF) })
        let message = RTMPMessage(typeId: RTMPMessageType.video, streamId: 1, timestamp: 1234, payload: payload)
        let bytes = writer.encode(message, chunkStreamId: RTMPChunkStream.video)

        // 12 bajtë kokë + 300 të dhëna + 2 koka fmt-3 (1 bajt secila)
        XCTAssertEqual(bytes.count, 12 + 300 + 2)
        XCTAssertEqual(bytes[0], 0x06)            // fmt 0, csid 6
        XCTAssertEqual(bytes[12 + 128], 0xC6)     // fmt 3, csid 6
        XCTAssertEqual(bytes[12 + 128 + 1 + 128], 0xC6)

        let reader = RTMPChunkReader()
        reader.append(bytes)
        XCTAssertEqual(try reader.nextMessage(), message)
        XCTAssertNil(try reader.nextMessage())
    }

    func testExtendedTimestampRoundTrip() throws {
        var writer = RTMPChunkWriter()
        writer.chunkSize = 128
        let message = RTMPMessage(typeId: RTMPMessageType.audio, streamId: 1, timestamp: 0x0100_0000,
                                  payload: Data(repeating: 0xAB, count: 200))
        let bytes = writer.encode(message, chunkStreamId: RTMPChunkStream.audio)
        XCTAssertEqual(bytes.count, 12 + 4 + 128 + 1 + 4 + 72)

        let reader = RTMPChunkReader()
        reader.append(bytes)
        XCTAssertEqual(try reader.nextMessage(), message)
    }

    func testReaderHandlesByteByByteInput() throws {
        var writer = RTMPChunkWriter()
        writer.chunkSize = 64
        let message = RTMPMessage(typeId: RTMPMessageType.commandAMF0, streamId: 0, timestamp: 0,
                                  payload: AMF0.encode([.string("_result"), .number(1), .null, .null]))
        let bytes = [UInt8](writer.encode(message, chunkStreamId: RTMPChunkStream.command))
        let reader = RTMPChunkReader()
        var received: [RTMPMessage] = []
        for byte in bytes {
            reader.append(Data([byte]))
            while let parsed = try reader.nextMessage() { received.append(parsed) }
        }
        XCTAssertEqual(received, [message])
    }

    func testSetChunkSizeAppliesToFollowingMessages() throws {
        var serverWriter = RTMPChunkWriter() // madhësia 128
        var setChunk = ByteWriter()
        setChunk.writeUInt32(4096)
        var stream = serverWriter.encode(RTMPMessage(typeId: RTMPMessageType.setChunkSize, streamId: 0, timestamp: 0,
                                                     payload: setChunk.data), chunkStreamId: 2)
        serverWriter.chunkSize = 4096
        let big = RTMPMessage(typeId: RTMPMessageType.dataAMF0, streamId: 1, timestamp: 10,
                              payload: Data(repeating: 7, count: 3000))
        stream.append(serverWriter.encode(big, chunkStreamId: 5))

        let reader = RTMPChunkReader()
        reader.append(stream)
        let first = try reader.nextMessage()
        XCTAssertEqual(first?.typeId, RTMPMessageType.setChunkSize)
        XCTAssertEqual(reader.chunkSize, 4096)
        XCTAssertEqual(try reader.nextMessage(), big)
    }

    func testLargeChunkStreamIdHeaders() {
        var w = ByteWriter()
        RTMPChunkWriter.writeBasicHeader(&w, fmt: 0, csid: 100)
        XCTAssertEqual([UInt8](w.data), [0x00, 36])
        var w2 = ByteWriter()
        RTMPChunkWriter.writeBasicHeader(&w2, fmt: 3, csid: 400)
        XCTAssertEqual([UInt8](w2.data), [0xC1, 0x50, 0x01])
    }
}

final class RTMPEndpointTests: XCTestCase {
    func testYouTube() throws {
        let e = try RTMPEndpoint.parse(url: "rtmp://a.rtmp.youtube.com/live2", streamKey: "abcd-1234")
        XCTAssertFalse(e.isSecure)
        XCTAssertEqual(e.host, "a.rtmp.youtube.com")
        XCTAssertEqual(e.port, 1935)
        XCTAssertEqual(e.app, "live2")
        XCTAssertEqual(e.streamName, "abcd-1234")
        XCTAssertEqual(e.tcUrl, "rtmp://a.rtmp.youtube.com/live2")
    }

    func testFacebookRTMPSWithTrailingSlash() throws {
        let e = try RTMPEndpoint.parse(url: " rtmps://live-api-s.facebook.com:443/rtmp/ ", streamKey: "FB-1?s_bl=1")
        XCTAssertTrue(e.isSecure)
        XCTAssertEqual(e.port, 443)
        XCTAssertEqual(e.app, "rtmp")
        XCTAssertEqual(e.streamName, "FB-1?s_bl=1")
        XCTAssertEqual(e.tcUrl, "rtmps://live-api-s.facebook.com:443/rtmp")
    }

    func testDefaultRTMPSPort() throws {
        let e = try RTMPEndpoint.parse(url: "rtmps://example.com/app", streamKey: "k")
        XCTAssertEqual(e.port, 443)
    }

    func testKeyInsideURL() throws {
        let e = try RTMPEndpoint.parse(url: "rtmp://192.168.1.10:1935/live/test", streamKey: "")
        XCTAssertEqual(e.host, "192.168.1.10")
        XCTAssertEqual(e.app, "live")
        XCTAssertEqual(e.streamName, "test")
        XCTAssertEqual(e.tcUrl, "rtmp://192.168.1.10:1935/live")
    }

    func testErrors() {
        XCTAssertThrowsError(try RTMPEndpoint.parse(url: "http://x.com/live", streamKey: "k"))
        XCTAssertThrowsError(try RTMPEndpoint.parse(url: "rtmp://x.com", streamKey: "k"))
        XCTAssertThrowsError(try RTMPEndpoint.parse(url: "rtmp://x.com/live", streamKey: ""))
        XCTAssertThrowsError(try RTMPEndpoint.parse(url: "rtmp://x.com:99999/live", streamKey: "k"))
    }
}

final class FLVTests: XCTestCase {
    func testAudioSpecificConfig() {
        XCTAssertEqual([UInt8](FLV.audioSpecificConfig(sampleRate: 48000, channels: 2)), [0x11, 0x90])
        XCTAssertEqual([UInt8](FLV.audioSpecificConfig(sampleRate: 44100, channels: 1)), [0x12, 0x08])
        XCTAssertEqual([UInt8](FLV.audioSpecificConfig(sampleRate: 48000, channels: 1)), [0x11, 0x88])
    }

    func testAVCFrameHeader() {
        let key = [UInt8](FLV.avcFrame(Data([1, 2]), keyframe: true))
        XCTAssertEqual(key, [0x17, 0x01, 0, 0, 0, 1, 2])
        let inter = [UInt8](FLV.avcFrame(Data([9]), keyframe: false))
        XCTAssertEqual(inter, [0x27, 0x01, 0, 0, 0, 9])
    }

    func testEnhancedHEVCHeaders() {
        let header = [UInt8](FLV.hevcSequenceHeader(Data([0xAA])))
        XCTAssertEqual(header, [0x90, 0x68, 0x76, 0x63, 0x31, 0xAA])
        let frame = [UInt8](FLV.hevcFrame(Data([0xBB]), keyframe: false))
        XCTAssertEqual(frame, [0xA1, 0x68, 0x76, 0x63, 0x31, 0, 0, 0, 0xBB])
    }

    func testAACTags() {
        XCTAssertEqual([UInt8](FLV.aacSequenceHeader(Data([0x11, 0x90]))), [0xAF, 0x00, 0x11, 0x90])
        XCTAssertEqual([UInt8](FLV.aacRawFrame(Data([5]))), [0xAF, 0x01, 5])
    }

    func testMetadataIsSetDataFrame() throws {
        let data = FLV.metadata(width: 1280, height: 720, fps: 30, videoBitrateKbps: 2500, codec: .h264, audio: nil)
        let values = try AMF0.decodeAll(data)
        XCTAssertEqual(values.first?.stringValue, "@setDataFrame")
        XCTAssertEqual(values[1].stringValue, "onMetaData")
        XCTAssertEqual(values[2]["width"]?.numberValue, 1280)
        XCTAssertEqual(values[2]["videocodecid"]?.numberValue, 7)
    }
}
