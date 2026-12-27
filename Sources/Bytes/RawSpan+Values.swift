import Foundation

extension RawSpan {
    /// Returns the integer at `offset`.
    ///
    /// ```swift
    /// let bytes: [UInt8] = [0x00, 0x2A]
    /// let span = bytes.span.bytes
    /// span.integer(UInt16.self, at: 0, order: .bigEndian)     // 42
    /// span.integer(UInt16.self, at: 0, order: .littleEndian)  // 10752
    /// span.integer(UInt16.self, at: 1, order: .bigEndian)     // nil
    /// ```
    ///
    /// - Parameters:
    ///   - type: The type of the integer, which also sets the number of bytes to read.
    ///   - offset: The offset of the first byte.
    ///   - order: The order of the bytes. In `.bigEndian`, the most significant byte comes first.
    /// - Returns: The integer, or `nil` if a part of it is outside the span.
    @inlinable
    public func integer<Value: FixedWidthInteger & ConvertibleFromBytes>(
        _ type: Value.Type, at offset: Int, order: ByteOrder
    ) -> Value? {
        guard offset >= 0, Value.bitWidth / 8 <= byteCount - offset else {
            return nil
        }
        return load(fromByteOffset: offset, as: type, order)
    }

    /// Returns the unsigned integer in `count` bytes, starting at `offset`.
    ///
    /// Use this if no integer type has this number of bytes, or if the number comes from the file.
    ///
    /// ```swift
    /// let bytes: [UInt8] = [0x01, 0x00, 0x00]
    /// let span = bytes.span.bytes
    /// span.integer(at: 0, count: 3, order: .bigEndian)     // 65536
    /// span.integer(at: 0, count: 3, order: .littleEndian)  // 1
    /// ```
    ///
    /// - Parameters:
    ///   - offset: The offset of the first byte.
    ///   - count: The number of bytes in the integer, from 1 to 8.
    ///   - order: The order of the bytes. In `.bigEndian`, the most significant byte comes first.
    /// - Returns: The integer. It is `nil` if a part of it is outside the span, if `count` is not
    ///   from 1 to 8, or if the integer is too large for `Int`.
    public func integer(at offset: Int, count: Int, order: ByteOrder) -> Int? {
        guard offset >= 0, (1...8).contains(count), count <= byteCount - offset else {
            return nil
        }
        var value: UInt64 = 0
        for place in offset..<offset + count {
            value = value << 8 | UInt64(self[place])
        }
        // The loop reads the bytes in big-endian order
        return Int(exactly: order == .bigEndian ? value : value.byteSwapped >> (64 - 8 * count))
    }

    /// Decodes the bytes as text.
    ///
    /// Many formats store text in a field of a fixed size and fill the rest of the field with
    /// zeros or spaces. So this function stops at the first NUL character, and removes white space
    /// and line breaks from both ends. For example, the bytes of `"NIKON D70   \0\0"` give
    /// `"NIKON D70"`.
    ///
    /// ```swift
    /// let comment = chunk.decode(at: 0, upTo: chunk.size) { $0.text(encoding: .utf8) }
    /// ```
    ///
    /// - Parameter encoding: The encoding of the bytes. Use `.utf16` for text that can start with a
    ///   byte order mark. Without a mark, `.utf16` is big-endian. UTF-32 always gives `nil`.
    /// - Returns: The text, or `nil` if it is empty or not valid in the encoding.
    public func text(encoding: String.Encoding) -> String? {
        // In UTF-16, two zero bytes can belong to two different characters
        let beforeNUL = extracting(0..<(offset(of: 0) ?? byteCount))
        let decoded: String? =
            switch encoding {
                // This is several times faster than `String(validating:as:)`
                case .utf8: try? String(copying: UTF8Span(validating: Span(viewing: beforeNUL)))
                case .isoLatin1:
                    // ASCII text is the same in UTF-8, and a copy is much faster than the loop
                    if let text = try? UTF8Span(validating: Span(viewing: beforeNUL)),
                        text.isKnownASCII
                    {
                        String(copying: text)
                    } else {
                        String(latin1: beforeNUL)
                    }
                case .utf16BigEndian: String(utf16: self, .bigEndian)
                case .utf16LittleEndian: String(utf16: self, .littleEndian)
                case .utf16:
                    // The mark at the start is the character FEFF in the byte order of the text
                    switch integer(UInt16.self, at: 0, order: .bigEndian) {
                        case 0xFEFF: String(utf16: extracting(2...), .bigEndian)
                        case 0xFFFE: String(utf16: extracting(2...), .littleEndian)
                        default: String(utf16: self, .bigEndian)
                    }
                // On Linux, Foundation stops the program if there are no bytes in some encodings
                case _ where beforeNUL.isEmpty: nil
                default: beforeNUL.withUnsafeBytes { unsafe String(bytes: $0, encoding: encoding) }
            }
        return decoded.map(\.trimmed).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Decodes exactly `count` bytes as text, starting at `offset`.
    ///
    /// The text ends at the first NUL character, and has no white space or line breaks at its ends.
    /// This is the same as in ``text(encoding:)``.
    ///
    /// ```swift
    /// // A TAR header starts with the name of the file, in a field of 100 bytes
    /// let name = file.decode(at: 0, upTo: 512) { header in
    ///     header.text(at: 0, count: 100, encoding: .utf8)
    /// }
    /// ```
    ///
    /// - Parameters:
    ///   - offset: The offset of the first byte.
    ///   - count: The number of bytes in the field.
    ///   - encoding: The encoding of the bytes.
    /// - Returns: The text. It is `nil` if the text is empty or not valid in the encoding, or if a
    ///   part of the field is outside the span.
    public func text(at offset: Int, count: Int, encoding: String.Encoding) -> String? {
        // The sum of the offset and the count can overflow, so compare without it
        guard offset >= 0, count >= 0, count <= byteCount - offset else {
            return nil
        }
        return extracting(offset..<offset + count).text(encoding: encoding)
    }

    /// Returns the offset of the first byte that equals the given value.
    ///
    /// This function is faster than a loop, because it compares many bytes at once.
    ///
    /// ```swift
    /// // The length of a text that ends with a NUL character
    /// let length = file.decode(at: 0, upTo: 256) { $0.offset(of: 0) }
    /// ```
    ///
    /// - Parameters:
    ///   - byte: The value to find.
    ///   - start: The offset at which the search starts.
    /// - Returns: The offset of the byte. It counts from the first byte of the span, and not from
    ///   `start`. It is `nil` if no byte has the value, or if `start` is outside the span.
    public func offset(of byte: UInt8, from start: Int = 0) -> Int? {
        withUnsafeBytes { bytes in
            guard let first = bytes.baseAddress, start >= 0, start < bytes.count,
                let found = unsafe memchr(first + start, Int32(byte), bytes.count - start)
            else {
                return nil
            }
            return unsafe UnsafeRawPointer(found) - first
        }
    }
}

extension String {
    /// Creates a string from bytes in Latin-1, in which each byte is one character.
    init(latin1 bytes: RawSpan) {
        // One character takes at most two bytes in UTF-8
        self.init(unsafeUninitializedCapacity: bytes.byteCount * 2) { buffer in
            var text = unsafe OutputSpan(buffer: buffer, initializedCount: 0)
            for offset in bytes.byteOffsets {
                let byte = bytes[offset]
                if byte < 0x80 {
                    text.append(byte)
                } else {
                    text.append(0xC0 | byte >> 6)
                    text.append(0x80 | byte & 0x3F)
                }
            }
            return unsafe text.finalize(for: buffer)
        }
    }

    /// Creates a string from bytes in UTF-16, up to the first NUL character.
    ///
    /// A NUL character is two zero bytes at an even offset. Two zero bytes at an odd offset belong
    /// to two different characters.
    ///
    /// - Returns: The string, or `nil` if the bytes are not valid UTF-16.
    fileprivate init?(utf16 bytes: RawSpan, _ order: ByteOrder) {
        var isValid = true
        // One unit of two bytes takes at most three bytes in UTF-8
        self.init(unsafeUninitializedCapacity: bytes.byteCount / 2 * 3) { buffer in
            var text = unsafe OutputSpan(buffer: buffer, initializedCount: 0)
            var offset = 0
            while offset < bytes.byteCount {
                // One byte that is left over is half of a unit
                guard bytes.byteCount - offset >= 2 else {
                    isValid = false
                    break
                }
                let unit = bytes.load(fromByteOffset: offset, as: UInt16.self, order)
                offset += 2
                if unit == 0 {
                    break
                }
                // Most characters take one byte, and this does not make a collection for them
                if unit < 0x80 {
                    text.append(UInt8(truncatingIfNeeded: unit))
                    continue
                }
                var scalar = Unicode.Scalar(unit)
                // Some characters have two units
                if UTF16.isLeadSurrogate(unit),
                    let trail = bytes.integer(UInt16.self, at: offset, order: order),
                    UTF16.isTrailSurrogate(trail)
                {
                    scalar = UTF16.decode(UTF16.EncodedScalar([unit, trail]))
                    offset += 2
                }
                guard let scalar else {
                    isValid = false
                    break
                }
                for byte in scalar.utf8 {
                    text.append(byte)
                }
            }
            return unsafe text.finalize(for: buffer)
        }
        guard isValid else {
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
