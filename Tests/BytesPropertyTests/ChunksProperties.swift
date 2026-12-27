// Hegel runs on macOS and Linux only
#if os(macOS) || os(Linux)

import Foundation
import HegelTesting
import Testing

@testable import Bytes

@Suite("Chunks properties", .hegel)
struct ChunksProperties {
    struct Part: Sendable {
        var name: String
        var content: [UInt8]
        /// For a box, its length in the longer form
        var isLong: Bool
    }

    static let part: Gen<Part> = Hegel.zip(
        .element(of: ["moov", "©nam", "id3 ", "a\0b\u{FF}"]), .bytes(count: 0...9), .bool()
    ).map { Part(name: $0, content: $1, isLong: $2) }

    static let parts: Gen<[Part]> = .array(of: part, count: 0...6)

    static func number(_ value: Int, _ width: Int, _ order: ByteOrder) -> [UInt8] {
        let bytes = (0..<width).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
        return order == .littleEndian ? bytes : bytes.reversed()
    }

    static func write(_ part: Part, _ layout: ChunkLayout, isLast: Bool, isOpen: Bool) -> [UInt8] {
        let name = part.name.unicodeScalars.map { UInt8($0.value) }
        let count = part.content.count
        return switch layout {
            case .iso where isLast && isOpen: [0, 0, 0, 0] + name + part.content
            case .iso where part.isLong:
                [0, 0, 0, 1] + name + number(count + 16, 8, .bigEndian) + part.content
            case .iso: number(count + 8, 4, .bigEndian) + name + part.content
            case .png: number(count, 4, .bigEndian) + name + part.content + [1, 2, 3, 4]
            case .riff, .iff:
                name + number(count, 4, layout == .riff ? .littleEndian : .bigEndian) + part.content
                    // The last chunk can lack its filling
                    + (count % 2 == 1 && !(isLast && isOpen) ? [0] : [])
        }
    }

    /// Chunks written one after another in any layout read back with their names and contents,
    /// after any start and before up to seven bytes of filling. A search ends at the first
    /// with the name.
    @Test(.hegel(testCases: 2_000))
    func chunksReadBack() throws {
        try property(
            reaching: [
                "long box", "open end", "odd length", "filling", "found", "not found", "cut",
            ]
        ) { tc in
            let layout = try tc.draw(
                .element(of: [ChunkLayout.iso, .riff, .iff, .png]), named: "layout")
            let parts = try tc.draw(Self.parts, named: "parts")
            let start = try tc.draw(.int(in: 0...5), named: "start")
            let isOpen = try tc.draw(.bool(), named: "is open")
            let filling = isOpen ? 0 : try tc.draw(.int(in: 0...7), named: "filling")

            let written = parts.enumerated().flatMap { index, part in
                Self.write(part, layout, isLast: index == parts.count - 1, isOpen: isOpen)
            }
            // Bytes that the last chunk lacks, though it still claims them
            let last = parts.last?.content ?? []
            let isCut = (layout == .riff || layout == .iff) && isOpen && !last.isEmpty
            let cut = isCut ? try tc.draw(.int(in: 0...last.count), named: "cut") : 0
            let bytes =
                [UInt8](repeating: 5, count: start) + written.dropLast(cut)
                + Array(repeating: 0, count: filling)
            let file = ByteSection(ByteReader(bytes))

            let chunks = try file.chunks(layout: layout, from: start).get()
            #expect(chunks.map(\.name.text) == parts.map(\.name))
            let contents =
                parts.dropLast().map(\.content) + (parts.isEmpty ? [] : [last.dropLast(cut)])
            #expect(try chunks.map { try $0.content.readAll().get() } == contents)

            let wanted = try tc.draw(.element(of: ["moov", "©nam", "none"]), named: "wanted")
            let name = try #require(ChunkName(wanted))
            let found = try file.chunk(named: name, layout: layout, from: start).get()
            #expect(
                try found.map { try $0.readAll().get() }
                    == zip(parts, contents).first { $0.0.name == wanted }?.1)

            try tc.event(found == nil ? "not found" : "found")
            if filling > 0 { try tc.event("filling") }
            if cut > 0 { try tc.event("cut") }
            if layout == .iso, parts.dropLast().contains(where: \.isLong) {
                try tc.event("long box")
            }
            if layout == .iso, isOpen, !parts.isEmpty { try tc.event("open end") }
            if layout == .riff, parts.dropLast().contains(where: { $0.content.count % 2 == 1 }) {
                try tc.event("odd length")
            }
        }
    }

    /// Chunks as a damaged file can hold them. Some are intact, so that the damage is not always at
    /// the start. The others have a length around the size of a header, around the bytes that are
    /// left, or around the limits of 32 and 64 bits.
    static func damagedChunks(_ layout: ChunkLayout) -> Gen<[UInt8]> {
        // Zero and one have a meaning of their own in some layouts
        let length = Gen<Int>.oneOf(
            .element(of: [0, 1]), .int(in: 0...24),
            .element(of: [7, 8, 9, 15, 16, 17, 0x7FFF_FFFF, 0x8000_0000, 0xFFFF_FFFF]))
        let name = Gen<String>.element(of: ["moov", "data", "\u{A9}nam", "a\0b\u{FF}"])
        let longLength = Gen<Int>.element(of: [0, 15, 16, 17, 20, 24, .max, .min, -1])
        let content = Gen<[UInt8]>.oneOf(
            .bytes(count: 0...12), longLength.map { number($0, 8, .bigEndian) + [1, 2, 3, 4] })
        let isNameFirst = layout == .riff || layout == .iff
        let intact = part.map { write($0, layout, isLast: false, isOpen: false) }
        let damaged: Gen<[UInt8]> = Hegel.zip(length, name, content).map { length, name, content in
            let length = number(length, 4, layout == .riff ? .littleEndian : .bigEndian)
            let name = name.unicodeScalars.map { UInt8($0.value) }
            return (isNameFirst ? name + length : length + name) + content
        }
        // An interrupted recording, in which the sound or another chunk follows the zero length
        let sound = Gen<[UInt8]>.bytes(count: 0...12).map { Array("data\0\0\0\0".utf8) + $0 }
        let chunk = Gen.oneOf(layout == .riff ? [intact, damaged, sound] : [intact, damaged])
        return Gen<[[UInt8]]>.array(of: chunk, count: 0...5).map { Array($0.joined()) }
    }

    struct Listing {
        var chunks: [(name: String, content: [UInt8])] = []
        /// The chunk after the last one has a length that is not valid
        var isDamaged = false
        var hasLongLength = false
        /// A `data` chunk without a length takes the rest of the file
        var hasOpenSound = false
    }

    /// The chunks that the documentation of each layout describes, read a byte at a time.
    static func reference(_ bytes: [UInt8], _ layout: ChunkLayout, from start: Int) -> Listing {
        guard start >= 0 else {
            return Listing(isDamaged: true)
        }
        var listing = Listing()
        var rest = bytes.dropFirst(start)
        while rest.count >= 8 {
            let fields = [rest.prefix(4), rest.dropFirst(4).prefix(4)]
            let isNameFirst = layout == .riff || layout == .iff
            let digits = Array(fields[isNameFirst ? 1 : 0])
            var length = (layout == .riff ? digits.reversed() : digits)
                .reduce(UInt64(0)) { $0 * 256 + UInt64($1) }
            var after = rest.dropFirst(8)
            var trailer = 0
            switch layout {
                case .iso where length == 0: length = UInt64(after.count)
                case .iso:
                    var header = UInt64(8)
                    if length == 1 {
                        header = 16
                        length =
                            after.count < 8
                            ? 0 : after.prefix(8).reduce(0) { $0 * 256 + UInt64($1) }
                        after = after.dropFirst(8)
                    }
                    guard length >= header else {
                        listing.isDamaged = true
                        return listing
                    }
                    length -= header
                    listing.hasLongLength = listing.hasLongLength || header == 16
                case .png: trailer = 4
                case .riff, .iff:
                    let next = after.prefix(4)
                    if layout == .riff, length == 0, fields[0].elementsEqual("data".utf8),
                        next.count == 4, next.contains(where: { $0 < 0x20 || $0 > 0x7E })
                    {
                        length = UInt64(after.count)
                        listing.hasOpenSound = true
                    }
                    length = min(length, UInt64(after.count))
                    trailer = Int(length % 2)
            }
            guard length <= UInt64(after.count) else {
                listing.isDamaged = true
                return listing
            }
            let name = String(
                String.UnicodeScalarView(fields[isNameFirst ? 0 : 1].map { Unicode.Scalar($0) }))
            listing.chunks.append((name, Array(after.prefix(Int(length)))))
            rest = after.dropFirst(Int(length) + trailer)
        }
        return listing
    }

    /// Damaged chunks at any offset give the chunks before the damage or an error, never a crash
    /// or bytes from another place.
    /// Safety. Differential: a parser that follows the documentation of each layout.
    @Test(.hegel(testCases: 3_000))
    func damagedChunksGiveChunksOrAnError() throws {
        try property(
            reaching: [
                "damaged", "not damaged", "found before the damage", "before the start",
                "after the end", "64-bit length", "sound without a length",
            ]
        ) { tc in
            let layout = try tc.draw(
                .element(of: [ChunkLayout.iso, .riff, .iff, .png]), named: "layout")
            let bytes = try tc.draw(Self.damagedChunks(layout), named: "bytes")
            let size = bytes.count
            let edges = [
                size - 8, size - 7, size, size + 1, .max, -1, -8, .min, .min + 1, .min + size,
            ]
            // Half of the cases start at the first chunk, because only those read many chunks
            let start = try tc.draw(
                .oneOf(
                    .element(of: [0]), .oneOf(.int(in: 0...size), .element(of: edges), .int())),
                named: "start")
            let wanted = try tc.draw(.element(of: ["moov", "data", "©nam"]), named: "wanted")

            let file = ByteSection(ByteReader(bytes))
            let expected = Self.reference(bytes, layout, from: start)
            let match = expected.chunks.firstIndex { $0.name == wanted }

            let all = file.chunks(layout: layout, from: start)
            switch all {
                case .success(let chunks):
                    #expect(!expected.isDamaged)
                    #expect(chunks.map(\.name.text) == expected.chunks.map(\.name))
                    #expect(
                        try chunks.map { try $0.content.readAll().get() }
                            == expected.chunks.map(\.content))
                case .failure(let error):
                    #expect(expected.isDamaged)
                    #expect(error == .damaged)
            }

            let name = try #require(ChunkName(wanted))
            let until = file.chunks(layout: layout, from: start, until: { $0.name == name })
            let found = file.chunk(named: name, layout: layout, from: start)
            if let match {
                // Damage after the chunk does not matter, because nothing reads it
                #expect(try until.get().count == match + 1)
                #expect(
                    try found.get().map { try $0.readAll().get() }
                        == expected.chunks[match].content)
                if expected.isDamaged { try tc.event("found before the damage") }
            } else {
                #expect(until.map(\.count) == all.map(\.count))
                #expect(found.map { $0 == nil } == all.map { _ in true })
            }

            try tc.event(expected.isDamaged ? "damaged" : "not damaged")
            if start < 0 { try tc.event("before the start") }
            if start > size { try tc.event("after the end") }
            if expected.hasLongLength { try tc.event("64-bit length") }
            if expected.hasOpenSound { try tc.event("sound without a length") }
        }
    }
}

#endif
