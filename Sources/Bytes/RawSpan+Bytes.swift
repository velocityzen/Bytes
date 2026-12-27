extension RawSpan {
    /// Returns the byte at `offset`.
    ///
    /// ```swift
    /// let bytes: [UInt8] = [0x00, 0x2A]
    /// let span = bytes.span.bytes
    /// span.byte(at: 1)  // 42
    /// span.byte(at: 2)  // nil
    /// ```
    ///
    /// - Parameter offset: The offset of the byte.
    /// - Returns: The byte, or `nil` if `offset` is outside the span.
    @inlinable
    public func byte(at offset: Int) -> UInt8? {
        byteOffsets.contains(offset) ? self[offset] : nil
    }

    /// Returns a Boolean value that indicates whether the span starts with the given bytes.
    ///
    /// Use this to find out if a file has the signature of a format:
    ///
    /// ```swift
    /// let isGIF = file.decode(at: 0, upTo: 6) { start in start.starts(with: "GIF8".utf8) }
    /// ```
    ///
    /// - Parameter prefix: The bytes to compare with the start of the span.
    /// - Returns: `true` if the first bytes of the span are equal to `prefix`, or if `prefix` is
    ///   empty. It is `false` if `prefix` is longer than the span.
    @inlinable
    public func starts(with prefix: some Sequence<UInt8>) -> Bool {
        var offset = 0
        for byte in prefix {
            guard offset < byteCount, self[offset] == byte else {
                return false
            }
            offset += 1
        }
        return true
    }

    /// A Boolean value that indicates whether all bytes are zero. It is `true` for an empty span.
    ///
    /// Many formats fill the space that they do not use with zeros.
    public var isZero: Bool {
        byteOffsets.allSatisfy { self[$0] == 0 }
    }
}

extension [UInt8] {
    /// Creates an array with a copy of the bytes in a span.
    ///
    /// A span cannot leave the closure that gets it. Use this to keep a few of its bytes:
    ///
    /// ```swift
    /// let identifier = header.decode(at: 0, upTo: 24) { bytes in
    ///     [UInt8](copying: bytes.extracting(droppingFirst: 8))
    /// }
    /// ```
    ///
    /// - Parameter bytes: The bytes to copy.
    public init(copying bytes: RawSpan) {
        self = bytes.withUnsafeBytes { unsafe Array($0) }
    }
}
