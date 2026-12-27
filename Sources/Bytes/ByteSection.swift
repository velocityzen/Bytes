import Foundation

/// A part of a file that has its own offsets and its own bounds.
///
/// A section can be a whole file, one chunk of it, or several pieces that you join. Offsets count
/// from the start of the section. A read outside the section fails with
/// ``ByteReaderError/damaged``, so the code that parses one chunk cannot read the bytes of the next
/// one.
///
/// This example reads the width of a PNG image, which is the first integer in its `IHDR` chunk:
///
/// ```swift
/// let withFile = ByteReader.file(at: "photo.png")
/// let width = withFile { reader in
///     ByteSection(reader)
///         .chunk(named: "IHDR", layout: .png, from: 8)
///         .mapFound { header in header.integer(UInt32.self, at: 0, order: .bigEndian) }
/// }
/// ```
///
/// Creating a section reads nothing from the file. All sections of a file share the read limit of
/// its ``ByteReader``, unless you use ``limited(to:)``.
public struct ByteSection {
    private let reader: ByteReader
    /// The offset of the section in the file.
    private let start: Int
    /// The size of the section, in bytes.
    public let size: Int

    /// Creates a section that contains the whole file.
    ///
    /// - Parameter reader: The reader of the file.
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
    /// - Parameters:
    ///   - offset: The offset of the first byte in the section.
    ///   - count: The number of bytes to read.
    /// - Returns: The bytes, or ``ByteReaderError/damaged`` if a part of the range is outside the
    ///   section.
    public func read(at offset: Int, count: Int) -> Result<[UInt8], ByteReaderError> {
        view(at: offset, count: count).map(\.array)
    }

    /// Reads up to `count` bytes, starting at `offset`.
    ///
    /// - Parameters:
    ///   - offset: The offset of the first byte in the section.
    ///   - count: The largest number of bytes to read.
    /// - Returns: The bytes, or ``ByteReaderError/damaged`` if `offset` is outside the section.
    ///   There are fewer than `count` bytes if the section ends first.
    public func read(at offset: Int, upTo count: Int) -> Result<[UInt8], ByteReaderError> {
        view(at: offset, upTo: count).map(\.array)
    }

    /// Reads up to `count` bytes for code in this library that does not pass them on.
    ///
    /// This does not copy bytes that are in memory.
    ///
    /// - Parameter isScan: A Boolean value that is `true` for a read that costs as much as a scan.
    @usableFromInline
    func view(
        at offset: Int, upTo count: Int, isScan: Bool = false
    ) -> Result<BytesView, ByteReaderError> {
        view(at: offset, count: min(count, self.count(from: offset)), isScan: isScan)
    }

    /// Reads exactly `count` bytes for code in this library that does not pass them on.
    @usableFromInline
    func view(at offset: Int, count: Int, isScan: Bool = false) -> Result<
        BytesView, ByteReaderError
    > {
        // The sum of the offset and the count can overflow, so compare without it
        guard offset >= 0, count >= 0, count <= size - offset else {
            return .failure(.damaged)
        }
        return reader.view(at: start + offset, count: count, isScan: isScan)
    }

    /// Reads up to `count` bytes that you look at once and do not keep.
    ///
    /// A scan costs less than a normal read, so a parser can go through a large part of a file. See
    /// ``ByteReader/scan(at:count:)``.
    ///
    /// - Parameters:
    ///   - offset: The offset of the first byte in the section.
    ///   - count: The largest number of bytes to read.
    /// - Returns: The bytes, or ``ByteReaderError/damaged`` if `offset` is outside the section.
    ///   There are fewer than `count` bytes if the section ends first.
    public func scan(at offset: Int, upTo count: Int) -> Result<[UInt8], ByteReaderError> {
        view(at: offset, upTo: count, isScan: true).map(\.array)
    }

    /// Reads up to `count` bytes, and makes a value from them.
    ///
    /// Use this to read a header with several fields. One read costs less than a separate read for
    /// each field.
    ///
    /// ```swift
    /// // The width and the height of a PNG image are next to each other
    /// let size = header.decode(at: 0, upTo: 8) { bytes in
    ///     (width: bytes.integer(UInt32.self, at: 0, order: .bigEndian),
    ///      height: bytes.integer(UInt32.self, at: 4, order: .bigEndian))
    /// }
    /// ```
    ///
    /// If you leave out both numbers, the closure gets the whole section:
    ///
    /// ```swift
    /// let title = chunk.content.decode { bytes in bytes.text(encoding: .utf8) }
    /// ```
    ///
    /// - Parameters:
    ///   - offset: The offset of the first byte in the section. By default this is the start.
    ///   - count: The largest number of bytes to read. By default the read continues to the end of
    ///     the section, so a large section can go over the read limit.
    ///   - body: A closure that makes a value from the bytes. It gets fewer than `count` bytes if
    ///     the section ends first.
    /// - Returns: The value that the closure returns, or ``ByteReaderError/damaged`` if `offset` is
    ///   outside the section.
    @inlinable
    public func decode<Value>(
        at offset: Int = 0, upTo count: Int = .max, _ body: (_ bytes: RawSpan) -> Value
    ) -> Result<Value, ByteReaderError> {
        switch view(at: offset, upTo: count) {
            case .success(let view): .success(view.withSpan(body))
            case .failure(let error): .failure(error)
        }
    }

    /// Reads all bytes of the section.
    ///
    /// The cost of the read depends on the size of the section, so a large section can go over the
    /// read limit.
    public func readAll() -> Result<[UInt8], ByteReaderError> {
        read(at: 0, count: size)
    }

    /// Reads the whole section into memory, and returns a section that reads from there.
    ///
    /// Use this for a small section from which you read many values. Later reads do not use the
    /// file, so they are faster. They still count against the read limit of this section.
    ///
    /// If the section is already in memory, this function copies nothing and has no cost. So you
    /// can call it for each part of a part.
    ///
    /// - Returns: A section with the same bytes, or a failure if they cannot be read.
    public func loaded() -> Result<ByteSection, ByteReaderError> {
        reader.isInMemory
            ? .success(self) : readAll().map { ByteSection(reader.reader(of: $0)) }
    }

    /// Reads one integer.
    ///
    /// ```swift
    /// let width = header.integer(UInt32.self, at: 0, order: .bigEndian)
    /// ```
    ///
    /// To read several integers that are next to each other, use ``decode(at:upTo:_:)``. One read
    /// costs less than many.
    ///
    /// - Parameters:
    ///   - type: The type of the integer, which also sets the number of bytes to read.
    ///   - offset: The offset of the first byte in the section.
    ///   - order: The order of the bytes. In `.bigEndian`, the most significant byte comes first.
    /// - Returns: The integer, or ``ByteReaderError/damaged`` if a part of it is outside the
    ///   section.
    @inlinable
    public func integer<Value: FixedWidthInteger & ConvertibleFromBytes>(
        _ type: Value.Type, at offset: Int, order: ByteOrder
    ) -> Result<Value, ByteReaderError> {
        // A switch, because the compiler does not specialize `flatMap` here
        switch view(at: offset, count: Value.bitWidth / 8) {
            case .success(let view):
                .success(view.withSpan { $0.load(fromByteOffset: 0, as: type, order) })
            case .failure(let error): .failure(error)
        }
    }

    /// Returns the part of this section that starts at `offset` and has `count` bytes.
    ///
    /// This function reads nothing from the file, so it has no cost.
    ///
    /// - Parameters:
    ///   - offset: The offset of the first byte of the part.
    ///   - count: The number of bytes in the part.
    /// - Returns: The part, or ``ByteReaderError/damaged`` if some of it is outside this section.
    public func section(at offset: Int, count: Int) -> Result<ByteSection, ByteReaderError> {
        // The sum of the offset and the count can overflow, so compare without it
        guard offset >= 0, count >= 0, count <= size - offset else {
            return .failure(.damaged)
        }
        return .success(ByteSection(reader: reader, start: start + offset, size: count))
    }

    /// Returns the part of this section from `offset` to the end.
    ///
    /// This function reads nothing from the file, so it has no cost.
    ///
    /// - Parameter offset: The offset of the first byte of the part.
    /// - Returns: The part, or ``ByteReaderError/damaged`` if `offset` is outside this section. The
    ///   part is empty if `offset` is the end of the section.
    public func section(from offset: Int) -> Result<ByteSection, ByteReaderError> {
        section(at: offset, count: count(from: offset))
    }

    /// Returns the number of bytes from `offset` to the end, or zero if `offset` is outside the
    /// section.
    private func count(from offset: Int) -> Int {
        // If the offset is far below zero, `size - offset` overflows
        (0...size).contains(offset) ? size - offset : 0
    }

    /// Returns a section with the same bytes that has a read limit of its own.
    ///
    /// Use it for a step that reads much more than the others, such as a search through a large
    /// file. The reads of the new section and its parts do not count against the limit of this one.
    ///
    /// ```swift
    /// let offset = file.limited(to: 100 * 1024 * 1024).firstOffset(of: "%%EOF".utf8)
    /// ```
    ///
    /// If this section comes from ``joined(_:)``, the reads also count against the limits of the
    /// sections that you joined.
    ///
    /// - Parameter limit: The total cost of the reads that the new section permits, in bytes.
    /// - Returns: A new section with the same bytes.
    public func limited(to limit: Int) -> ByteSection {
        ByteSection(reader: reader.limited(to: limit), start: start, size: size)
    }
}
