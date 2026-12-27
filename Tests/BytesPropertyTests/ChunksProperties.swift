// Hegel runs on macOS and Linux only
#if os(macOS) || os(Linux)

import Foundation
import HegelTesting
import Testing

@testable import Bytes

@Suite("Chunks properties", .hegel)
struct ChunksProperties {
    struct Part: Sendable {
        var name: ChunkName
        var content: [UInt8]
        /// For a box or an element, its length in the longer form
        var isLong: Bool
    }

    static let layouts: [ChunkLayout] = [
        .iso, .riff, .iff, .png, .caf, .midi, .icns, .jpeg, .flac, .ebml,
    ]

    /// Names that a layout can have. Some layouts have numbers as names.
    static func names(_ layout: ChunkLayout) -> [ChunkName] {
        switch layout {
            case .jpeg: [0xFFE1, 0xFFDB, 0xFFC0].map(ChunkName.init(code:))
            case .flac: [0, 4, 126].map(ChunkName.init(code:))
            case .ebml: [0xEC, 0x4286, 0x2A_D7B1, 0x1654_AE6B].map(ChunkName.init(code:))
            default: ["moov", "\u{A9}nam", "id3 ", ChunkName(code: 0x6100_62FF)]
        }
    }

    static func part(_ layout: ChunkLayout) -> Gen<Part> {
        Hegel.zip(.element(of: names(layout)), .bytes(count: 0...9), .bool())
            .map { Part(name: $0, content: $1, isLong: $2) }
    }

    static func number(_ value: Int, _ width: Int, _ order: ByteOrder) -> [UInt8] {
        let bytes = (0..<width).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
        return order == .littleEndian ? bytes : bytes.reversed()
    }

    /// A number in Matroska, in which the first set bit of the first byte tells the width
    static func variable(_ value: Int, _ width: Int) -> [UInt8] {
        number(value + 1 << (7 * width), width, .bigEndian)
    }

    static func write(_ part: Part, _ layout: ChunkLayout, isLast: Bool, isOpen: Bool) -> [UInt8] {
        let name = number(Int(part.name.code), 4, .bigEndian)
        let count = part.content.count
        let isOpen = isLast && isOpen
        return switch layout {
            case .iso where isOpen: [0, 0, 0, 0] + name + part.content
            case .iso where part.isLong:
                [0, 0, 0, 1] + name + number(count + 16, 8, .bigEndian) + part.content
            case .iso: number(count + 8, 4, .bigEndian) + name + part.content
            case .png: number(count, 4, .bigEndian) + name + part.content + [1, 2, 3, 4]
            case .riff, .iff:
                name + number(count, 4, layout == .riff ? .littleEndian : .bigEndian) + part.content
                    // The last chunk can lack its filling
                    + (count % 2 == 1 && !isOpen ? [0] : [])
            case .caf: name + number(isOpen ? -1 : count, 8, .bigEndian) + part.content
            case .midi: name + number(count, 4, .bigEndian) + part.content
            case .icns: name + number(count + 8, 4, .bigEndian) + part.content
            // A marker without a length and three filling bytes, then the image until the end
            case .jpeg where isOpen:
                [0xFF, 0xD0, 0xFF, 0xFF, 0xFF, 0xFF, 0xDA, 0, 3] + part.content
            case .jpeg: name.suffix(2) + number(count + 2, 2, .bigEndian) + part.content
            case .flac:
                [name[3] | (isLast ? 0x80 : 0)] + number(count, 3, .bigEndian) + part.content
                    // The sound looks like one more block
                    + (isLast ? [4, 0, 0, 0] : [])
            case .ebml:
                name.drop { $0 == 0 }
                    // With all bits set, the length is unknown
                    + (isOpen
                        ? variable(1 << 14 - 1, 2) : variable(count, part.isLong ? 8 : 1))
                    + part.content
        }
    }

    /// Chunks written one after another in any layout read back with their names and contents,
    /// after any start and before any filling that is shorter than a header. A search ends at the
    /// first with the name.
    @Test(.hegel(testCases: 4_000))
    func chunksReadBack() throws {
        try property(
            reaching: [
                "long box", "odd length", "filling", "found", "not found", "cut",
                "open end of iso", "open end of caf", "open end of jpeg", "open end of flac",
                "open end of ebml",
            ]
        ) { tc in
            let layout = try tc.draw(
                .element(of: Self.layouts), named: "layout")
            var parts = try tc.draw(
                .array(of: Self.part(layout), count: 0...6), named: "parts")
            let start = try tc.draw(.int(in: 0...5), named: "start")
            let isOpen = try tc.draw(.bool(), named: "is open")
            // Fewer bytes than the shortest header are not a chunk
            let filling =
                isOpen ? 0 : try tc.draw(.int(in: 0...Self.shortest(layout) - 1), named: "filling")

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

            if layout == .jpeg, isOpen, !parts.isEmpty {
                parts[parts.count - 1].name = ChunkName(code: 0xFFDA)
                parts.insert(
                    Part(name: ChunkName(code: 0xFFD0), content: [], isLong: false),
                    at: parts.count - 1)
            }
            let chunks = try file.chunks(layout: layout, from: start).get()
            #expect(chunks.map(\.name) == parts.map(\.name))
            let contents =
                parts.dropLast().map(\.content) + (parts.isEmpty ? [] : [last.dropLast(cut)])
            #expect(try chunks.map { try $0.content.readAll().get() } == contents)

            let wanted = try tc.draw(
                .element(of: Self.names(layout).prefix(2) + ["none"]), named: "wanted")
            let found = try file.chunk(named: wanted, layout: layout, from: start).get()
            #expect(
                try found.map { try $0.readAll().get() }
                    == zip(parts, contents).first { $0.0.name == wanted }?.1)

            try tc.event(found == nil ? "not found" : "found")
            if filling > 0 { try tc.event("filling") }
            if cut > 0 { try tc.event("cut") }
            if layout == .iso, parts.dropLast().contains(where: \.isLong) {
                try tc.event("long box")
            }
            if isOpen, !parts.isEmpty { try tc.event("open end of \(layout)") }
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
        let intact = part(layout).map { write($0, layout, isLast: false, isOpen: false) }
        // Markers with and without a length, block types, and the widths of Matroska numbers
        let edge = Gen<UInt8>.oneOf(
            .element(of: [0, 1, 0x04, 0x08, 0x10, 0x40, 0x80, 0x84, 0xD0, 0xD9, 0xDA, 0xEC, 0xFF]),
            .integer(in: 0...255))
        let damaged: Gen<[UInt8]> = Hegel.zip(length, name, content, .array(of: edge, count: 2...2))
            .map { length, name, content, edges in
                let name = name.unicodeScalars.map { UInt8($0.value) }
                let length = { number(length, $0, layout == .riff ? .littleEndian : .bigEndian) }
                return switch layout {
                    case .iso, .png: length(4) + name + content
                    case .riff, .iff, .midi, .icns: name + length(4) + content
                    // The content can start with a long length
                    case .caf: name + (edges[0] < 0x80 ? length(8) : []) + content
                    case .jpeg: [0xFF, edges[0]] + length(2) + content
                    case .flac: [edges[0]] + length(3) + content
                    case .ebml: edges + content
                }
            }
        // An interrupted recording, in which the sound or another chunk follows the zero length
        let sound = Gen<[UInt8]>.bytes(count: 0...12).map { Array("data\0\0\0\0".utf8) + $0 }
        let chunk = Gen.oneOf(
            layout == .riff ? [intact, damaged, sound] : [intact, damaged, .bytes(count: 0...12)])
        return Gen<[[UInt8]]>.array(of: chunk, count: 0...5).map { Array($0.joined()) }
    }

    struct Listing {
        var chunks: [(name: UInt32, content: [UInt8])] = []
        /// The chunk after the last one has a length that is not valid
        var isDamaged = false
        var hasLongLength = false
        /// A `data` chunk without a length takes the rest of the file
        var hasOpenSound = false
    }

    /// The number of bytes in the shortest header of a layout
    static func shortest(_ layout: ChunkLayout) -> Int {
        [.caf: 12, .flac: 4, .jpeg: 2, .ebml: 2][layout] ?? 8
    }

    /// The chunk at the start of the bytes, or nil if its header is not valid. The length can be
    /// larger than what is left.
    static func entry(_ bytes: [UInt8], _ layout: ChunkLayout) -> (
        name: UInt64, header: Int, length: UInt64, trailer: Int
    )? {
        /// The bytes at a place added up by their place values
        func number(_ start: Int, _ width: Int) -> UInt64? {
            start + width <= bytes.count
                ? bytes[start..<start + width].reduce(0) { $0 * 256 + UInt64($1) } : nil
        }
        /// The width of a Matroska number that starts with a byte
        func width(_ start: Int) -> Int? {
            [0x80, 0x40, 0x20, 0x10, 8, 4, 2, 1].firstIndex { bytes[start] >= $0 }.map { $0 + 1 }
        }
        let first = number(0, 4) ?? 0
        let rest = { UInt64(bytes.count - $0) }
        switch layout {
            case .iso:
                guard let name = number(4, 4) else { return nil }
                switch first {
                    case 0: return (name, 8, rest(8), 0)
                    case 1:
                        guard let length = number(8, 8), length >= 16 else { return nil }
                        return (name, 16, length - 16, 0)
                    default: return first < 8 ? nil : (name, 8, first - 8, 0)
                }
            case .png: return number(4, 4).map { ($0, 8, first, 4) }
            case .riff:
                let length = bytes[4..<8].reversed().reduce(UInt64(0)) { $0 * 256 + UInt64($1) }
                let next = bytes.dropFirst(8).prefix(4)
                let isOpen =
                    length == 0 && bytes.starts(with: "data".utf8) && next.count == 4
                    && next.contains { $0 < 0x20 || $0 > 0x7E }
                let content = isOpen ? rest(8) : min(length, rest(8))
                return (first, 8, content, isOpen ? 0 : Int(content % 2))
            case .iff:
                return number(4, 4).map { min($0, rest(8)) }.map { (first, 8, $0, Int($0 % 2)) }
            case .midi: return number(4, 4).map { (first, 8, $0, 0) }
            case .icns: return number(4, 4).flatMap { $0 < 8 ? nil : (first, 8, $0 - 8, 0) }
            case .caf: return number(4, 8).map { (first, 12, $0 == .max ? rest(12) : $0, 0) }
            case .flac:
                return number(1, 3).map {
                    (UInt64(bytes[0] % 128), 4, $0, bytes[0] < 128 ? 0 : bytes.count)
                }
            case .jpeg:
                let filling = bytes.prefix(16).prefix { $0 == 0xFF }.count
                guard filling > 0, filling < min(16, bytes.count) else { return nil }
                let name = 0xFF00 + UInt64(bytes[filling])
                if name == 0xFF01 || 0xFFD0...0xFFD9 ~= name { return (name, filling + 1, 0, 0) }
                guard filling + 3 <= 16, let length = number(filling + 1, 2) else { return nil }
                if name == 0xFFDA { return (name, filling + 3, rest(filling + 3), 0) }
                return length < 2 ? nil : (name, filling + 3, length - 2, 0)
            case .ebml:
                guard let idWidth = width(0), idWidth <= 4, idWidth < bytes.count,
                    let name = number(0, idWidth), let width = width(idWidth),
                    let marked = number(idWidth, width)
                else { return nil }
                let limit = UInt64(1) << (7 * width)
                let header = idWidth + width
                let length = marked - limit
                return (name, header, length == limit - 1 ? rest(header) : length, 0)
        }
    }

    /// The chunks that the documentation of each layout describes, read a byte at a time.
    static func reference(_ bytes: [UInt8], _ layout: ChunkLayout, from start: Int) -> Listing {
        guard start >= 0 else {
            return Listing(isDamaged: true)
        }
        var listing = Listing()
        var rest = Array(bytes.dropFirst(start))
        while rest.count >= shortest(layout) {
            guard let (name, header, length, trailer) = entry(rest, layout),
                length <= UInt64(rest.count - header)
            else {
                listing.isDamaged = true
                return listing
            }
            listing.hasLongLength = listing.hasLongLength || layout == .iso && header == 16
            listing.hasOpenSound =
                listing.hasOpenSound
                || layout == .riff && length > 0
                    && rest.starts(with: Array("data\0\0\0\0".utf8))
            rest.removeFirst(header)
            listing.chunks.append((UInt32(name), Array(rest.prefix(Int(length)))))
            rest = Array(rest.dropFirst(Int(length) + trailer))
        }
        return listing
    }

    /// Damaged chunks at any offset give the chunks before the damage or an error, never a crash
    /// or bytes from another place.
    /// Safety. Differential: a parser that follows the documentation of each layout.
    @Test(.hegel(testCases: 10_000))
    func damagedChunksGiveChunksOrAnError() throws {
        try property(
            reaching: [
                "found before the damage", "before the start", "after the end", "64-bit length",
                "sound without a length",
            ] + Self.layouts.flatMap { ["\($0) damaged", "\($0) not damaged"] }
        ) { tc in
            let layout = try tc.draw(
                .element(of: Self.layouts), named: "layout")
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
            let name = try tc.draw(
                .element(of: ["data"] + Self.names(layout).prefix(2)), named: "wanted")

            let file = ByteSection(ByteReader(bytes))
            let expected = Self.reference(bytes, layout, from: start)
            let match = expected.chunks.firstIndex { $0.name == name.code }

            let all = file.chunks(layout: layout, from: start)
            switch all {
                case .success(let chunks):
                    #expect(!expected.isDamaged)
                    #expect(chunks.map(\.name.code) == expected.chunks.map(\.name))
                    #expect(
                        try chunks.map { try $0.content.readAll().get() }
                            == expected.chunks.map(\.content))
                case .failure(let error):
                    #expect(expected.isDamaged)
                    #expect(error == .damaged)
            }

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

            try tc.event("\(layout) \(expected.isDamaged ? "damaged" : "not damaged")")
            if start < 0 { try tc.event("before the start") }
            if start > size { try tc.event("after the end") }
            if expected.hasLongLength { try tc.event("64-bit length") }
            if expected.hasOpenSound { try tc.event("sound without a length") }
        }
    }
}

#endif
