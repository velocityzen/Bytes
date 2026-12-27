import Foundation

/// The order of the bytes in an integer.
public enum ByteOrder: Sendable {
    /// The most significant byte comes first.
    case big
    /// The least significant byte comes first.
    case little
}

/// An encoding of the text in a file.
public enum TextEncoding: Sendable, Equatable {
    /// UTF-8, in which a character takes one to four bytes.
    case utf8
    /// Latin-1, also known as ISO 8859-1, in which each byte is one character.
    case latin1
    /// Mac OS Roman, which old QuickTime files use.
    case macRoman
    /// UTF-16 in a byte order, in which a character takes two or four bytes.
    case utf16(ByteOrder)
}

extension RawSpan {
    /// Returns the unsigned integer at `offset`.
    ///
    /// - Parameters:
    ///   - type: The type of the integer, which also sets the number of bytes to read.
    ///   - offset: The offset of the first byte.
    ///   - order: The order of the bytes.
    /// - Returns: The integer, or `nil` if a part of it is outside the span.
    @inlinable
    public func integer<Value: FixedWidthInteger & UnsignedInteger & BitwiseCopyable>(
        _ type: Value.Type, at offset: Int, order: ByteOrder
    ) -> Value? {
        guard offset >= 0, offset <= byteCount, Value.bitWidth / 8 <= byteCount - offset else {
            return nil
        }
        let value = unsafeLoadUnaligned(fromUncheckedByteOffset: offset, as: Value.self)
        return switch order {
            case .big: Value(bigEndian: value)
            case .little: Value(littleEndian: value)
        }
    }
}

// In these functions, an offset always counts from the first byte. This is different from an index,
// because the indices of a slice of `Data` do not always start at zero.
extension Data {
    /// Returns exactly `count` bytes, starting at `offset`.
    ///
    /// - Parameters:
    ///   - offset: The offset of the first byte. It counts from the first byte of the data, even if
    ///     the data is a slice.
    ///   - count: The number of bytes.
    /// - Returns: A slice with the bytes, or `nil` if a part of the range is outside the data.
    public func bytes(at offset: Int, count: Int) -> Data? {
        // The sum of the offset and the count can overflow, so compare without it
        guard offset >= 0, count >= 0, offset <= self.count, count <= self.count - offset else {
            return nil
        }
        let start = startIndex + offset
        return self[start..<start + count]
    }

    /// Returns the unsigned integer at `offset`.
    ///
    /// ```swift
    /// let data = Data([0x00, 0x2A])
    /// data.integer(UInt16.self, at: 0, order: .big)     // 42
    /// data.integer(UInt16.self, at: 0, order: .little)  // 10752
    /// data.integer(UInt16.self, at: 1, order: .big)     // nil
    /// ```
    ///
    /// - Parameters:
    ///   - type: The type of the integer, which also sets the number of bytes to read.
    ///   - offset: The offset of the first byte. It counts from the first byte of the data, even if
    ///     the data is a slice.
    ///   - order: The order of the bytes.
    /// - Returns: The integer, or `nil` if a part of it is outside the data.
    @inlinable
    public func integer<Value: FixedWidthInteger & UnsignedInteger & BitwiseCopyable>(
        _ type: Value.Type, at offset: Int, order: ByteOrder
    ) -> Value? {
        bytes.integer(type, at: offset, order: order)
    }

    /// All bytes as one unsigned big-endian integer.
    ///
    /// Use this for an integer whose number of bytes is not fixed. For example, the three bytes
    /// `01 00 00` give 65,536.
    ///
    /// The value is `nil` if there are no bytes, if there are more than eight bytes, or if the
    /// integer is too large for `Int`.
    public var bigEndianInteger: Int? {
        guard (1...8).contains(count) else {
            return nil
        }
        return Int(exactly: reduce(UInt64(0)) { $0 << 8 | UInt64($1) })
    }

    /// Decodes the bytes as text.
    ///
    /// Many formats store text in a field of a fixed size and fill the rest of the field with
    /// zeros or spaces. So this function stops at the first NUL character, and removes white space
    /// and line breaks from both ends.
    ///
    /// ```swift
    /// Data("NIKON D70   \0\0".utf8).text(encoding: .utf8)  // "NIKON D70"
    /// ```
    ///
    /// - Parameter encoding: The encoding of the bytes.
    /// - Returns: The text, or `nil` if it is empty or not valid in the encoding.
    public func text(encoding: TextEncoding) -> String? {
        let decoded: String? = withUnsafeBytes { bytes in
            switch encoding {
                case .utf8: String(utf8: bytes.upToNUL)
                case .latin1: String(latin1: bytes.upToNUL)
                case .macRoman: String(bytes: bytes.upToNUL, encoding: .macOSRoman)
                case .utf16(let order): String(utf16: bytes, order)
            }
        }
        return decoded.map(\.trimmed).flatMap { $0.isEmpty ? nil : $0 }
    }
}

extension UnsafeRawBufferPointer {
    /// Returns the offset of the first byte that equals the given value.
    ///
    /// This function is faster than `firstIndex(of:)`, because it compares many bytes at once.
    ///
    /// - Parameters:
    ///   - byte: The value to find.
    ///   - start: The offset at which the search starts. It must not be negative.
    /// - Returns: The offset of the byte, or `nil` if no byte has the value.
    public func offset(of byte: UInt8, from start: Int = 0) -> Int? {
        guard let first = baseAddress, start < count,
            let found = memchr(first + start, Int32(byte), count - start)
        else {
            return nil
        }
        return UnsafeRawPointer(found) - first
    }

    /// The bytes before the first zero byte, or all bytes if none is zero.
    fileprivate var upToNUL: UnsafeRawBufferPointer {
        UnsafeRawBufferPointer(rebasing: self[..<(offset(of: 0) ?? count)])
    }
}

extension String {
    /// Creates a string from bytes in UTF-8. Returns `nil` if the bytes are not valid.
    fileprivate init?(utf8 bytes: UnsafeRawBufferPointer) {
        // This is several times faster than `String(validating:as:)`
        let units = bytes.bindMemory(to: UInt8.self).span
        guard let text = try? String(copying: UTF8Span(validating: units)) else {
            return nil
        }
        self = text
    }

    /// Creates a string from bytes in Latin-1, in which each byte is one character.
    init(latin1 bytes: UnsafeRawBufferPointer) {
        // One character takes at most two bytes in UTF-8
        self.init(unsafeUninitializedCapacity: bytes.count * 2) { buffer in
            var count = 0
            for byte in bytes {
                if byte < 0x80 {
                    buffer[count] = byte
                    count += 1
                } else {
                    buffer[count] = 0xC0 | byte >> 6
                    buffer[count + 1] = 0x80 | byte & 0x3F
                    count += 2
                }
            }
            return count
        }
    }

    /// Creates a string from bytes in UTF-16, up to the first NUL character.
    ///
    /// A NUL character is two zero bytes at an even offset. Two zero bytes at an odd offset belong
    /// to two different characters.
    ///
    /// - Returns: The string, or `nil` if the bytes are not valid UTF-16.
    fileprivate init?(utf16 bytes: UnsafeRawBufferPointer, _ order: ByteOrder) {
        var units = UTF16Units(bytes: bytes, order: order)
        // One unit takes at most three bytes in UTF-8
        self.init(unsafeUninitializedCapacity: bytes.count / 2 * 3) { buffer in
            var count = 0
            while let scalar = units.nextScalar() {
                // Most characters take one byte, and this does not make a collection for them
                if scalar.isASCII {
                    buffer[count] = UInt8(scalar.value)
                    count += 1
                } else {
                    for byte in scalar.utf8 {
                        buffer[count] = byte
                        count += 1
                    }
                }
            }
            return count
        }
        guard units.isValid else {
            return nil
        }
    }

    /// The string without white space and line breaks at both ends.
    fileprivate var trimmed: String {
        // Most texts start and end with a visible ASCII character, so there is nothing to remove
        let isVisible = { (unit: UInt8?) in unit.map((0x21...0x7E).contains) == true }
        return isVisible(utf8.first) && isVisible(utf8.last)
            ? self : trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Reads one character after another from bytes in UTF-16.
private struct UTF16Units {
    private let bytes: UnsafeRawBufferPointer
    private let order: ByteOrder
    private var offset = 0
    /// A Boolean value that is `false` after a character that is not valid or not complete.
    private(set) var isValid = true

    init(bytes: UnsafeRawBufferPointer, order: ByteOrder) {
        self.bytes = bytes
        self.order = order
    }

    /// Returns the next character, or `nil` at a NUL character, at the end, or after an error.
    mutating func nextScalar() -> Unicode.Scalar? {
        guard offset < bytes.count else {
            return nil
        }
        guard let unit = nextUnit(), let scalar = scalar(from: unit) else {
            isValid = false
            return nil
        }
        return scalar == "\0" ? nil : scalar
    }

    /// Returns the character that starts with a unit of two bytes. Some characters have two units.
    private mutating func scalar(from unit: UInt16) -> Unicode.Scalar? {
        guard UTF16.isLeadSurrogate(unit) else {
            return Unicode.Scalar(unit)
        }
        guard let trail = nextUnit(), UTF16.isTrailSurrogate(trail) else {
            return nil
        }
        return UTF16.decode(UTF16.EncodedScalar([unit, trail]))
    }

    /// Returns the next unit of two bytes, or `nil` if fewer than two bytes are left.
    private mutating func nextUnit() -> UInt16? {
        guard bytes.count - offset >= 2 else {
            return nil
        }
        defer { offset += 2 }
        let unit = bytes.loadUnaligned(fromByteOffset: offset, as: UInt16.self)
        return switch order {
            case .big: UInt16(bigEndian: unit)
            case .little: UInt16(littleEndian: unit)
        }
    }
}
