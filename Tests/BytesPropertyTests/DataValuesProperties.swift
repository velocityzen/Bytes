// Hegel runs on macOS and Linux only
#if os(macOS) || os(Linux)

import Foundation
import HegelTesting
import Testing

@testable import Bytes

/// Values in bytes against references that work on plain arrays, a byte at a time
@Suite("Values in bytes properties", .hegel)
struct DataValuesProperties {
    /// The bytes as a slice whose indices start at `skipped`
    static func slice(_ bytes: [UInt8], skipping skipped: Int) -> Data {
        (Data(count: skipped) + Data(bytes)).dropFirst(skipped)
    }

    static func offsets(size: Int) -> Gen<Int> {
        .oneOf(
            .int(in: 0...size),
            .element(of: [size - 1, size - 2, size - 4, size - 8, size + 1, -1, .max, .min]),
            .int())
    }

    /// The bytes at an offset added up by their place values, or nil when some are missing
    static func reference(_ bytes: [UInt8], at offset: Int, width: Int, _ order: ByteOrder)
        -> UInt64?
    {
        let places = (0..<width).map { offset.addingReportingOverflow($0) }
        guard places.allSatisfy({ !$0.overflow && bytes.indices.contains($0.partialValue) }) else {
            return nil
        }
        let ordered = places.map { bytes[$0.partialValue] }
        return (order == .bigEndian ? ordered : ordered.reversed())
            .reduce(0) { $0 * 256 + UInt64($1) }
    }

    /// An integer of any width, at any offset and in either byte order, is the sum of its
    /// bytes by their place values. It is nil exactly when a byte is missing.
    @Test(.hegel(testCases: 2_000))
    func integersAreTheirBytes() throws {
        try property(reaching: ["whole", "some bytes missing", "at the end", "in a slice"]) { tc in
            let bytes = try tc.draw(.bytes(count: 0...20), named: "bytes")
            let skipped = try tc.draw(.int(in: 0...3), named: "skipped")
            let offset = try tc.draw(Self.offsets(size: bytes.count), named: "offset")
            let width = try tc.draw(.element(of: [1, 2, 4, 8]), named: "width")
            let order = try tc.draw(
                .element(of: [ByteOrder.bigEndian, .littleEndian]), named: "order")

            let data = Self.slice(bytes, skipping: skipped)
            let value: UInt64? =
                switch width {
                    case 1:
                        data.bytes.integer(UInt8.self, at: offset, order: order).map(UInt64.init)
                    case 2:
                        data.bytes.integer(UInt16.self, at: offset, order: order).map(UInt64.init)
                    case 4:
                        data.bytes.integer(UInt32.self, at: offset, order: order).map(UInt64.init)
                    default: data.bytes.integer(UInt64.self, at: offset, order: order)
                }
            #expect(value == Self.reference(bytes, at: offset, width: width, order))

            if value == nil {
                if bytes.indices.contains(offset) { try tc.event("some bytes missing") }
            } else {
                try tc.event("whole")
                if offset + width == bytes.count { try tc.event("at the end") }
                if skipped > 0 { try tc.event("in a slice") }
            }
        }
    }

    /// One to eight bytes are one big-endian integer, and nil if it is too large for `Int`.
    /// Differential: the standard library reads the same bytes as hexadecimal digits.
    @Test(.hegel(testCases: 2_000))
    func bigEndianIntegerIsAllBytes() throws {
        try property(reaching: ["fits", "too large", "no bytes", "too many bytes"]) { tc in
            let bytes = try tc.draw(.bytes(count: 0...10), named: "bytes")
            let skipped = try tc.draw(.int(in: 0...3), named: "skipped")

            let digits = bytes.map { String($0 >> 4, radix: 16) + String($0 & 0xF, radix: 16) }
            let expected = bytes.count > 8 ? nil : Int(digits.joined(), radix: 16)
            #expect(Self.slice(bytes, skipping: skipped).bytes.bigEndianInteger == expected)

            if expected != nil {
                try tc.event("fits")
            } else {
                try tc.event(
                    bytes.isEmpty ? "no bytes" : bytes.count > 8 ? "too many bytes" : "too large")
            }
        }
    }

    static let encodings: Gen<TextEncoding> = .element(of: [
        .utf8, .latin1, .macRoman, .utf16(.bigEndian), .utf16(.littleEndian),
    ])

    static func encode(_ text: String, _ encoding: TextEncoding) -> [UInt8] {
        switch encoding {
            case .utf8: Array(text.utf8)
            case .latin1: text.unicodeScalars.map { UInt8($0.value) }
            case .macRoman: text.data(using: .macOSRoman).map(Array.init) ?? []
            case .utf16(let order):
                text.utf16.flatMap { unit in
                    let bytes = [UInt8(unit >> 8), UInt8(unit & 0xFF)]
                    return order == .bigEndian ? bytes : bytes.reversed()
                }
        }
    }

    /// Text written in any encoding reads back without the spaces around it, whatever bytes
    /// follow its NUL. In UTF-16, `Ā` (01 00) and `A` (00 41) put two zero bytes side by side
    /// that are not a NUL.
    @Test(.hegel(testCases: 2_000))
    func textReadsBack() throws {
        try property(reaching: ["ends at a NUL", "ends at the end", "zeros of two characters"]) {
            tc in
            let encoding = try tc.draw(Self.encodings, named: "encoding")
            // Latin-1 and the Mac encoding hold only the first two. None is a space, so what is
            // read back is the whole word.
            let alphabet = [.latin1, .macRoman].contains(encoding) ? "Aé" : "AéĀ日😀"
            let word = try tc.draw(
                .string(of: .characters(alphabet), count: 1...12), named: "word")
            let before = try tc.draw(.string(of: .characters(" \n"), count: 0...3), named: "before")
            let after = try tc.draw(.string(of: .characters(" \n"), count: 0...3), named: "after")
            let garbage = try tc.draw(.optional(.bytes(count: 0...9)), named: "garbage")
            let skipped = try tc.draw(.int(in: 0...3), named: "skipped")

            let text = Self.encode(before + word + after, encoding)
            let end = garbage.map { Self.encode("\0", encoding) + $0 } ?? []
            #expect(
                Self.slice(text + end, skipping: skipped).bytes.text(encoding: encoding) == word)

            try tc.event(garbage == nil ? "ends at the end" : "ends at a NUL")
            if zip(text, text.dropFirst()).contains(where: { $0 == 0 && $1 == 0 }) {
                try tc.event("zeros of two characters")
            }
        }
    }

    /// A search for a byte gives the first place at or after the start that has the value, and
    /// nothing if the start is not inside the span
    @Test(.hegel(testCases: 2_000))
    func byteIsFoundAtItsFirstPlace() throws {
        try property(reaching: ["found", "found after another", "not found", "outside"]) { tc in
            // Two values make most bytes occur often
            let bytes = try tc.draw(
                .array(of: Gen<UInt8>.element(of: [0, 7]), count: 0...24), named: "bytes")
            let byte = try tc.draw(Gen<UInt8>.element(of: [0, 7]), named: "byte")
            let start = try tc.draw(Self.offsets(size: bytes.count), named: "start")
            let skipped = try tc.draw(.int(in: 0...3), named: "skipped")

            let data = Self.slice(bytes, skipping: skipped)
            let found = data.bytes.offset(of: byte, from: start)

            #expect(found == bytes.indices.first { $0 >= start && start >= 0 && bytes[$0] == byte })
            if !bytes.indices.contains(start) {
                try tc.event("outside")
            } else if let found {
                try tc.event(bytes[..<found].contains(byte) ? "found after another" : "found")
            } else {
                try tc.event("not found")
            }
        }
    }

    /// A field in a span has the same text as a copy of its bytes, and a field that is not inside
    /// the span has none
    @Test(.hegel(testCases: 2_000))
    func textOfFieldIsTextOfItsBytes() throws {
        try property(reaching: ["text", "no text", "outside"]) { tc in
            let encoding = try tc.draw(Self.encodings, named: "encoding")
            let byte = Gen<UInt8>.oneOf(
                .element(of: [0x41, 0x20, 0x00, 0xC3, 0xA9, 0xD8, 0xDC, 0xFF]),
                .integer(in: 0...255))
            let bytes = try tc.draw(.array(of: byte, count: 0...24), named: "bytes")
            let offset = try tc.draw(Self.offsets(size: bytes.count), named: "offset")
            let count = try tc.draw(Self.offsets(size: bytes.count), named: "count")
            let skipped = try tc.draw(.int(in: 0...3), named: "skipped")

            let data = Self.slice(bytes, skipping: skipped)
            let text = data.bytes.text(at: offset, count: count, encoding: encoding)

            let (end, overflows) = offset.addingReportingOverflow(count)
            guard offset >= 0, count >= 0, !overflows, end <= bytes.count else {
                #expect(text == nil)
                return try tc.event("outside")
            }
            #expect(text == Data(bytes[offset..<end]).bytes.text(encoding: encoding))
            try tc.event(text == nil ? "no text" : "text")
        }
    }

    /// The text in UTF-16 before the first NUL, as the standard library reads it.
    static func referenceText(_ bytes: [UInt8], _ order: ByteOrder) -> String? {
        let units = stride(from: 0, to: bytes.count - 1, by: 2).map { offset in
            let (first, second) = (UInt16(bytes[offset]), UInt16(bytes[offset + 1]))
            return order == .bigEndian ? first << 8 | second : second << 8 | first
        }
        let text = units.prefix { $0 != 0 }
        let isCut = text.count == units.count && !bytes.count.isMultiple(of: 2)
        return isCut ? nil : String(validating: text, as: UTF16.self)
    }

    /// Any bytes give either no text, or text that is not empty, holds no NUL and has no space
    /// at its ends. It is the text that Foundation reads from the bytes before the NUL, or in
    /// UTF-16 the text that the standard library reads from the units before it.
    @Test(.hegel(testCases: 2_000))
    func anyBytesGiveCleanTextOrNone() throws {
        try property(reaching: ["text", "no text"]) { tc in
            let encoding = try tc.draw(Self.encodings, named: "encoding")
            let byte = Gen<UInt8>.oneOf(
                .element(of: [0x41, 0x20, 0x00, 0xC3, 0xA9, 0xD8, 0xDC, 0xFF]),
                .integer(in: 0...255))
            let bytes = try tc.draw(.array(of: byte, count: 0...24), named: "bytes")
            let text = Data(bytes).bytes.text(encoding: encoding)

            if let text {
                #expect(!text.isEmpty)
                #expect(!text.unicodeScalars.contains("\0"))
                #expect(text.unicodeScalars.first?.properties.isWhitespace == false)
                #expect(text.unicodeScalars.last?.properties.isWhitespace == false)
            }
            let start = Data(bytes.prefix { $0 != 0 })
            let reference: String? =
                switch encoding {
                    case .utf8: String(data: start, encoding: .utf8)
                    case .latin1: String(data: start, encoding: .isoLatin1)
                    case .macRoman: String(data: start, encoding: .macOSRoman)
                    case .utf16(let order): Self.referenceText(bytes, order)
                }
            #expect(
                (text ?? "")
                    == (reference?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""),
                "\(encoding)")
            try tc.event(text == nil ? "no text" : "text")
        }
    }
}

#endif
