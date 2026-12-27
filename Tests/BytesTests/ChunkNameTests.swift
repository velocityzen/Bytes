import Foundation
import Testing

@testable import Bytes

@Suite("Chunk names")
struct ChunkNameTests {
    // `ChunkName("moov")` is a literal too, so the texts in these tests are in a variable
    @Test("A literal, a text and the bytes of a file give the same name")
    func sameName() {
        let text = "moov"
        #expect(ChunkName(text) == "moov")
        #expect(Data("..moov".utf8).bytes.name(at: 2) == "moov")
        #expect(ChunkName(code: 0x6D6F_6F76) == "moov")
    }

    @Test("Each byte is one Latin-1 character")
    func latin1() {
        let name = Data([0xA9, 0x6E, 0x61, 0x6D]).bytes.name(at: 0)
        let text = "©nam"
        #expect(name == "©nam")
        #expect(name == ChunkName(text))
        #expect(name?.text == "©nam")
        #expect(ChunkName(code: 1).text == "\0\0\0\u{1}")
    }

    @Test(
        "A text that is not four Latin-1 characters is no name",
        arguments: ["", "moo", "moovs", "日nam"])
    func noName(text: String) {
        #expect(ChunkName(text) == nil)
    }

    #if os(macOS) || os(Linux)
    @Test("A literal of four bytes that is not four characters stops the program")
    func wrongLiterals() async {
        await #expect(processExitsWith: .failure) { _ = "©na" as ChunkName }
        await #expect(processExitsWith: .failure) { _ = "日a" as ChunkName }
        await #expect(processExitsWith: .success) { _ = "©nam" as ChunkName }
    }
    #endif

    @Test("There is no name if fewer than four bytes are left")
    func tooShort() {
        #expect(Data("moov".utf8).bytes.name(at: 1) == nil)
        #expect(Data("moov".utf8).bytes.name(at: -1) == nil)
        #expect(Data().bytes.name(at: .max) == nil)
    }
}
