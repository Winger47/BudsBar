import Foundation

/// One message to or from the earbuds.
///
/// Wire layout (offsets in bytes, N = payload length):
///
///     0   "HEAD"
///     4   UInt16 LE  body length = 8 + N
///     6   UInt16 BE  opcode            <- big-endian, unlike every other field
///     8   UInt8      type              (0x80 request, 0x20 response)
///     9   UInt8      result
///     10  UInt16 LE  N
///     12  UInt16 LE  sequence
///     14  payload
///     14+N  UInt32 LE  CRC-32 of bytes 0..<14+N
///     18+N  "TAIL"
public struct Frame: Equatable {
    public var opcode: UInt16
    public var type: UInt8
    public var result: UInt8
    public var sequence: UInt16
    public var payload: [UInt8]

    public init(opcode: UInt16, type: UInt8 = 0x80, result: UInt8 = 0,
                sequence: UInt16 = 0, payload: [UInt8] = []) {
        self.opcode = opcode
        self.type = type
        self.result = result
        self.sequence = sequence
        self.payload = payload
    }

    /// Bluetooth LE already delivers whole messages, so it carries only the 8-byte core
    /// header and the payload, without HEAD, body length, checksum and TAIL.
    public func encodedForLowEnergy() -> [UInt8] {
        let full = encoded()
        return Array(full[6..<(Frame.headerSize + payload.count)])
    }

    public init?(lowEnergy b: [UInt8]) {
        guard b.count >= 8, b.count == 8 + (Int(b[4]) | Int(b[5]) << 8) else { return nil }
        self.init(opcode: UInt16(b[0]) << 8 | UInt16(b[1]), type: b[2], result: b[3],
                  sequence: UInt16(b[6]) | UInt16(b[7]) << 8, payload: Array(b[8...]))
    }

    static let head = Array("HEAD".utf8)
    static let tail = Array("TAIL".utf8)
    static let headerSize = 14
    static let overhead = 22
    /// Largest payload we accept. A corrupt length must not make us buffer forever.
    static let maxPayload = 4096

    public func encoded() -> [UInt8] {
        precondition(payload.count <= Frame.maxPayload, "payload too large")
        var out = Frame.head
        out.appendLE(UInt16(8 + payload.count))
        out.append(UInt8(opcode >> 8))
        out.append(UInt8(opcode & 0xFF))
        out.append(type)
        out.append(result)
        out.appendLE(UInt16(payload.count))
        out.appendLE(sequence)
        out += payload
        let crc = crc32(out[...])
        out.appendLE(UInt16(crc & 0xFFFF))
        out.appendLE(UInt16(crc >> 16))
        out += Frame.tail
        return out
    }
}

/// Turns a byte stream into frames.
///
/// RFCOMM is a stream, not a message queue: one callback may hold half a frame, or three.
/// On a bad header we skip one byte and look for the next "HEAD", so one bad frame
/// cannot take down the connection.
///
/// Real earbuds send trailers that do not match our CRC, so the trailer is not used to
/// reject frames. A frame needs "HEAD" and two length fields that agree. Bluetooth has
/// its own integrity check underneath, so this layer does not have to repeat it.
public struct FrameParser {
    private var buffer: [UInt8] = []
    public private(set) var rejectedFrames = 0
    /// Describes the first trailer that differed from ours, for diagnostics.
    public private(set) var trailerNote: String?

    public init() {}

    public mutating func feed<S: Sequence>(_ bytes: S) -> [Frame] where S.Element == UInt8 {
        buffer.append(contentsOf: bytes)
        var frames: [Frame] = []

        while alignToHead(), buffer.count >= Frame.headerSize {
            let bodyLength = Int(le16(4))
            let payloadLength = Int(le16(10))
            guard bodyLength == payloadLength + 8, payloadLength <= Frame.maxPayload else {
                reject()
                continue
            }
            let total = Frame.overhead + payloadLength
            guard buffer.count >= total else { break } // wait for the rest

            let crcAt = Frame.headerSize + payloadLength
            let received = UInt32(le16(crcAt)) | UInt32(le16(crcAt + 2)) << 16
            let expected = crc32(buffer[0..<crcAt])
            let tail = Array(buffer[(crcAt + 4)..<total])
            if trailerNote == nil, received != expected || tail != Frame.tail {
                trailerNote = "checksum 0x\(String(received, radix: 16)), "
                    + "ours 0x\(String(expected, radix: 16)), "
                    + "tail \(tail == Frame.tail ? "ok" : "\(tail)")"
            }
            frames.append(Frame(opcode: UInt16(buffer[6]) << 8 | UInt16(buffer[7]),
                                type: buffer[8], result: buffer[9], sequence: le16(12),
                                payload: Array(buffer[Frame.headerSize..<crcAt])))
            buffer.removeFirst(total)
        }
        return frames
    }

    private mutating func reject() {
        rejectedFrames += 1
        buffer.removeFirst()
    }

    /// Drops bytes before the next (possibly partial) "HEAD". False when nothing is left.
    private mutating func alignToHead() -> Bool {
        var start = 0
        while start < buffer.count {
            let n = min(Frame.head.count, buffer.count - start)
            if buffer[start..<(start + n)].elementsEqual(Frame.head[0..<n]) { break }
            start += 1
        }
        buffer.removeFirst(start)
        return !buffer.isEmpty
    }

    private func le16(_ i: Int) -> UInt16 { UInt16(buffer[i]) | UInt16(buffer[i + 1]) << 8 }
}

/// Standard CRC-32 (the zlib/PNG one). Frames are tiny, so no lookup table is needed.
public func crc32(_ bytes: ArraySlice<UInt8>) -> UInt32 {
    var crc: UInt32 = 0xFFFF_FFFF
    for byte in bytes {
        crc ^= UInt32(byte)
        for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 == 1 ? 0xEDB8_8320 : 0) }
    }
    return ~crc
}

private extension Array where Element == UInt8 {
    mutating func appendLE(_ v: UInt16) {
        append(UInt8(v & 0xFF))
        append(UInt8(v >> 8))
    }
}
