import Foundation

/// Një çift çelës/vlerë brenda një objekti AMF (ruan renditjen).
struct AMFEntry: Equatable {
    var key: String
    var value: AMFValue

    init(_ key: String, _ value: AMFValue) {
        self.key = key
        self.value = value
    }
}

/// Vlerat AMF0 që na duhen për komandat RTMP dhe metadata-t.
indirect enum AMFValue: Equatable {
    case number(Double)
    case boolean(Bool)
    case string(String)
    case object([AMFEntry])
    case null
    case undefined
    case ecmaArray([AMFEntry])
    case strictArray([AMFValue])
    case date(Double)

    var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    var numberValue: Double? {
        if case .number(let value) = self { return value }
        return nil
    }

    subscript(key: String) -> AMFValue? {
        switch self {
        case .object(let entries), .ecmaArray(let entries):
            return entries.first(where: { $0.key == key })?.value
        default:
            return nil
        }
    }
}

enum AMFError: Error {
    case unsupportedMarker(UInt8)
    case malformed
    case tooDeep
}

/// Kodues/dekodues AMF0 (Action Message Format, version 0).
enum AMF0 {
    enum Marker: UInt8 {
        case number = 0x00
        case boolean = 0x01
        case string = 0x02
        case object = 0x03
        case null = 0x05
        case undefined = 0x06
        case reference = 0x07
        case ecmaArray = 0x08
        case objectEnd = 0x09
        case strictArray = 0x0A
        case date = 0x0B
        case longString = 0x0C
        case xmlDocument = 0x0F
        case typedObject = 0x10
    }

    // MARK: Kodimi

    static func encode(_ values: [AMFValue]) -> Data {
        var writer = ByteWriter(capacity: 256)
        for value in values {
            encode(value, into: &writer)
        }
        return writer.data
    }

    static func encode(_ value: AMFValue, into w: inout ByteWriter) {
        switch value {
        case .number(let number):
            w.writeUInt8(Marker.number.rawValue)
            w.writeDouble(number)
        case .boolean(let flag):
            w.writeUInt8(Marker.boolean.rawValue)
            w.writeUInt8(flag ? 1 : 0)
        case .string(let text):
            let utf8 = Array(text.utf8)
            if utf8.count > 0xFFFF {
                w.writeUInt8(Marker.longString.rawValue)
                w.writeUInt32(UInt32(utf8.count))
            } else {
                w.writeUInt8(Marker.string.rawValue)
                w.writeUInt16(UInt16(utf8.count))
            }
            w.write(utf8)
        case .object(let entries):
            w.writeUInt8(Marker.object.rawValue)
            writeEntries(entries, into: &w)
        case .null:
            w.writeUInt8(Marker.null.rawValue)
        case .undefined:
            w.writeUInt8(Marker.undefined.rawValue)
        case .ecmaArray(let entries):
            w.writeUInt8(Marker.ecmaArray.rawValue)
            w.writeUInt32(UInt32(entries.count))
            writeEntries(entries, into: &w)
        case .strictArray(let items):
            w.writeUInt8(Marker.strictArray.rawValue)
            w.writeUInt32(UInt32(items.count))
            for item in items {
                encode(item, into: &w)
            }
        case .date(let milliseconds):
            w.writeUInt8(Marker.date.rawValue)
            w.writeDouble(milliseconds)
            w.writeUInt16(0) // zona kohore (e papërdorur)
        }
    }

    private static func writeEntries(_ entries: [AMFEntry], into w: inout ByteWriter) {
        for entry in entries {
            let key = Array(entry.key.utf8.prefix(0xFFFF))
            w.writeUInt16(UInt16(key.count))
            w.write(key)
            encode(entry.value, into: &w)
        }
        w.writeUInt16(0)
        w.writeUInt8(Marker.objectEnd.rawValue)
    }

    // MARK: Dekodimi

    static func decodeAll(_ data: Data) throws -> [AMFValue] {
        var reader = ByteReader(data)
        var values: [AMFValue] = []
        while !reader.isAtEnd {
            values.append(try decode(&reader, depth: 0))
        }
        return values
    }

    static func decode(_ r: inout ByteReader, depth: Int) throws -> AMFValue {
        guard depth < 32 else { throw AMFError.tooDeep }
        let marker = try r.readUInt8()
        switch marker {
        case Marker.number.rawValue:
            return .number(try r.readDouble())
        case Marker.boolean.rawValue:
            return .boolean(try r.readUInt8() != 0)
        case Marker.string.rawValue:
            let length = Int(try r.readUInt16())
            return .string(try readString(&r, length: length))
        case Marker.object.rawValue:
            return .object(try readEntries(&r, depth: depth))
        case Marker.null.rawValue:
            return .null
        case Marker.undefined.rawValue:
            return .undefined
        case Marker.reference.rawValue:
            _ = try r.readUInt16()
            return .undefined
        case Marker.ecmaArray.rawValue:
            _ = try r.readUInt32() // numri i përafërt i elementeve
            return .ecmaArray(try readEntries(&r, depth: depth))
        case Marker.strictArray.rawValue:
            let count = Int(try r.readUInt32())
            var items: [AMFValue] = []
            items.reserveCapacity(min(count, 256))
            for _ in 0..<count {
                items.append(try decode(&r, depth: depth + 1))
            }
            return .strictArray(items)
        case Marker.date.rawValue:
            let milliseconds = try r.readDouble()
            _ = try r.readUInt16()
            return .date(milliseconds)
        case Marker.longString.rawValue, Marker.xmlDocument.rawValue:
            let length = Int(try r.readUInt32())
            return .string(try readString(&r, length: length))
        case Marker.typedObject.rawValue:
            let nameLength = Int(try r.readUInt16())
            _ = try readString(&r, length: nameLength)
            return .object(try readEntries(&r, depth: depth))
        default:
            throw AMFError.unsupportedMarker(marker)
        }
    }

    private static func readString(_ r: inout ByteReader, length: Int) throws -> String {
        let bytes = try r.readBytes(length)
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func readEntries(_ r: inout ByteReader, depth: Int) throws -> [AMFEntry] {
        var entries: [AMFEntry] = []
        while true {
            let keyLength = Int(try r.readUInt16())
            if keyLength == 0, try r.peekUInt8() == Marker.objectEnd.rawValue {
                _ = try r.readUInt8()
                break
            }
            let key = try readString(&r, length: keyLength)
            let value = try decode(&r, depth: depth + 1)
            entries.append(AMFEntry(key, value))
        }
        return entries
    }
}
