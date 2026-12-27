// Hegel runs on macOS and Linux only
#if os(macOS) || os(Linux)

import Foundation
import HegelTesting
import Testing

@testable import Bytes

/// Values in bytes against references that work on plain arrays, a byte at a time
@Suite("Values in bytes properties", .hegel)
struct DataValuesProperties {
    /// The bytes as a slice whose indices start at `skipped`. The byte after the slice shows if
    /// something reads past its end.
    static func slice(_ bytes: [UInt8], skipping skipped: Int) -> Data {
        (Data(count: skipped) + Data(bytes) + [7]).dropFirst(skipped).dropLast()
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

    /// An integer of one to eight bytes, at any offset and in either byte order, is the sum of its
    /// bytes by their place values. It is nil exactly when a byte is missing, or when it is too
    /// large for `Int`. The integer types give the same value.
    @Test(.hegel(testCases: 3_000))
    func integersAreTheirBytes() throws {
        try property(
            reaching: [
                "whole", "some bytes missing", "at the end", "in a slice", "too large",
                "not 1 to 8 bytes",
            ]
        ) { tc in
            let bytes = try tc.draw(.bytes(count: 0...20), named: "bytes")
            let skipped = try tc.draw(.int(in: 0...3), named: "skipped")
            let offset = try tc.draw(Self.offsets(size: bytes.count), named: "offset")
            let count = try tc.draw(
                .oneOf(.int(in: 0...9), Self.offsets(size: bytes.count)), named: "count")
            let order = try tc.draw(
                .element(of: [ByteOrder.bigEndian, .littleEndian]), named: "order")

            let data = Self.slice(bytes, skipping: skipped)
            let span = data.bytes
            let expected =
                (1...8).contains(count)
                ? Self.reference(bytes, at: offset, width: count, order) : nil
            let value = span.integer(at: offset, count: count, order: order)
            #expect(value == expected.flatMap(Int.init(exactly:)))
            switch count {
                case 1:
                    #expect(
                        span.integer(UInt8.self, at: offset, order: order)
                            == expected.map(UInt8.init))
                case 2:
                    #expect(
                        span.integer(Int16.self, at: offset, order: order)
                            == expected.map(Int16.init(truncatingIfNeeded:)))
                case 4:
                    #expect(
                        span.integer(UInt32.self, at: offset, order: order)
                            == expected.map(UInt32.init))
                case 8: #expect(span.integer(UInt64.self, at: offset, order: order) == expected)
                default: break
            }

            if value != nil {
                try tc.event("whole")
                if offset + count == bytes.count { try tc.event("at the end") }
                if skipped > 0 { try tc.event("in a slice") }
            } else if expected != nil {
                try tc.event("too large")
            } else if !(1...8).contains(count) {
                try tc.event("not 1 to 8 bytes")
            } else if bytes.indices.contains(offset) {
                try tc.event("some bytes missing")
            }
        }
    }

    static let encodings: Gen<String.Encoding> = .element(of: [
        .utf8, .isoLatin1, .macOSRoman, .windowsCP1252, .utf16, .utf16BigEndian, .utf16LittleEndian,
    ])

    /// What text in `.utf16` can start with: nothing, or the mark of a byte order
    static let marks: Gen<[UInt8]> = .element(of: [[], [0xFE, 0xFF], [0xFF, 0xFE]])

    /// Text written in any encoding reads back without the spaces around it, whatever bytes
    /// follow its NUL. In UTF-16, `Ā` (01 00) and `A` (00 41) put two zero bytes side by side
    /// that are not a NUL.
    /// Round trip: Foundation writes the text.
    @Test(.hegel(testCases: 2_000))
    func textReadsBack() throws {
        try property(
            reaching: ["ends at a NUL", "ends at the end", "zeros of two characters", "mark"]
        ) { tc in
            let encoding = try tc.draw(Self.encodings, named: "encoding")
            // The encodings with one byte for each character hold only the first two. None is a
            // space, so what is read back is the whole word.
            let isShort = [.isoLatin1, .macOSRoman, .windowsCP1252].contains(encoding)
            let word = try tc.draw(
                .string(of: .characters(isShort ? "Aé" : "AéĀ日😀"), count: 1...12), named: "word")
            let before = try tc.draw(.string(of: .characters(" \n"), count: 0...3), named: "before")
            let after = try tc.draw(.string(of: .characters(" \n"), count: 0...3), named: "after")
            let garbage = try tc.draw(.optional(.bytes(count: 0...9)), named: "garbage")
            let mark = try encoding == .utf16 ? tc.draw(Self.marks, named: "mark") : []
            let skipped = try tc.draw(.int(in: 0...3), named: "skipped")

            let written: String.Encoding =
                switch mark {
                    case [0xFF, 0xFE]: .utf16LittleEndian
                    default: encoding == .utf16 ? .utf16BigEndian : encoding
                }
            let text = try #require(
                (before + word + after + (garbage == nil ? "" : "\0")).data(using: written))
            let bytes = mark + text + (garbage ?? [])
            #expect(Self.slice(bytes, skipping: skipped).bytes.text(encoding: encoding) == word)

            try tc.event(garbage == nil ? "ends at the end" : "ends at a NUL")
            if !mark.isEmpty { try tc.event("mark") }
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

    /// The bytes of a span, one at a time and all together, are those of the array. A span starts
    /// with each of its own beginnings, and with nothing that differs or is longer.
    @Test(.hegel(testCases: 2_000))
    func bytesOfSpanAreThoseOfArray() throws {
        try property(
            reaching: [
                "inside", "outside", "starts with it", "differs", "too long", "zeros", "not zeros",
            ]
        ) { tc in
            // Mostly zeros, so that spans with only zeros occur
            let byte = Gen<UInt8>.element(of: [0, 0, 0, 0, 0, 0, 0, 7])
            let bytes = try tc.draw(.array(of: byte, count: 0...12), named: "bytes")
            let offset = try tc.draw(Self.offsets(size: bytes.count), named: "offset")
            let prefix = try tc.draw(
                .oneOf(
                    Gen<Int>.int(in: 0...bytes.count).map { Array(bytes.prefix($0)) },
                    .array(of: byte, count: 0...14)),
                named: "prefix")
            let skipped = try tc.draw(.int(in: 0...3), named: "skipped")

            let data = Self.slice(bytes, skipping: skipped)
            let span = data.bytes
            #expect(
                span.byte(at: offset)
                    == Self.reference(bytes, at: offset, width: 1, .bigEndian).map(UInt8.init))
            #expect(span.starts(with: prefix) == bytes.starts(with: prefix))
            #expect(span.isZero == (bytes == [UInt8](repeating: 0, count: bytes.count)))
            #expect([UInt8](copying: span) == bytes)

            try tc.event(bytes.indices.contains(offset) ? "inside" : "outside")
            try tc.event(span.isZero ? "zeros" : "not zeros")
            try tc.event(
                prefix.count > bytes.count
                    ? "too long" : span.starts(with: prefix) ? "starts with it" : "differs")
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
            let bytes =
                try tc.draw(Self.marks, named: "mark")
                + tc.draw(.array(of: byte, count: 0...24), named: "bytes")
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
                    case .utf16BigEndian: Self.referenceText(bytes, .bigEndian)
                    case .utf16LittleEndian: Self.referenceText(bytes, .littleEndian)
                    case .utf16 where bytes.starts(with: [0xFF, 0xFE]):
                        Self.referenceText(Array(bytes.dropFirst(2)), .littleEndian)
                    case .utf16:
                        Self.referenceText(
                            Array(bytes.dropFirst(bytes.starts(with: [0xFE, 0xFF]) ? 2 : 0)),
                            .bigEndian)
                    // On Linux, Foundation stops the program for no bytes in Windows-1252
                    default: start.isEmpty ? nil : String(data: start, encoding: encoding)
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
