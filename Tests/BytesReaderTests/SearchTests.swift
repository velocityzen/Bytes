import Foundation
import Testing

@testable import BytesReader

@Suite("Search")
struct SearchTests {
    /// Zeros with `needle` at each offset
    private func section(
        size: Int, needleAt offsets: [Int], limit: Int = ByteReader.defaultLimit
    ) -> ByteSection {
        var data = Data(count: size)
        for offset in offsets {
            data.replaceSubrange(offset..<offset + needle.count, with: needle)
        }
        return ByteSection(ByteReader(data, limit: limit))
    }

    private let needle = Array("needle".utf8)

    @Test(
        "A match is found on both sides of the edge between two windows, and across it",
        arguments: 65_536 - 7...65_536 + 1)
    func edges(distance: Int) {
        let size = 200_000
        #expect(
            section(size: size, needleAt: [distance]).firstOffset(of: needle) == .success(distance))
        let fromEnd = size - distance
        #expect(
            section(size: size, needleAt: [fromEnd]).lastOffset(of: needle) == .success(fromEnd))
    }

    @Test("Of several matches, each search gives the one on its side")
    func sides() {
        let section = section(size: 200_000, needleAt: [10, 100_000, 190_000])
        #expect(section.firstOffset(of: needle) == .success(10))
        #expect(section.lastOffset(of: needle) == .success(190_000))
    }

    @Test("A search gives nothing from outside its section")
    func outside() throws {
        let part = try section(size: 100, needleAt: [10, 80]).section(at: 11, count: 74).get()
        #expect(part.firstOffset(of: needle) == .success(nil))
        #expect(part.lastOffset(of: needle) == .success(nil))
        #expect(part.firstOffset(of: Array(repeating: 0, count: 75)) == .success(nil))
    }

    @Test("A search stops at its match, and fails if it reads more than the limit")
    func limits() {
        let limit = 2 * 65_536
        let near = section(size: 1_000_000, needleAt: [70_000], limit: limit)
        #expect(near.firstOffset(of: needle) == .success(70_000))
        let far = section(size: 1_000_000, needleAt: [500_000], limit: limit)
        #expect(far.firstOffset(of: needle) == .failure(.readLimitExceeded))
        #expect(far.lastOffset(of: needle) == .failure(.readLimitExceeded))
        #expect(far.limited(to: .max).firstOffset(of: needle) == .success(500_000))
    }
}
