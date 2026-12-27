import Foundation
import Testing

@testable import Bytes

@Suite("Values in bytes")
struct DataValuesTests {
    @Test("Integers read in both byte orders")
    func integers() {
        let data = Data([0x00, 0x2A, 0x01, 0x02, 0x03, 0x04])
        #expect(data.bytes.integer(UInt16.self, at: 0, order: .bigEndian) == 42)
        #expect(data.bytes.integer(UInt16.self, at: 0, order: .littleEndian) == 0x2A00)
        #expect(data.bytes.integer(UInt32.self, at: 2, order: .bigEndian) == 0x0102_0304)
        #expect(data.bytes.integer(UInt32.self, at: 3, order: .bigEndian) == nil)
    }

    @Test("Up to eight bytes make one big-endian integer, if it fits")
    func bigEndianInteger() {
        #expect(Data([1, 0, 0]).bytes.bigEndianInteger == 65_536)
        #expect(Data([0x7F] + Array(repeating: 0xFF, count: 7)).bytes.bigEndianInteger == .max)
        #expect(Data([0x80] + Array(repeating: 0, count: 7)).bytes.bigEndianInteger == nil)
        #expect(Data(count: 9).bytes.bigEndianInteger == nil)
        #expect(Data().bytes.bigEndianInteger == nil)
    }

    @Test("A search for a byte stays inside its span")
    func offsetOfByte() {
        // The bytes around the span have the value too
        let inner = Data([7, 0, 0, 7, 0]).dropFirst().prefix(3)
        #expect(inner.bytes.offset(of: 7) == 2)
        #expect(inner.bytes.offset(of: 0, from: 1) == 1)
        #expect(inner.bytes.offset(of: 7, from: -1) == nil)
        #expect(inner.bytes.offset(of: 7, from: .min) == nil)
        #expect(inner.bytes.offset(of: 7, from: 3) == nil)
        #expect(inner.bytes.offset(of: 7, from: .max) == nil)
        #expect(Data().bytes.offset(of: 0) == nil)
        #expect(RawSpan().offset(of: 0) == nil)
    }

    @Test("Text ends at the first NUL and loses the spaces around it")
    func text() {
        #expect(Data("Canon\0\u{1}\u{2}".utf8).bytes.text(encoding: .utf8) == "Canon")
        #expect(Data("NIKON D70      \0".utf8).bytes.text(encoding: .utf8) == "NIKON D70")
        #expect(Data([0xE9, 0x74, 0xE9]).bytes.text(encoding: .latin1) == "été")
        #expect(
            Data([0x00, 0x41, 0x00, 0x00, 0xD8]).bytes.text(encoding: .utf16(.bigEndian)) == "A")
    }

    @Test("A span decodes the text of one field")
    func textInSpan() {
        let bytes = Data("ab Canon \0xyz".utf8) + Data([0x00, 0x41, 0xE9, 0xFF])
        let text = { (offset: Int, count: Int, encoding: TextEncoding) in
            bytes.bytes.text(at: offset, count: count, encoding: encoding)
        }
        // The field ends the text, even if no NUL follows
        #expect(text(3, 3, .utf8) == "Can")
        #expect(text(2, 11, .utf8) == "Canon")
        #expect(text(13, 2, .utf16(.bigEndian)) == "A")
        #expect(text(14, 2, .latin1) == "Aé")
        #expect(text(14, 2, .macRoman) == "AÈ")
        // The byte that is not valid counts only if it is in the field
        #expect(text(14, 1, .utf8) == "A")
        #expect(text(14, 3, .utf8) == nil)
    }

    @Test(
        "A field that is empty or not inside its span has no text",
        arguments: [
            (0, 0), (4, 0), (4, 1), (0, 5), (3, 2), (5, 0), (-1, 2), (0, -1), (2, -1),
            (.max, 1), (1, .max), (.max, .max), (.min, 1), (1, .min), (.min, .min),
        ])
    func noTextInSpan(offset: Int, count: Int) {
        // The bytes around the span would be valid text
        let bytes = Data("ABCDEFGH".utf8).dropFirst(2).prefix(4)
        #expect(bytes.bytes.text(at: offset, count: count, encoding: .utf8) == nil)
    }

    @Test("A closure of `decode` can return text and numbers")
    func decodeText() {
        let header = Data("photo.tif\0\0\0".utf8) + Data([0x00, 0x2A])
        let section = ByteSection(ByteReader(header))
        let name = section.decode(at: 0, upTo: 14) { bytes in
            bytes.text(at: 0, count: 12, encoding: .utf8)
        }
        #expect(name == .success("photo.tif"))
        // The section ends before the field does
        let missing = section.decode(at: 4, upTo: 100) { bytes in
            bytes.text(at: 0, count: 12, encoding: .utf8)
        }
        #expect(missing == .success(nil))
    }

    @Test("Text that is empty or not valid in its encoding is no text")
    func noText() {
        #expect(Data().bytes.text(encoding: .utf8) == nil)
        #expect(Data("  \n\0Canon".utf8).bytes.text(encoding: .utf8) == nil)
        #expect(Data([0x41, 0xFF]).bytes.text(encoding: .utf8) == nil)
        // One byte left over, and half of a surrogate pair
        #expect(Data([0x41, 0x00, 0x42]).bytes.text(encoding: .utf16(.littleEndian)) == nil)
        #expect(Data([0xD8, 0x3D]).bytes.text(encoding: .utf16(.bigEndian)) == nil)
    }
}
