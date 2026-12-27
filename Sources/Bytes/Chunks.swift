/// A part of a file that has a name and a length.
///
/// Many media formats are a sequence of such parts. PNG and RIFF call them chunks, MP4 calls them
/// boxes, and QuickTime calls them atoms. This library calls all of them chunks.
///
/// To get the chunks of a section, use ``ByteSection/chunks(layout:from:until:)``.
public struct Chunk {
    /// The name of the chunk, such as `moov`.
    public let name: ChunkName
    /// The bytes of the chunk, without the header and the bytes that follow the content.
    public let content: ByteSection
}

/// The way in which a format stores the name and the length of each chunk.
public enum ChunkLayout: Sendable {
    /// The layout of ISO media files, such as MP4, MOV and HEIC.
    ///
    /// The length comes first, then the name. The length is big-endian and includes the header. A
    /// length of zero means that the chunk continues to the end of the section.
    case iso
    /// The layout of RIFF files, such as WAV, AVI and WebP.
    ///
    /// The name comes first, then the length. The length is little-endian and does not include the
    /// header. If the length is odd, one more byte follows the content.
    ///
    /// A program that is interrupted during a recording cannot write the correct length. If the
    /// last chunk is longer than the section, its content ends where the section ends. If a `data`
    /// chunk has a length of zero and no chunk follows it, it contains the rest of the section.
    ///
    /// To find out if a chunk follows, the library looks at the next four bytes. If they are all
    /// visible ASCII characters or spaces, they are the name of a chunk. So in the rare case that
    /// the sound starts with such bytes, the `data` chunk is empty. It is also empty if fewer than
    /// four bytes are left.
    case riff
    /// The layout of IFF files, such as AIFF.
    ///
    /// The name comes first, then the length. The length is big-endian and does not include the
    /// header. If the length is odd, one more byte follows the content. If the last chunk is longer
    /// than the section, its content ends where the section ends.
    case iff
    /// The layout of PNG files.
    ///
    /// The length comes first, then the name. The length is big-endian and includes only the
    /// content. A checksum of four bytes follows the content. The library does not use it.
    case png

    /// The number of bytes in the shortest header of a chunk.
    fileprivate static let headerLength = 8
}

extension ByteSection {
    /// Lists the chunks in this section.
    ///
    /// The chunks must follow one another without a gap. This example lists the chunks of a PNG
    /// file, which start after a signature of 8 bytes:
    ///
    /// ```swift
    /// let chunks = ByteSection(reader).chunks(layout: .png, from: 8)
    /// ```
    ///
    /// This function reads only the header of each chunk, so a large chunk costs no more than a
    /// small one. If you need one chunk, use ``chunk(named:layout:from:)``, which stops as soon as
    /// it finds the chunk.
    ///
    /// - Parameters:
    ///   - layout: The layout of the chunks.
    ///   - offset: The offset of the first chunk.
    ///   - isLast: A closure that returns `true` for the last chunk to list. The result includes
    ///     that chunk. By default the function lists all chunks.
    /// - Returns: The chunks in the order of the file, or ``ReadError/damaged`` if `offset` is
    ///   negative or the length of a chunk is not valid. The list is empty if `offset` is after the
    ///   end of the section.
    public func chunks(
        layout: ChunkLayout, from offset: Int = 0,
        until isLast: (_ chunk: Chunk) -> Bool = { _ in false }
    ) -> Result<[Chunk], ReadError> {
        unfold(from: offset, until: isLast) { offset in
            // If too few bytes are left for a header, they are padding, or the zeros at the end
            // of a QuickTime list
            offset <= lastChunkOffset
                ? chunk(layout, at: offset).map(Optional.some) : .success(nil)
        }
    }

    /// Returns the content of the first chunk with the given name.
    ///
    /// Chunks can contain other chunks. To find one of those, use the result of one search for the
    /// next one. This example finds the `mvhd` box inside the `moov` box of an MP4 file:
    ///
    /// ```swift
    /// let header = ByteSection(reader)
    ///     .chunk(named: "moov", layout: .iso)
    ///     .flatMapFound { movie in movie.chunk(named: "mvhd", layout: .iso) }
    /// ```
    ///
    /// This function reads only the headers of the chunks up to the one that it finds.
    ///
    /// - Parameters:
    ///   - name: The name of the chunk.
    ///   - layout: The layout of the chunks.
    ///   - offset: The offset of the first chunk to look at.
    /// - Returns: The content of the chunk, or `nil` if no chunk has the name. The error is
    ///   ``ReadError/damaged`` if `offset` is negative or the length of a chunk is not valid.
    public func chunk(
        named name: ChunkName, layout: ChunkLayout, from offset: Int = 0
    ) -> Result<ByteSection?, ReadError> {
        // This does not use `chunks`, because it needs no array of the chunks before the match
        var offset = offset
        while offset <= lastChunkOffset {
            switch chunk(layout, at: offset) {
                case .failure(let error): return .failure(error)
                case .success(let (chunk, _)) where chunk.name == name:
                    return .success(chunk.content)
                case .success(let (_, next)): offset = next
            }
        }
        return .success(nil)
    }

    /// Returns the part of a RIFF or IFF file that contains its chunks.
    ///
    /// These files start with a header of 12 bytes. It contains the name `RIFF` or `FORM`, a
    /// length, and four characters for the format, such as `WAVE`. The chunks start after it.
    ///
    /// ```swift
    /// let chunks = ByteSection(reader)
    ///     .form()
    ///     .flatMap { form in form.chunks(layout: .riff) }
    /// ```
    ///
    /// This function reads nothing from the file, so it does not make sure that the file has such a
    /// header. It also ignores the length in the header, because the length is often wrong. For
    /// example, a program that is interrupted during a recording cannot write the correct length.
    ///
    /// - Returns: The part after the header, or ``ReadError/damaged`` if the section has fewer than
    ///   12 bytes.
    public func form() -> Result<ByteSection, ReadError> {
        section(from: 12)
    }

    /// The last offset at which enough bytes are left for the header of a chunk.
    ///
    /// The value is at least -1, also in a section that is too short for a header. So a negative
    /// offset always leads to a read, which fails, and never looks like the end of the chunks.
    private var lastChunkOffset: Int {
        max(-1, size - ChunkLayout.headerLength)
    }

    /// Reads the header of the chunk at `offset`.
    ///
    /// - Returns: The chunk and the offset of the next one, which is always larger than `offset`.
    private func chunk(_ layout: ChunkLayout, at offset: Int) -> Result<
        (value: Chunk, next: Int), ReadError
    > {
        // Two switches, because the compiler does not specialize a chain of `Result` functions here,
        // and a file can have very many chunks
        let header = decode(at: offset, upTo: 16) {
            ChunkExtent($0, layout, available: size - offset)
        }
        let extent: ChunkExtent
        switch header {
            case .success(let value?): extent = value
            case .success(nil): return .failure(.damaged)
            case .failure(let error): return .failure(error)
        }
        switch section(at: offset + extent.header, count: extent.content) {
            case .success(let content):
                let end = offset + extent.header + extent.content
                // A file can end without the last padding byte or checksum
                let next = end + min(extent.trailer, size - end)
                return .success((Chunk(name: extent.name, content: content), next))
            case .failure(let error): return .failure(error)
        }
    }
}

/// The name of a chunk and the sizes of its parts, in bytes.
private struct ChunkExtent {
    let name: ChunkName
    /// The size of the header.
    let header: Int
    /// The size of the content.
    let content: Int
    /// The size of the padding or the checksum that follows the content.
    let trailer: Int

    /// Decodes the header of a chunk.
    ///
    /// Returns `nil` if the length is not valid, or if it is larger than the number of bytes that
    /// are `available`.
    init?(_ bytes: RawSpan, _ layout: ChunkLayout, available: Int) {
        let isLengthFirst =
            switch layout {
                case .iso, .png: true
                case .riff, .iff: false
            }
        let order: ByteOrder =
            switch layout {
                case .riff: .littleEndian
                case .iso, .iff, .png: .bigEndian
            }
        guard let name = bytes.name(at: isLengthFirst ? 4 : 0),
            let length = bytes.integer(UInt32.self, at: isLengthFirst ? 0 : 4, order: order)
        else {
            return nil
        }
        self.name = name

        var header = 8
        // On a device with 32 bits, a length can be more than the largest `Int`
        var content = Int(clamping: length)
        if layout == .riff || layout == .iff {
            content = min(content, max(0, available - header))
        }
        // If no chunk follows a `data` chunk without a length, it contains the sound of a recording
        // that was interrupted
        if layout == .riff, length == 0, name == "data",
            let next = bytes.name(at: header), !next.isASCII
        {
            content = available - header
        }
        if layout == .iso {
            switch length {
                // Zero means that the box continues to the end
                case 0: content = available - header
                // One means that a length of 64 bits follows the name
                case 1:
                    header = 16
                    guard
                        let long = bytes.integer(UInt64.self, at: 8, order: .bigEndian).flatMap(
                            Int.init(exactly:)), long >= header
                    else {
                        return nil
                    }
                    content = long - header
                default: content -= header
            }
        }
        guard content >= 0, content <= available - header else {
            return nil
        }
        self.header = header
        self.content = content
        self.trailer =
            switch layout {
                case .iso: 0
                case .riff, .iff: content % 2
                case .png: 4
            }
    }
}

extension RawSpan {
    /// Returns the chunk name at `offset`.
    ///
    /// - Parameter offset: The offset of the first byte of the name.
    /// - Returns: The name, or `nil` if fewer than four bytes are left at `offset`.
    @inlinable
    public func name(at offset: Int) -> ChunkName? {
        integer(UInt32.self, at: offset, order: .bigEndian).map(ChunkName.init(code:))
    }
}
