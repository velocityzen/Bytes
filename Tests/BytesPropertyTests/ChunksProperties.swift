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
        /// For a segment of a JPEG file, the number of filling bytes before its marker
        var filling = 0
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
        // One read of a header has 16 bytes, so the marker can be in the first read or a later one
        let filling: Gen<Int> =
            layout == .jpeg
            ? .oneOf(.element(of: [0]), .int(in: 1...50), .element(of: [12, 13, 14, 15, 16, 30]))
            : .element(of: [0])
        return Hegel.zip(.element(of: names(layout)), .bytes(count: 0...9), .bool(), filling)
            .map { Part(name: $0, content: $1, isLong: $2, filling: $3) }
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
            case .jpeg:
                Array(repeating: 0xFF, count: part.filling) + name.suffix(2)
                    + number(count + 2, 2, .bigEndian) + part.content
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
                "open end of ebml", "long filling before a marker",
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
            let isUnknown = isOpen && [.iso, .caf, .jpeg, .ebml].contains(layout)
            #expect(
                chunks.map(\.statedSize)
                    == parts.dropLast().map(\.content.count)
                    + (parts.isEmpty ? [] : [isUnknown ? nil : last.count]))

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
            if parts.contains(where: { $0.filling > 13 }) {
                try tc.event("long filling before a marker")
            }
            if layout == .riff, parts.dropLast().contains(where: { $0.content.count % 2 == 1 }) {
                try tc.event("odd length")
            }
        }
    }

    /// The start of a file has the first chunks of the whole file, wherever it ends. Only the last
    /// one can be incomplete. It then has the start of its content, and its stated size tells how
    /// many bytes are missing.
    /// Metamorphic: the list of the whole file.
    @Test(.hegel(testCases: 4_000))
    func startOfFileHasTheFirstChunks() throws {
        try property(
            reaching: [
                "ends in a content", "ends in a header", "ends between chunks", "is complete",
                "is damage without the option",
            ]
        ) { tc in
            let layout = try tc.draw(.element(of: Self.layouts), named: "layout")
            let parts = try tc.draw(.array(of: Self.part(layout), count: 1...5), named: "parts")
            let written = parts.enumerated().map { index, part in
                Self.write(part, layout, isLast: index == parts.count - 1, isOpen: false)
            }
            let bytes = Array(written.joined())
            let end = try tc.draw(.int(in: 0...bytes.count), named: "end")

            let whole = try ByteSection(ByteReader(bytes)).chunks(layout: layout).get()
            let start = ByteSection(ByteReader(Array(bytes.prefix(end))))
            let chunks = try start.chunks(layout: layout, canEndEarly: true).get()

            #expect(chunks.map(\.name) == whole.prefix(chunks.count).map(\.name))
            #expect(chunks.map(\.statedSize) == whole.prefix(chunks.count).map(\.statedSize))
            let contents = try chunks.map { try $0.content.readAll().get() }
            #expect(contents.dropLast() == parts.map(\.content).prefix(max(0, chunks.count - 1)))
            let last = parts[max(0, chunks.count - 1)].content
            #expect(last.starts(with: contents.last ?? []))

            // Where each chunk starts and ends in the file
            let ends = written.reduce(into: [0]) { ends, part in
                ends.append(ends.last! + part.count)
            }
            #expect(chunks.count >= ends.dropFirst().count { $0 <= end })
            #expect(chunks.count <= ends.dropLast().count { $0 < end })

            // The search for one chunk gives the same content as the list
            let name = try tc.draw(.element(of: Self.names(layout)), named: "wanted")
            let found = try start.chunk(named: name, layout: layout, canEndEarly: true).get()
            let index = chunks.firstIndex { $0.name == name }
            #expect(try found.map { try $0.readAll().get() } == index.map { contents[$0] })

            let isCut = chunks.last.map { $0.statedSize != $0.content.size } ?? false
            if isCut {
                try tc.event("ends in a content")
                let isDamage = layout != .riff && layout != .iff
                #expect(
                    start.chunks(layout: layout).map(\.count)
                        == (isDamage ? .failure(.damaged) : .success(chunks.count)))
                if isDamage { try tc.event("is damage without the option") }
            } else if end == bytes.count {
                try tc.event("is complete")
            } else {
                try tc.event(ends.contains(end) ? "ends between chunks" : "ends in a header")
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
                    // Up to 38 filling bytes, which can continue to the end of the file
                    case .jpeg:
                        Array(repeating: 0xFF, count: 1 + Int(edges[1]) % 39) + [edges[0]]
                            + length(2) + content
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
        var chunks: [(name: UInt32, content: [UInt8], statedSize: Int?)] = []
        /// The chunk after the last one has a length that is not valid
        var isDamaged = false
        var hasLongLength = false
        /// A `data` chunk without a length takes the rest of the file
        var hasOpenSound = false
        /// The file ends in the middle of the last chunk or of the header after it
        var isCut = false
    }

    struct Entry {
        var name: UInt64
        var header: Int
        /// The number of bytes in the content, or nil if no file can have such a header
        var length: UInt64?
        /// The length that the file states, or nil if the content continues to the end
        var stated: UInt64?
        var trailer = 0

        /// A chunk that has the length that the file states
        init(_ name: UInt64, _ header: Int, _ length: UInt64?, trailer: Int = 0) {
            (self.name, self.header, self.length) = (name, header, length)
            (self.stated, self.trailer) = (length, trailer)
        }

        /// A chunk that has a different length, because the stated one is unknown or too large
        init(_ name: UInt64, _ header: Int, actual: UInt64, stated: UInt64?, trailer: Int = 0) {
            self.init(name, header, actual, trailer: trailer)
            self.stated = stated
        }

        static let invalid = Entry(0, 0, nil)
    }

    /// The number of bytes in the shortest header of a layout
    static func shortest(_ layout: ChunkLayout) -> Int {
        [.caf: 12, .flac: 4, .jpeg: 2, .ebml: 2][layout] ?? 8
    }

    /// The chunk at the start of the bytes, or nil if the bytes end before its header does. The
    /// length can be larger than what is left.
    static func entry(_ bytes: [UInt8], _ layout: ChunkLayout) -> Entry? {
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
                    case 0: return Entry(name, 8, actual: rest(8), stated: nil)
                    case 1: return number(8, 8).map { Entry(name, 16, $0 < 16 ? nil : $0 - 16) }
                    default: return Entry(name, 8, first < 8 ? nil : first - 8)
                }
            case .png: return number(4, 4).map { Entry($0, 8, first, trailer: 4) }
            case .riff:
                let length = bytes[4..<8].reversed().reduce(UInt64(0)) { $0 * 256 + UInt64($1) }
                let next = bytes.dropFirst(8).prefix(4)
                let isOpen =
                    length == 0 && bytes.starts(with: "data".utf8) && next.count == 4
                    && next.contains { $0 < 0x20 || $0 > 0x7E }
                if isOpen || length == 0xFFFF_FFFF {
                    return Entry(first, 8, actual: rest(8), stated: nil)
                }
                return Entry(
                    first, 8, actual: min(length, rest(8)), stated: length,
                    trailer: Int(length % 2))
            case .iff:
                return number(4, 4).map {
                    Entry(first, 8, actual: min($0, rest(8)), stated: $0, trailer: Int($0 % 2))
                }
            case .midi: return number(4, 4).map { Entry(first, 8, $0) }
            case .icns: return number(4, 4).map { Entry(first, 8, $0 < 8 ? nil : $0 - 8) }
            case .caf:
                return number(4, 8).map { length in
                    length == .max
                        ? Entry(first, 12, actual: rest(12), stated: nil)
                        // The other negative numbers
                        : Entry(first, 12, length > UInt64(Int64.max) ? nil : length)
                }
            case .flac:
                return number(1, 3).map {
                    Entry(UInt64(bytes[0] % 128), 4, $0, trailer: bytes[0] < 128 ? 0 : bytes.count)
                }
            case .jpeg:
                let filling = bytes.prefix { $0 == 0xFF }.count
                guard filling > 0 else { return .invalid }
                guard filling < bytes.count else { return nil }
                let name = 0xFF00 + UInt64(bytes[filling])
                if name == 0xFF01 || 0xFFD0...0xFFD9 ~= name { return Entry(name, filling + 1, 0) }
                return number(filling + 1, 2).map { length in
                    name == 0xFFDA
                        ? Entry(name, filling + 3, actual: rest(filling + 3), stated: nil)
                        : Entry(name, filling + 3, length < 2 ? nil : length - 2)
                }
            case .ebml:
                guard let idWidth = width(0), idWidth <= 4 else { return .invalid }
                guard idWidth < bytes.count, let name = number(0, idWidth) else { return nil }
                guard let width = width(idWidth) else { return .invalid }
                return number(idWidth, width).map { marked in
                    let limit = UInt64(1) << (7 * width)
                    let header = idWidth + width
                    return marked - limit == limit - 1
                        ? Entry(name, header, actual: rest(header), stated: nil)
                        : Entry(name, header, marked - limit)
                }
        }
    }

    /// The chunks that the documentation of each layout describes, read a byte at a time.
    static func reference(
        _ bytes: [UInt8], _ layout: ChunkLayout, from start: Int, canEndEarly: Bool
    ) -> Listing {
        guard start >= 0 else {
            return Listing(isDamaged: true)
        }
        var listing = Listing()
        var rest = Array(bytes.dropFirst(start))
        while rest.count >= shortest(layout) {
            let entry = entry(rest, layout)
            let isMissing = entry.map { ($0.length ?? 0) > UInt64(rest.count - $0.header) } ?? true
            listing.isCut = canEndEarly && isMissing
            if entry == nil, canEndEarly {
                return listing
            }
            guard let entry, let length = entry.length, canEndEarly || !isMissing else {
                listing.isDamaged = true
                return listing
            }
            listing.hasLongLength =
                listing.hasLongLength || layout == .iso && entry.header == 16
            listing.hasOpenSound =
                listing.hasOpenSound
                || layout == .riff && length > 0
                    && rest.starts(with: Array("data\0\0\0\0".utf8))
            rest.removeFirst(entry.header)
            let content = Array(rest.prefix(Int(clamping: length)))
            listing.chunks.append(
                (UInt32(entry.name), content, entry.stated.map { Int(clamping: $0) }))
            rest = Array(rest.dropFirst(content.count + entry.trailer))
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
            ]
                + Self.layouts.flatMap {
                    ["\($0) damaged", "\($0) not damaged"]
                        // These two permit a long last chunk also without the option
                        + ($0 == .riff || $0 == .iff ? [] : ["\($0) cut"])
                }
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
            let canEndEarly = try tc.draw(.bool(), named: "can end early")

            let file = ByteSection(ByteReader(bytes))
            let expected = Self.reference(bytes, layout, from: start, canEndEarly: canEndEarly)
            let match = expected.chunks.firstIndex { $0.name == name.code }
            if !canEndEarly {
                // The functions without the option give the same results
                #expect(
                    file.chunks(layout: layout, from: start).map { $0.map(\.name) }
                        == file.chunks(layout: layout, from: start, canEndEarly: false)
                        .map { $0.map(\.name) })
                #expect(
                    file.chunk(named: name, layout: layout, from: start).map(\.?.size)
                        == file.chunk(
                            named: name, layout: layout, from: start, canEndEarly: false
                        ).map(\.?.size))
            }

            let all = file.chunks(layout: layout, from: start, canEndEarly: canEndEarly)
            switch all {
                case .success(let chunks):
                    #expect(!expected.isDamaged)
                    #expect(chunks.map(\.name.code) == expected.chunks.map(\.name))
                    #expect(
                        try chunks.map { try $0.content.readAll().get() }
                            == expected.chunks.map(\.content))
                    #expect(chunks.map(\.statedSize) == expected.chunks.map(\.statedSize))
                case .failure(let error):
                    #expect(expected.isDamaged)
                    #expect(error == .damaged)
            }

            let until = file.chunks(
                layout: layout, from: start, canEndEarly: canEndEarly, until: { $0.name == name })
            let found = file.chunk(
                named: name, layout: layout, from: start, canEndEarly: canEndEarly)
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
            if expected.isCut { try tc.event("\(layout) cut") }
            if start < 0 { try tc.event("before the start") }
            if start > size { try tc.event("after the end") }
            if expected.hasLongLength { try tc.event("64-bit length") }
            if expected.hasOpenSound { try tc.event("sound without a length") }
        }
    }
}

#endif
