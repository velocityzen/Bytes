// Hegel runs on macOS and Linux only
#if os(macOS) || os(Linux)

import Foundation
import HegelTesting
import Testing

@testable import Bytes

/// Sections of one file against arrays of the same bytes and the budgets that they share
@Suite("Byte section properties", .hegel)
struct ByteSectionProperties {
    typealias Read = ByteReaderProperties.Read

    /// A section, the bytes that it must have, and the budget that pays for its reads
    struct Place {
        var section: ByteSection
        var bytes: [UInt8]
        var budget: Int
        /// The bytes are in memory, so a load has nothing to do
        var isInMemory: Bool
    }

    struct Model {
        var places: [Place]
        var budgets: [Int]

        init(_ reader: ByteReader, bytes: [UInt8], limit: Int, isInMemory: Bool) {
            places = [
                Place(
                    section: ByteSection(reader), bytes: bytes, budget: 0, isInMemory: isInMemory)
            ]
            budgets = [limit]
        }

        func place(_ tc: TestCase) throws -> Place {
            places[try tc.draw(.int(in: 0..<places.count), named: "place")]
        }

        /// The result of a read, which takes its cost from the budget if it succeeds.
        mutating func expect(
            _ read: Read, in place: Place, scan: Bool = false, _ tc: TestCase
        ) throws -> Result<[UInt8], ByteReaderError> {
            guard ByteReaderProperties.isInside(read, size: place.bytes.count) else {
                try tc.event(read.offset < -place.bytes.count ? "far before the start" : "outside")
                return .failure(.damaged)
            }
            let cost = max(scan ? read.count / 32 : read.count, 64)
            guard cost <= budgets[place.budget] else {
                try tc.event("over the limit")
                return .failure(.readLimitExceeded)
            }
            budgets[place.budget] -= cost
            try tc.event("read")
            if place.isInMemory { try tc.event("read in memory") }
            if place.budget > 0 { try tc.event("read with a limit of its own") }
            return .success(Array(place.bytes[read.offset..<read.offset + read.count]))
        }

        /// The read that is left if the section ends before the count does.
        static func cut(_ read: Read, in place: Place) -> Read {
            let size = place.bytes.count
            let isStartInside = (0...size).contains(read.offset)
            return Read(
                offset: read.offset,
                count: isStartInside ? min(read.count, size - read.offset) : read.count)
        }
    }

    static func read(_ place: Place, _ tc: TestCase) throws -> Read {
        try tc.draw(ByteReaderProperties.read(size: place.bytes.count), named: "read")
    }

    static let machine = StateMachine<Model>()
        .rule("read") { model, tc in
            let place = try model.place(tc)
            let read = try read(place, tc)
            let result = place.section.read(at: read.offset, count: read.count)
            let expected = try model.expect(read, in: place, tc)
            #expect(result == expected)
        }
        .rule("read up to") { model, tc in
            let place = try model.place(tc)
            let read = try read(place, tc)
            let result = place.section.read(at: read.offset, upTo: read.count)
            let expected = try model.expect(Model.cut(read, in: place), in: place, tc)
            #expect(result == expected)
        }
        .rule("scan") { model, tc in
            let place = try model.place(tc)
            let read = try read(place, tc)
            let result = place.section.scan(at: read.offset, upTo: read.count)
            let expected = try model.expect(Model.cut(read, in: place), in: place, scan: true, tc)
            #expect(result == expected)
        }
        .rule("decode") { model, tc in
            let place = try model.place(tc)
            let read = try read(place, tc)
            let result = place.section.decode(at: read.offset, upTo: read.count) { bytes in
                bytes.withUnsafeBytes(Array.init)
            }
            let expected = try model.expect(Model.cut(read, in: place), in: place, tc)
            #expect(result == expected)
        }
        .rule("decode the rest") { model, tc in
            let place = try model.place(tc)
            let offset = try read(place, tc).offset
            let result = place.section.decode(at: offset) { [UInt8](copying: $0) }
            let rest = Model.cut(Read(offset: offset, count: .max), in: place)
            let expected = try model.expect(rest, in: place, tc)
            #expect(result == expected)
        }
        .rule("decode all") { model, tc in
            let place = try model.place(tc)
            let result = place.section.decode { [UInt8](copying: $0) }
            let expected = try model.expect(
                Read(offset: 0, count: place.bytes.count), in: place, tc)
            #expect(result == expected)
        }
        .rule("integer") { model, tc in
            let place = try model.place(tc)
            let offset = try read(place, tc).offset
            let result = place.section.integer(UInt32.self, at: offset, order: .bigEndian)
            let expected = try model.expect(Read(offset: offset, count: 4), in: place, tc)
            #expect(result == expected.map { $0.reduce(0) { $0 * 256 + UInt32($1) } })
        }
        .rule("read all") { model, tc in
            let place = try model.place(tc)
            let result = place.section.readAll()
            let expected = try model.expect(
                Read(offset: 0, count: place.bytes.count), in: place, tc)
            #expect(result == expected)
        }
        .rule("part") { model, tc in
            let place = try model.place(tc)
            let read = try read(place, tc)
            let isInside = ByteReaderProperties.isInside(read, size: place.bytes.count)
            switch place.section.section(at: read.offset, count: read.count) {
                case .success(let section):
                    try #require(isInside)
                    let bytes = Array(place.bytes[read.offset..<read.offset + read.count])
                    model.add(section, bytes, like: place)
                case .failure(let error):
                    #expect(!isInside)
                    #expect(error == .damaged)
            }
        }
        .rule("rest") { model, tc in
            let place = try model.place(tc)
            let offset = try read(place, tc).offset
            let isInside = (0...place.bytes.count).contains(offset)
            switch place.section.section(from: offset) {
                case .success(let section):
                    try #require(isInside)
                    model.add(section, Array(place.bytes[offset...]), like: place)
                case .failure(let error):
                    #expect(!isInside)
                    #expect(error == .damaged)
            }
        }
        .rule("load") { model, tc in
            let place = try model.place(tc)
            let result = place.section.loaded()
            if place.isInMemory {
                // This has no cost, so it also works if nothing is left of the limit
                #expect(result.map(\.size) == .success(place.bytes.count))
                try tc.event("load of bytes in memory")
            } else {
                let expected = try model.expect(
                    Read(offset: 0, count: place.bytes.count), in: place, tc)
                #expect(result.map(\.size) == expected.map(\.count))
            }
            if case .success(let section) = result {
                model.add(section, place.bytes, like: place)
                model.places[model.places.count - 1].isInMemory = true
            }
        }
        .rule("limit") { model, tc in
            let place = try model.place(tc)
            let limit = try tc.draw(limits, named: "limit")
            model.add(place.section.limited(to: limit), place.bytes, like: place)
            model.budgets.append(limit)
            model.places[model.places.count - 1].budget = model.budgets.count - 1
        }
        .invariant("sizes") { model, _ in
            #expect(model.places.map(\.section.size) == model.places.map(\.bytes.count))
        }

    /// Around the least that a read costs, enough for a few reads, and enough for all
    static let limits: Gen<Int> = .oneOf(
        .element(of: [ByteReader.defaultLimit, 0, 63, 64, 65, 128]), .int(in: 0...2_000))

    /// Each read of a section gives the bytes at its place, however the section was made. It
    /// fails outside the section or over the limit, and all sections of a file share one limit.
    /// Safety. Model: an array for each section, and one budget for each limit.
    @Test(.hegel(testCases: 1_000))
    func sectionsReadTheirPart() throws {
        try property(
            reaching: [
                "read", "outside", "far before the start", "over the limit", "read in memory",
                "read with a limit of its own", "load of bytes in memory",
            ]
        ) { tc in
            let bytes = try tc.draw(ByteReaderProperties.contents, named: "bytes")
            let limit = try tc.draw(Self.limits, named: "limit")
            // The source is an array, `Data`, or a closure that reads ahead as a file does
            let isData = try tc.draw(.bool(), named: "is data")
            let window = try tc.draw(.optional(.element(of: [0, 8, 4_096])), named: "window")
            let reader =
                window.map { window in
                    ByteReader(size: bytes.count, limit: limit, windowSize: window) {
                        span, offset in
                        while !span.isFull { span.append(bytes[offset + span.count]) }
                        return .success(())
                    }
                }
                ?? (isData
                    ? ByteReader(Data(bytes), limit: limit) : ByteReader(bytes, limit: limit))
            try Self.machine.run(
                tc,
                from: Model(reader, bytes: bytes, limit: limit, isInMemory: window == nil))
        }
    }
}

extension ByteSectionProperties.Model {
    /// Adds a section that shares its budget with the one that it comes from.
    fileprivate mutating func add(
        _ section: ByteSection, _ bytes: [UInt8], like place: ByteSectionProperties.Place
    ) {
        places.append(
            .init(
                section: section, bytes: bytes, budget: place.budget, isInMemory: place.isInMemory))
    }
}

#endif
