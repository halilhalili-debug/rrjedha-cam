import Foundation

/// Shkrues bajtësh. RTMP, FLV dhe AMF0 përdorin renditjen big-endian,
/// me përjashtim të ID-së së stream-it në kokën e chunk-ut (little-endian).
struct ByteWriter {
    private(set) var data: Data

    init(capacity: Int = 64) {
        data = Data()
        data.reserveCapacity(capacity)
    }

    mutating func writeUInt8(_ value: UInt8) {
        data.append(value)
    }

    mutating func writeUInt16(_ value: UInt16) {
        data.append(UInt8(truncatingIfNeeded: value >> 8))
        data.append(UInt8(truncatingIfNeeded: value))
    }

    mutating func writeUInt24(_ value: UInt32) {
        data.append(UInt8(truncatingIfNeeded: value >> 16))
        data.append(UInt8(truncatingIfNeeded: value >> 8))
        data.append(UInt8(truncatingIfNeeded: value))
    }

    mutating func writeInt24(_ value: Int32) {
        writeUInt24(UInt32(bitPattern: value) & 0x00FF_FFFF)
    }

    mutating func writeUInt32(_ value: UInt32) {
        data.append(UInt8(truncatingIfNeeded: value >> 24))
        data.append(UInt8(truncatingIfNeeded: value >> 16))
        data.append(UInt8(truncatingIfNeeded: value >> 8))
        data.append(UInt8(truncatingIfNeeded: value))
    }

    mutating func writeUInt32LE(_ value: UInt32) {
        data.append(UInt8(truncatingIfNeeded: value))
        data.append(UInt8(truncatingIfNeeded: value >> 8))
        data.append(UInt8(truncatingIfNeeded: value >> 16))
        data.append(UInt8(truncatingIfNeeded: value >> 24))
    }

    mutating func writeUInt64(_ value: UInt64) {
        writeUInt32(UInt32(truncatingIfNeeded: value >> 32))
        writeUInt32(UInt32(truncatingIfNeeded: value))
    }

    mutating func writeDouble(_ value: Double) {
        writeUInt64(value.bitPattern)
    }

    mutating func write(_ other: Data) {
        data.append(other)
    }

    mutating func write(_ bytes: [UInt8]) {
        data.append(contentsOf: bytes)
    }
}

enum ByteReaderError: Error {
    case endOfData
}

/// Lexues bajtësh big-endian mbi një kopje [UInt8] (indekset nisin gjithmonë nga 0).
struct ByteReader {
    private let bytes: [UInt8]
    private(set) var position = 0

    init(_ data: Data) {
        bytes = [UInt8](data)
    }

    init(bytes: [UInt8]) {
        self.bytes = bytes
    }

    var remaining: Int { bytes.count - position }
    var isAtEnd: Bool { position >= bytes.count }

    private func require(_ count: Int) throws {
        if count < 0 || remaining < count { throw ByteReaderError.endOfData }
    }

    func peekUInt8() throws -> UInt8 {
        try require(1)
        return bytes[position]
    }

    mutating func readUInt8() throws -> UInt8 {
        try require(1)
        let value = bytes[position]
        position += 1
        return value
    }

    mutating func readUInt16() throws -> UInt16 {
        try require(2)
        let value = UInt16(bytes[position]) << 8 | UInt16(bytes[position + 1])
        position += 2
        return value
    }

    mutating func readUInt24() throws -> UInt32 {
        try require(3)
        let value = UInt32(bytes[position]) << 16 | UInt32(bytes[position + 1]) << 8 | UInt32(bytes[position + 2])
        position += 3
        return value
    }

    mutating func readUInt32() throws -> UInt32 {
        try require(4)
        var value: UInt32 = 0
        for i in 0..<4 { value = value << 8 | UInt32(bytes[position + i]) }
        position += 4
        return value
    }

    mutating func readUInt32LE() throws -> UInt32 {
        try require(4)
        var value: UInt32 = 0
        for i in (0..<4).reversed() { value = value << 8 | UInt32(bytes[position + i]) }
        position += 4
        return value
    }

    mutating func readUInt64() throws -> UInt64 {
        let high = UInt64(try readUInt32())
        let low = UInt64(try readUInt32())
        return high << 32 | low
    }

    mutating func readDouble() throws -> Double {
        Double(bitPattern: try readUInt64())
    }

    mutating func readBytes(_ count: Int) throws -> [UInt8] {
        try require(count)
        let slice = Array(bytes[position..<position + count])
        position += count
        return slice
    }

    mutating func skip(_ count: Int) throws {
        try require(count)
        position += count
    }
}

/// Orë monotone (sekonda), e pandikuar nga ndryshimi i orës së sistemit.
enum MonoClock {
    static var now: Double {
        Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000
    }
}

/// Mbështjellës i thjeshtë me kyç për vlera që lexohen nga disa radhë (queues).
final class Locked<Value> {
    private var value: Value
    private let lock = NSLock()

    init(_ value: Value) {
        self.value = value
    }

    func get() -> Value {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ newValue: Value) {
        lock.lock()
        value = newValue
        lock.unlock()
    }

    @discardableResult
    func mutate<T>(_ body: (inout Value) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}
