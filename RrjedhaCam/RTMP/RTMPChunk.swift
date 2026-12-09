import Foundation

/// Llojet e mesazheve RTMP që përdorim.
enum RTMPMessageType {
    static let setChunkSize: UInt8 = 1
    static let abort: UInt8 = 2
    static let acknowledgement: UInt8 = 3
    static let userControl: UInt8 = 4
    static let windowAckSize: UInt8 = 5
    static let setPeerBandwidth: UInt8 = 6
    static let audio: UInt8 = 8
    static let video: UInt8 = 9
    static let dataAMF3: UInt8 = 15
    static let commandAMF3: UInt8 = 17
    static let dataAMF0: UInt8 = 18
    static let commandAMF0: UInt8 = 20
}

/// ID-të e chunk stream-eve që përdor klienti.
enum RTMPChunkStream {
    static let control: UInt32 = 2
    static let command: UInt32 = 3
    static let audio: UInt32 = 4
    static let data: UInt32 = 5
    static let video: UInt32 = 6
}

struct RTMPMessage: Equatable {
    var typeId: UInt8
    var streamId: UInt32
    var timestamp: UInt32
    var payload: Data
}

/// Ndan mesazhet në chunk-e. Çdo mesazh nis me kokë të plotë (fmt 0), kështu që
/// mesazhet janë të pavarura nga njëri-tjetri dhe mund të hidhen nga radha e dërgimit
/// (p.sh. kur rrjeti është i mbingarkuar) pa prishur gjendjen e chunk stream-it te serveri.
struct RTMPChunkWriter {
    var chunkSize: Int = 128

    func encode(_ message: RTMPMessage, chunkStreamId csid: UInt32) -> Data {
        let payload = message.payload
        let total = payload.count
        let size = max(chunkSize, 1)
        let extended = message.timestamp >= 0x00FF_FFFF
        let chunkCount = max(1, (total + size - 1) / size)
        var w = ByteWriter(capacity: total + 18 + chunkCount * 8)

        Self.writeBasicHeader(&w, fmt: 0, csid: csid)
        w.writeUInt24(extended ? 0x00FF_FFFF : message.timestamp)
        w.writeUInt24(UInt32(total))
        w.writeUInt8(message.typeId)
        w.writeUInt32LE(message.streamId)
        if extended { w.writeUInt32(message.timestamp) }

        var offset = 0
        var isFirst = true
        while isFirst || offset < total {
            if !isFirst {
                Self.writeBasicHeader(&w, fmt: 3, csid: csid)
                if extended { w.writeUInt32(message.timestamp) }
            }
            isFirst = false
            let count = min(size, total - offset)
            if count > 0 {
                let start = payload.startIndex + offset
                w.write(payload[start..<(start + count)])
            }
            offset += count
        }
        return w.data
    }

    static func writeBasicHeader(_ w: inout ByteWriter, fmt: UInt8, csid: UInt32) {
        if csid >= 2 && csid <= 63 {
            w.writeUInt8(fmt << 6 | UInt8(csid))
        } else if csid >= 64 && csid <= 319 {
            w.writeUInt8(fmt << 6)
            w.writeUInt8(UInt8(csid - 64))
        } else {
            let value = csid - 64
            w.writeUInt8(fmt << 6 | 1)
            w.writeUInt8(UInt8(truncatingIfNeeded: value))
            w.writeUInt8(UInt8(truncatingIfNeeded: value >> 8))
        }
    }
}

enum RTMPChunkError: Error {
    case messageTooLarge
    case invalidChunkSize
}

/// Lexon chunk-et që vijnë nga serveri dhe i bashkon në mesazhe të plota.
final class RTMPChunkReader {
    private(set) var chunkSize = 128
    private var buffer: [UInt8] = []
    private var readPosition = 0

    private struct StreamState {
        var timestamp: UInt32 = 0
        var delta: UInt32 = 0
        var length = 0
        var typeId: UInt8 = 0
        var streamId: UInt32 = 0
        var hasExtendedTimestamp = false
        var payload: [UInt8] = []
    }

    private var states: [UInt32: StreamState] = [:]
    private static let maxMessageSize = 16 * 1024 * 1024

    func append(_ data: Data) {
        buffer.append(contentsOf: data)
    }

    /// Kthen mesazhin e radhës të plotë, ose nil nëse duhen më shumë bajtë.
    func nextMessage() throws -> RTMPMessage? {
        while true {
            switch try parseChunk() {
            case .needMoreData:
                compact()
                return nil
            case .partial:
                continue
            case .message(let message):
                try applyProtocolControl(message)
                return message
            }
        }
    }

    private enum ParseResult {
        case needMoreData
        case partial
        case message(RTMPMessage)
    }

    private func applyProtocolControl(_ message: RTMPMessage) throws {
        let bytes = [UInt8](message.payload)
        if message.typeId == RTMPMessageType.setChunkSize, bytes.count >= 4 {
            let size = (UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3])) & 0x7FFF_FFFF
            guard size >= 1 else { throw RTMPChunkError.invalidChunkSize }
            chunkSize = Int(min(size, 0x00FF_FFFF))
        } else if message.typeId == RTMPMessageType.abort, bytes.count >= 4 {
            let csid = UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3])
            states[csid]?.payload.removeAll()
        }
    }

    private func compact() {
        if readPosition > 0 {
            buffer.removeFirst(readPosition)
            readPosition = 0
        }
    }

    private func u24(_ p: Int) -> UInt32 {
        UInt32(buffer[p]) << 16 | UInt32(buffer[p + 1]) << 8 | UInt32(buffer[p + 2])
    }

    private func u32(_ p: Int) -> UInt32 {
        UInt32(buffer[p]) << 24 | UInt32(buffer[p + 1]) << 16 | UInt32(buffer[p + 2]) << 8 | UInt32(buffer[p + 3])
    }

    private func u32le(_ p: Int) -> UInt32 {
        UInt32(buffer[p]) | UInt32(buffer[p + 1]) << 8 | UInt32(buffer[p + 2]) << 16 | UInt32(buffer[p + 3]) << 24
    }

    private func parseChunk() throws -> ParseResult {
        let available = buffer.count
        var p = readPosition
        guard p < available else { return .needMoreData }

        // Koka bazë (1–3 bajtë)
        let first = buffer[p]
        p += 1
        let fmt = Int(first >> 6)
        var csid = UInt32(first & 0x3F)
        if csid == 0 {
            guard p < available else { return .needMoreData }
            csid = 64 + UInt32(buffer[p])
            p += 1
        } else if csid == 1 {
            guard p + 1 < available else { return .needMoreData }
            csid = 64 + UInt32(buffer[p]) + UInt32(buffer[p + 1]) * 256
            p += 2
        }

        // Koka e mesazhit (11 / 7 / 3 / 0 bajtë)
        let headerSizes = [11, 7, 3, 0]
        let headerSize = headerSizes[fmt]
        guard p + headerSize <= available else { return .needMoreData }

        var state = states[csid] ?? StreamState()
        var timestampField: UInt32 = 0
        if fmt <= 2 {
            timestampField = u24(p)
        }
        if fmt <= 1 {
            state.length = Int(u24(p + 3))
            state.typeId = buffer[p + 6]
            guard state.length <= Self.maxMessageSize else { throw RTMPChunkError.messageTooLarge }
        }
        if fmt == 0 {
            state.streamId = u32le(p + 7)
        }
        p += headerSize

        let hasExtended = fmt <= 2 ? (timestampField == 0x00FF_FFFF) : state.hasExtendedTimestamp
        var extendedValue: UInt32 = 0
        if hasExtended {
            guard p + 4 <= available else { return .needMoreData }
            extendedValue = u32(p)
            p += 4
        }

        if fmt != 3 {
            // fmt 0/1/2 nisin gjithmonë një mesazh të ri.
            state.payload.removeAll(keepingCapacity: true)
        }
        let startsNewMessage = state.payload.isEmpty
        switch fmt {
        case 0:
            state.timestamp = hasExtended ? extendedValue : timestampField
            state.delta = 0
        case 1, 2:
            state.delta = hasExtended ? extendedValue : timestampField
            state.timestamp = state.timestamp &+ state.delta
        default:
            if startsNewMessage {
                state.timestamp = state.timestamp &+ state.delta
            }
        }
        state.hasExtendedTimestamp = hasExtended

        let needed = min(chunkSize, max(0, state.length - state.payload.count))
        guard p + needed <= available else { return .needMoreData }
        if needed > 0 {
            state.payload.append(contentsOf: buffer[p..<(p + needed)])
        }
        p += needed
        readPosition = p

        if state.payload.count >= state.length {
            let message = RTMPMessage(typeId: state.typeId,
                                      streamId: state.streamId,
                                      timestamp: state.timestamp,
                                      payload: Data(state.payload))
            state.payload.removeAll(keepingCapacity: false)
            states[csid] = state
            return .message(message)
        }
        states[csid] = state
        return .partial
    }
}
