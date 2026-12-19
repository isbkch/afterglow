import Foundation
import zlib

enum SEGBError: Error, Equatable, Sendable {
    case unsupported(String)
    case malformed(String)
}

struct FocusEvent: Equatable, Sendable {
    let bundleID: String
    let time: Date
    let isStart: Bool
}

/// Decoder for Biome's SEGB v2 segment files and their protobuf App.InFocus payloads.
enum SEGB {
    static let headerSize = 32

    static func crc32(_ bytes: [UInt8]) -> UInt32 {
        crc32(bytes[...])
    }

    static func crc32(_ bytes: ArraySlice<UInt8>) -> UInt32 {
        bytes.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress, buffer.count > 0 else { return 0 }
            return UInt32(truncatingIfNeeded: zlib.crc32(0, base, uInt(buffer.count)))
        }
    }

    static func decodeSegment(_ data: Data) throws -> [FocusEvent] {
        let bytes = [UInt8](data)

        if bytes.count >= 56, bytes[52] == 0x53, bytes[53] == 0x45, bytes[54] == 0x47, bytes[55] == 0x42 {
            throw SEGBError.unsupported("SEGB v1 segment is not supported")
        }
        guard bytes.count >= headerSize else {
            throw SEGBError.malformed("segment shorter than the 32-byte header")
        }
        guard bytes[0] == 0x53, bytes[1] == 0x45, bytes[2] == 0x47, bytes[3] == 0x42 else {
            throw SEGBError.unsupported("segment does not start with SEGB")
        }

        let declaredCount = readUInt32(bytes, at: 4)
        let fittingCount = (bytes.count - headerSize) / 16
        let count = min(Int(declaredCount), fittingCount)

        var entries: [(endOffset: UInt32, state: UInt32)] = []
        entries.reserveCapacity(count)
        for k in 0..<count {
            let entryOffset = bytes.count - 16 * (k + 1)
            let endOffset = readUInt32(bytes, at: entryOffset)
            guard endOffset != 0 else { continue }
            let state = readUInt32(bytes, at: entryOffset + 4)
            entries.append((endOffset, state))
        }
        // Entries point at absolute ends relative to byte 32; sorting restores record order
        // whichever direction the table was written in.
        entries.sort { $0.endOffset < $1.endOffset }

        var events: [FocusEvent] = []
        var intactRecords = 0
        var cursor = headerSize
        for entry in entries {
            let recordEnd = headerSize + Int(entry.endOffset)
            guard recordEnd <= bytes.count, recordEnd >= cursor + 8 else { continue }
            let payload = bytes[(cursor + 8)..<recordEnd]
            let nextCursor = min((recordEnd + 3) & ~3, bytes.count)
            if entry.state == 1 {
                let storedCRC = readUInt32(bytes, at: cursor)
                if storedCRC == crc32(payload) {
                    intactRecords += 1
                    if let event = decodePayload(payload) { events.append(event) }
                }
            }
            cursor = nextCursor
        }
        // Intact records that all fail to decode mean the payload changed, not that nothing happened.
        // A handful can legitimately be system overlays, which are skipped too.
        if events.isEmpty, intactRecords >= 20 {
            throw SEGBError.unsupported("App.InFocus records are in an unknown format")
        }
        return events
    }

    static func decodePayload(_ bytes: ArraySlice<UInt8>) -> FocusEvent? {
        var index = bytes.startIndex
        let end = bytes.endIndex
        var kind: UInt64?
        var startFlag: UInt64?
        var timestampBits: UInt64?
        var bundleIDBytes: ArraySlice<UInt8>?

        while index < end {
            guard let (key, nextIndex) = readVarint(bytes, from: index, end: end) else { return nil }
            index = nextIndex
            let fieldNumber = key >> 3
            let wireType = key & 7
            guard fieldNumber != 0 else { return nil }

            switch wireType {
            case 0:
                guard let (value, after) = readVarint(bytes, from: index, end: end) else { return nil }
                index = after
                switch fieldNumber {
                case 2: kind = value
                case 3: startFlag = value
                default: break
                }
            case 1:
                guard end - index >= 8 else { return nil }
                let value = readUInt64(bytes, at: index)
                index += 8
                if fieldNumber == 4 { timestampBits = value }
            case 2:
                guard let (length, after) = readVarint(bytes, from: index, end: end) else { return nil }
                index = after
                guard length <= UInt64(end - index) else { return nil }
                let size = Int(length)
                if fieldNumber == 6 { bundleIDBytes = bytes[index..<(index + size)] }
                index += size
            case 5:
                guard end - index >= 4 else { return nil }
                index += 4
            default:
                return nil
            }
        }

        guard kind == 1,
              let startFlag, startFlag == 0 || startFlag == 1,
              let timestampBits,
              let bundleIDBytes
        else { return nil }
        guard let bundleID = String(bytes: bundleIDBytes, encoding: .utf8), !bundleID.isEmpty else { return nil }
        let seconds = Double(bitPattern: timestampBits)
        guard seconds.isFinite else { return nil }
        return FocusEvent(
            bundleID: bundleID,
            time: Date(timeIntervalSinceReferenceDate: seconds),
            isStart: startFlag == 1)
    }

    private static func readUInt32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | UInt32(bytes[offset + 1]) << 8
            | UInt32(bytes[offset + 2]) << 16
            | UInt32(bytes[offset + 3]) << 24
    }

    private static func readUInt64(_ bytes: ArraySlice<UInt8>, at offset: Int) -> UInt64 {
        var value: UInt64 = 0
        for k in 0..<8 {
            value |= UInt64(bytes[offset + k]) << UInt64(8 * k)
        }
        return value
    }

    private static func readVarint(_ bytes: ArraySlice<UInt8>, from start: Int, end: Int) -> (UInt64, Int)? {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        var index = start
        while index < end {
            guard shift < 64 else { return nil }
            let byte = bytes[index]
            let low = UInt64(byte & 0x7F)
            if shift == 63 && low > 1 { return nil }
            result |= low << shift
            index += 1
            if byte & 0x80 == 0 { return (result, index) }
            shift += 7
        }
        return nil
    }
}
