import Foundation

/// A part of a file, such as one chunk.
///
/// Offsets count from the start of the section. A read outside the section fails, so a parser
/// cannot leave the part that it works on. All sections of a file share the read limit of its
/// ``ByteReader``.
public struct ByteSection {
    private let reader: ByteReader
    /// The offset of the section in the file.
    private let start: Int
    /// The size of the section, in bytes.
    public let size: Int

    /// Creates a section that covers the whole file.
    public init(_ reader: ByteReader) {
        self.init(reader: reader, start: 0, size: reader.size)
    }

    private init(reader: ByteReader, start: Int, size: Int) {
        self.reader = reader
        self.start = start
        self.size = size
    }

    /// Reads exactly `count` bytes, starting at `offset`.
    ///
    /// - Returns: The bytes, or ``ReadError/damaged`` if the range is not inside the section.
    public func read(at offset: Int, count: Int) -> Result<Data, ReadError> {
        // The sum of the offset and the count can overflow, so compare without it
        guard offset >= 0, count >= 0, offset <= size, count <= size - offset else {
            return .failure(.damaged)
        }
        return reader.read(at: start + offset, count: count)
    }

    /// Reads exactly `count` bytes into memory that the caller uses again. See
    /// ``ByteReader/withBytes(at:count:buffer:_:)``.
    func withBytes<Value>(
        at offset: Int, count: Int, buffer: inout Data, _ body: (UnsafeRawBufferPointer) -> Value
    ) -> Result<Value, ReadError> {
        guard offset >= 0, count >= 0, offset <= size, count <= size - offset else {
            return .failure(.damaged)
        }
        return reader.withBytes(at: start + offset, count: count, buffer: &buffer, body)
    }

    /// Reads up to `count` bytes, starting at `offset`. Returns fewer if the section ends first.
    public func read(at offset: Int, upTo count: Int) -> Result<Data, ReadError> {
        read(at: offset, count: min(count, max(0, size - offset)))
    }

    /// Reads up to `count` bytes that the parser goes through once and does not keep.
    ///
    /// This costs less than a normal read, so a parser can go through a large part of a file.
    public func scan(at offset: Int, upTo count: Int) -> Result<Data, ReadError> {
        section(from: offset).flatMap { rest in
            reader.read(at: start + offset, count: min(count, rest.size), isScan: true)
        }
    }

    /// Decodes a value from up to `count` bytes, starting at `offset`.
    ///
    /// This is faster than a read if the value does not keep the bytes. The span has fewer bytes
    /// if the section ends first.
    @inlinable
    public func decode<Value>(
        at offset: Int, upTo count: Int, _ body: (RawSpan) -> Value
    ) -> Result<Value, ReadError> {
        switch read(at: offset, upTo: count) {
            case .success(let bytes): .success(body(bytes.bytes))
            case .failure(let error): .failure(error)
        }
    }

    /// Reads the whole section.
    public func readAll() -> Result<Data, ReadError> {
        read(at: 0, count: size)
    }

    /// Reads the whole section into memory, and returns it as a section of its own.
    ///
    /// Use this for a small part with many values. The reads of the new section count against the
    /// limit of the file, so a file cannot make its parser go through the same part again and
    /// again.
    public func loaded() -> Result<ByteSection, ReadError> {
        readAll().map { ByteSection(reader.reader(of: $0)) }
    }

    /// Reads one unsigned integer.
    ///
    /// To read several integers that are side by side, read their bytes once and use
    /// `Data.integer(_:at:_:)`. One read costs less than many.
    ///
    /// - Parameters:
    ///   - type: The type of the integer, which also gives its width.
    ///   - offset: The offset of the first byte.
    ///   - order: The order of the bytes.
    @inlinable
    public func integer<Value: FixedWidthInteger & UnsignedInteger & BitwiseCopyable>(
        _ type: Value.Type, at offset: Int, _ order: ByteOrder
    ) -> Result<Value, ReadError> {
        // A switch, because the compiler does not specialize `flatMap` here
        switch read(at: offset, count: Value.bitWidth / 8) {
            case .failure(let error): return .failure(error)
            case .success(let bytes):
                guard let value = bytes.integer(type, at: 0, order) else {
                    return .failure(.damaged)
                }
                return .success(value)
        }
    }

    /// Returns the part of this section that has `count` bytes and starts at `offset`.
    ///
    /// This reads nothing from the file.
    ///
    /// - Returns: The part, or ``ReadError/damaged`` if it is not inside this section.
    public func section(at offset: Int, count: Int) -> Result<ByteSection, ReadError> {
        // The sum of the offset and the count can overflow, so compare without it
        guard offset >= 0, count >= 0, offset <= size, count <= size - offset else {
            return .failure(.damaged)
        }
        return .success(ByteSection(reader: reader, start: start + offset, size: count))
    }

    /// Returns the part of this section from `offset` to the end.
    public func section(from offset: Int) -> Result<ByteSection, ReadError> {
        section(at: offset, count: max(0, size - offset))
    }

    /// Returns this section with a read limit of its own.
    ///
    /// Reads in the new section, and in its parts, do not count against the limit of this one. If
    /// this section joins other sections, those keep their limits.
    ///
    /// - Parameter limit: The total cost of the reads that the new section permits, in bytes.
    public func limited(to limit: Int) -> ByteSection {
        ByteSection(reader: reader.limited(to: limit), start: start, size: size)
    }
}
