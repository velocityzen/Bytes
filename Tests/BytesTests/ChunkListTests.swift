import Foundation
import Testing

@testable import Bytes

@Suite("Lists of chunks")
struct ChunkListTests {
    /// The bytes of a RIFF chunk
    private func chunk(_ name: String, _ content: [UInt8]) -> [UInt8] {
        Array(name.utf8) + [UInt8(content.count), 0, 0, 0] + content
            + (content.count.isMultiple(of: 2) ? [] : [0])
    }

    private func list(_ type: String, _ chunks: [UInt8]...) -> [UInt8] {
        chunk("LIST", Array(type.utf8) + chunks.joined())
    }

    private func chunks(
        _ chunks: [UInt8]..., limit: Int = ByteReader.defaultLimit
    ) throws -> [Chunk] {
        let reader = ByteReader(Array(chunks.joined()), limit: limit)
        return try ByteSection(reader).chunks(layout: .riff).get()
    }

    @Test("A list is found by its type, and the first of two with the same type")
    func lists() throws {
        let file = try chunks(
            chunk("fmt ", [1, 2]),
            // Neither has the type: one is too short for it, and the other is not a list
            chunk("LIST", [0x49, 0x4E]), chunk("JUNK", Array("INFO".utf8)),
            list("movi", chunk("00dc", [3])),
            list("INFO", chunk("INAM", [4]), chunk("IART", [5, 6])),
            list("INFO", chunk("ICMT", [7])))
        #expect(try file.list(ofType: "INFO").get()?.map(\.name) == ["INAM", "IART"])
        #expect(try file.list(ofType: "movi").get()?.map(\.content.size) == [1])
        #expect(try file.list(ofType: "adtl").get() == nil)
    }

    @Test("A list without chunks is empty, and is not missing")
    func emptyList() throws {
        #expect(try chunks(list("INFO")).list(ofType: "INFO").get()?.isEmpty == true)
    }

    @Test("Text is read as UTF-8, or as Latin-1 if it is not valid UTF-8")
    func encodings() throws {
        let file = try chunks(
            chunk("INAM", Array("\u{e9}t\u{e9}\0".utf8)), chunk("IART", [0xE9, 0x74, 0xE9, 0]))
        #expect(file.text(of: "INAM") == .success("\u{e9}t\u{e9}"))
        #expect(file.text(of: "IART") == .success("\u{e9}t\u{e9}"))
    }

    @Test("Text comes from the first chunk with the name that is not empty")
    func firstText() throws {
        let file = try chunks(
            chunk("INAM", []), chunk("INAM", [0x20, 0]), chunk("IART", Array("artist".utf8)),
            chunk("INAM", Array("first".utf8)), chunk("INAM", Array("second".utf8)))
        #expect(file.text(of: "INAM") == .success("first"))
        #expect(file.text(of: "ICMT") == .success(nil))
        #expect(try chunks(chunk("INAM", [0])).text(of: "INAM") == .success(nil))
    }

    @Test("A list and a text that go over the limit fail")
    func limits() throws {
        // The limit is enough to list the chunk, but not to read what is in it
        let cost = ByteReader.minimumCost
        let info = list("INFO", chunk("INAM", [1]))
        #expect(throws: ReadError.readLimitExceeded) {
            try chunks(info, limit: cost).list(ofType: "INFO").get()
        }
        #expect(
            try chunks(chunk("INAM", [1]), limit: cost).text(of: "INAM")
                == .failure(.readLimitExceeded))
    }
}
