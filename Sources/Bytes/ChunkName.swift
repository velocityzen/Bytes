/// The four bytes that name a chunk, such as `moov`.
///
/// You can write a name as a string literal:
///
/// ```swift
/// let name: ChunkName = "moov"
/// ```
///
/// Each byte is one Latin-1 character. Most names use only ASCII, but some QuickTime names start
/// with `©`. A name stores its bytes as one integer, so it is fast to compare two names.
public struct ChunkName: Hashable, Sendable {
    /// The four bytes as a big-endian integer.
    ///
    /// For example, the code of `moov` is `0x6D6F6F76`.
    public let code: UInt32

    /// Creates a name from its four bytes.
    ///
    /// - Parameter code: The four bytes as a big-endian integer.
    @inlinable
    public init(code: UInt32) {
        self.code = code
    }

    /// Creates a name from a string that you get at run time.
    ///
    /// This is only for a string in a variable or in another expression. If you write a literal,
    /// as in `ChunkName("moov")`, Swift uses ``init(stringLiteral:)``. A literal that is not a name
    /// then stops the program, and does not give `nil`.
    ///
    /// - Parameter text: The four characters of the name.
    /// - Returns: The name, or `nil` if the string does not have exactly four Latin-1 characters.
    public init?(_ text: String) {
        let scalars = text.unicodeScalars
        guard scalars.count == 4, scalars.allSatisfy({ $0.value < 0x100 }) else {
            return nil
        }
        self.init(code: scalars.reduce(0) { $0 << 8 | $1.value })
    }

    /// A Boolean value that indicates whether all bytes are visible ASCII characters or spaces.
    ///
    /// This is true for the names of all RIFF chunks.
    var isASCII: Bool {
        let bytes = bitCast(code, to: InlineArray<4, UInt8>.self)
        return bytes.indices.allSatisfy { (0x20...0x7E).contains(bytes[$0]) }
    }

    /// The name as a string of four Latin-1 characters.
    public var text: String {
        let bytes = bitCast(code.bigEndian, to: InlineArray<4, UInt8>.self)
        return String(latin1: bytes.span.bytes)
    }
}

extension ChunkName: ExpressibleByStringLiteral {
    /// Creates a name from a string literal.
    ///
    /// - Parameter name: The four characters of the name.
    /// - Precondition: The literal has exactly four Latin-1 characters.
    @inlinable
    public init(stringLiteral name: StaticString) {
        // In a literal that is not ASCII, four bytes are fewer than four characters
        if name.hasPointerRepresentation, name.utf8CodeUnitCount == 4, name.isASCII {
            let bytes = unsafe UnsafeRawPointer(name.utf8Start)
            self.init(code: UInt32(bigEndian: unsafe bytes.loadUnaligned(as: UInt32.self)))
        } else {
            let scalars = name.description.unicodeScalars
            precondition(
                scalars.count == 4 && scalars.allSatisfy { $0.value < 0x100 },
                "the name of a chunk has four Latin-1 characters")
            self.init(code: scalars.reduce(0) { $0 << 8 | $1.value })
        }
    }
}

extension ChunkName: CustomStringConvertible {
    /// The name as a string of four Latin-1 characters.
    public var description: String { text }
}
