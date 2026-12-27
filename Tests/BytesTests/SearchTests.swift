import Foundation
import Testing

@testable import Bytes

@Suite("Search")
struct SearchTests {
    @Test(
        "A search for a very long pattern costs about the size of the section",
        arguments: [1_000, 40_000, 65_536, 65_537, 100_000, 1_500_000])
    func longPatterns(count: Int) {
        let size = 4_000_000
        let pattern = [2] + [UInt8](repeating: 1, count: count - 1)
        // Two windows share almost the length of the pattern, so the cost is at most twice the size
        let limit = 2 * size + 2 * 65_536
        let empty = { ByteSection(ByteReader(Data(count: size), limit: limit)) }
        #expect(empty().firstOffset(of: pattern) == .success(nil))
        #expect(empty().lastOffset(of: pattern) == .success(nil))

        let start = (size - count) / 2
        let bytes = Data(count: start) + pattern + Data(count: size - count - start)
        #expect(
            ByteSection(ByteReader(bytes, limit: limit)).firstOffset(of: pattern) == .success(start)
        )
        #expect(
            ByteSection(ByteReader(bytes, limit: limit)).lastOffset(of: pattern) == .success(start))
    }

    @Test("A search stops soon after its match, and fails if it reads more than the limit")
    func limits() {
        let needle = Array("needle".utf8)
        let section = { (offset: Int, limit: Int) in
            let bytes = Data(count: offset) + needle + Data(count: 9_000_000)
            return ByteSection(ByteReader(bytes, limit: limit))
        }
        // The second window is twice as long as the first one, and no window is longer than 1 MB
        #expect(section(70_000, 3 * 65_536).firstOffset(of: needle) == .success(70_000))
        #expect(section(9_000_000, 10_048_576).firstOffset(of: needle) == .success(9_000_000))
        let far = section(500_000, 3 * 65_536)
        #expect(far.firstOffset(of: needle) == .failure(.readLimitExceeded))
        #expect(far.lastOffset(of: needle) == .failure(.readLimitExceeded))
        #expect(far.limited(to: .max).firstOffset(of: needle) == .success(500_000))
    }
}
