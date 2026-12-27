// Hegel runs on macOS and Linux only
#if os(macOS) || os(Linux)

import Foundation
import HegelTesting
import Testing

@testable import BytesReader

@Suite("Search properties", .hegel)
struct SearchProperties {
    /// The offsets at which a pattern occurs, by a comparison at each offset
    static func reference(_ bytes: [UInt8], _ pattern: [UInt8]) -> [Int] {
        bytes.count < pattern.count
            ? []
            : (0...bytes.count - pattern.count).filter {
                Array(bytes[$0..<$0 + pattern.count]) == pattern
            }
    }

    /// A reader that copies each read, as the reader of a file does. A search in it uses the same
    /// memory for all its windows.
    static func file(_ contents: [UInt8]) -> ByteReader {
        ByteReader(size: contents.count) { buffer, offset in
            buffer.copyBytes(from: contents[offset..<offset + buffer.count])
            return .success(buffer.count)
        }
    }

    /// A search in windows of any size gives the first and the last offset at which the pattern
    /// occurs, or none if it does not occur.
    /// Differential: a comparison at each offset. Two values of a byte make most patterns occur
    /// often, also where they overlap each other or the edge of a window.
    @Test(.hegel(testCases: 3_000))
    func searchFindsTheFirstAndTheLast() throws {
        try property(
            reaching: [
                "none", "one", "several", "over an edge", "pattern longer than a window",
                "empty pattern", "in memory", "in a file",
            ]
        ) { tc in
            let byte = Gen<UInt8>.element(of: [0, 1])
            let bytes = try tc.draw(.array(of: byte, count: 0...40), named: "bytes")
            let pattern = try tc.draw(.array(of: byte, count: 0...7), named: "pattern")
            let window = try tc.draw(.int(in: 1...12), named: "window")
            let skipped = try tc.draw(.int(in: 0...3), named: "skipped")

            let isInMemory = try tc.draw(.bool(), named: "in memory")

            let contents = Array(repeating: 1, count: skipped) + bytes
            let file = isInMemory ? ByteReader(Data(contents), limit: .max) : Self.file(contents)
            let section = try ByteSection(file).section(from: skipped).get()
            let offsets = Self.reference(bytes, pattern)
            #expect(section.firstOffset(of: pattern, window: window) == .success(offsets.first))
            #expect(section.lastOffset(of: pattern, window: window) == .success(offsets.last))
            // The public functions use the same search with a large window
            #expect(section.firstOffset(of: pattern) == .success(offsets.first))
            #expect(section.lastOffset(of: pattern) == .success(offsets.last))

            try tc.event(offsets.isEmpty ? "none" : offsets.count == 1 ? "one" : "several")
            try tc.event(isInMemory ? "in memory" : "in a file")
            if pattern.isEmpty { try tc.event("empty pattern") }
            if pattern.count > window { try tc.event("pattern longer than a window") }
            if let first = offsets.first, pattern.count > 1, pattern.count <= window,
                first < window, first + pattern.count > window
            {
                try tc.event("over an edge")
            }
        }
    }
}

#endif
