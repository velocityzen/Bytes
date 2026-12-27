import Foundation
import Testing

@testable import Bytes

@Suite("Values in bytes")
struct DataValuesTests {
    @Test("Integers read in both byte orders")
    func integers() {
        let data = Data([0x00, 0x2A, 0x01, 0x02, 0x03, 0x04])
        #expect(data.integer(UInt16.self, at: 0, order: .big) == 42)
        #expect(data.integer(UInt16.self, at: 0, order: .little) == 0x2A00)
        #expect(data.integer(UInt32.self, at: 2, order: .big) == 0x0102_0304)
        #expect(data.integer(UInt32.self, at: 3, order: .big) == nil)
    }

    @Test("Up to eight bytes make one big-endian integer, if it fits")
    func bigEndianInteger() {
        #expect(Data([1, 0, 0]).bigEndianInteger == 65_536)
        #expect(Data([0x7F] + Array(repeating: 0xFF, count: 7)).bigEndianInteger == .max)
        #expect(Data([0x80] + Array(repeating: 0, count: 7)).bigEndianInteger == nil)
        #expect(Data(count: 9).bigEndianInteger == nil)
        #expect(Data().bigEndianInteger == nil)
    }

    @Test("Text ends at the first NUL and loses the spaces around it")
    func text() {
        #expect(Data("Canon\0\u{1}\u{2}".utf8).text(encoding: .utf8) == "Canon")
        #expect(Data("NIKON D70      \0".utf8).text(encoding: .utf8) == "NIKON D70")
        #expect(Data([0xE9, 0x74, 0xE9]).text(encoding: .latin1) == "été")
        #expect(Data([0x00, 0x41, 0x00, 0x00, 0xD8]).text(encoding: .utf16(.big)) == "A")
    }

    @Test("Text that is empty or not valid in its encoding is no text")
    func noText() {
        #expect(Data().text(encoding: .utf8) == nil)
        #expect(Data("  \n\0Canon".utf8).text(encoding: .utf8) == nil)
        #expect(Data([0x41, 0xFF]).text(encoding: .utf8) == nil)
        // One byte left over, and half of a surrogate pair
        #expect(Data([0x41, 0x00, 0x42]).text(encoding: .utf16(.little)) == nil)
        #expect(Data([0xD8, 0x3D]).text(encoding: .utf16(.big)) == nil)
    }
}
