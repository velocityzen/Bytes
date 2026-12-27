/// A part of a file that has a name and a length.
///
/// Many media formats are a sequence of such parts. PNG and RIFF call them chunks, MP4 calls them
/// boxes, and QuickTime calls them atoms. JPEG has segments, FLAC has blocks, and Matroska has
/// elements. This library calls all of them chunks.
///
/// To get the chunks of a section, use ``ByteSection/chunks(layout:from:until:)``.
public struct Chunk {
    /// The name of the chunk, such as `moov`.
    public let name: ChunkName
    /// The bytes of the chunk, without the header and the bytes that follow the content.
    public let content: ByteSection
    /// The size of the content that the file states, in bytes, or `nil` if the file does not state
    /// it.
    ///
    /// This is the same as the size of ``content`` for almost every chunk. It is larger if the
    /// section ends before the chunk does, for example because a download was interrupted. So you
    /// can use it to find a file that is not complete.
    ///
    /// The value is `nil` for a chunk that continues to the end of the section because the file
    /// does not contain its real length. ``ChunkLayout`` says when a layout permits this.
    public let statedSize: Int?
}

/// The way in which a format stores the name and the length of each chunk.
///
/// To read a format with another layout, use ``unfold(from:until:_:)``.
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
    ///
    /// A length of `0xFFFFFFFF` means that the real length is not known or does not fit, as in RF64
    /// files with more than 4 GB of sound. The chunk then continues to the end of the section, so
    /// the list does not contain the chunks after it.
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
    /// The layout of CAF files, the Core Audio Format of Apple. The first chunk is at offset 8.
    ///
    /// The name comes first, then the length. The length is big-endian, has eight bytes and does
    /// not include the header. A length of -1 means that the chunk continues to the end of the
    /// section.
    case caf
    /// The layout of MIDI files.
    ///
    /// The name comes first, then the length. The length is big-endian and does not include the
    /// header. Nothing follows the content.
    case midi
    /// The layout of ICNS files, which contain the icons of Apple apps. The first chunk is at
    /// offset 8.
    ///
    /// The name comes first, then the length. The length is big-endian and includes the header.
    case icns
    /// The layout of JPEG files.
    ///
    /// The name is a marker of two bytes, such as `ChunkName(code: 0xFFE1)` for Exif data. The
    /// length is big-endian, has two bytes and does not include the marker. The content does not
    /// include the length. A marker that has no length, such as the start of the image, has no
    /// content. Before a marker, a file can have any number of filling bytes with the value `0xFF`.
    ///
    /// The file does not contain the length of the compressed image. So the first `0xFFDA` chunk,
    /// which starts the image, continues to the end of the section.
    case jpeg
    /// The layout of the metadata in FLAC files. The first chunk is at offset 4.
    ///
    /// The name is the number of the block type, such as `ChunkName(code: 4)` for the comments. The
    /// length is big-endian, has three bytes and does not include the header. The list ends at the
    /// block that is marked as the last one, because the sound follows it.
    case flac
    /// The layout of Matroska and WebM files, which is called EBML.
    ///
    /// The name is a number of one to four bytes, such as `ChunkName(code: 0x1654AE6B)` for the
    /// tracks. The length has one to eight bytes and does not include the header. If the length is
    /// unknown, as in a live recording, the chunk continues to the end of the section.
    case ebml

    /// The number of bytes in the shortest header.
    fileprivate var shortestHeader: Int {
        switch self {
            case .jpeg, .ebml: 2
            case .flac: 4
            case .iso, .riff, .iff, .png, .midi, .icns: 8
            case .caf: 12
        }
    }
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
    /// If the file can end in the middle of a chunk, use
    /// ``chunks(layout:from:canEndEarly:until:)``. This function fails for such a file, except in
    /// the layouts ``ChunkLayout/riff`` and ``ChunkLayout/iff``.
    ///
    /// - Parameters:
    ///   - layout: The layout of the chunks.
    ///   - offset: The offset of the first chunk.
    ///   - isLast: A closure that returns `true` for the last chunk to list. The result includes
    ///     that chunk. By default the function lists all chunks.
    /// - Returns: The chunks in the order of the file, or ``ByteReaderError/damaged`` if `offset`
    ///   is negative or the length of a chunk is not valid. The list is empty if `offset` is after
    ///   the end of the section.
    public func chunks(
        layout: ChunkLayout, from offset: Int = 0,
        until isLast: (_ chunk: Chunk) -> Bool = { _ in false }
    ) -> Result<[Chunk], ByteReaderError> {
        chunks(layout: layout, from: offset, canEndEarly: false, until: isLast)
    }

    /// Lists the chunks in this section, which can end in the middle of a chunk.
    ///
    /// A file can end early, for example because a download was interrupted. This example lists the
    /// boxes that are in an MP4 file, and then only those that are complete:
    ///
    /// ```swift
    /// let boxes = file.chunks(layout: .iso, canEndEarly: true)
    /// let complete = boxes.map { boxes in boxes.filter { $0.statedSize == $0.content.size } }
    /// ```
    ///
    /// The last chunk has the bytes up to the end of the section, and its ``Chunk/statedSize`` is
    /// larger than its content. If the section ends in the middle of a header, the list ends before
    /// that chunk. A length that is not valid in any file, such as a box that is shorter than its
    /// own header, is still damage.
    ///
    /// - Parameters:
    ///   - layout: The layout of the chunks.
    ///   - offset: The offset of the first chunk.
    ///   - canEndEarly: A Boolean value that indicates whether the section can end in the middle of
    ///     a chunk. If it is `false`, this function is the same as ``chunks(layout:from:until:)``.
    ///   - isLast: A closure that returns `true` for the last chunk to list. The result includes
    ///     that chunk. By default the function lists all chunks.
    /// - Returns: The chunks in the order of the file, or ``ByteReaderError/damaged`` if `offset`
    ///   is negative or the length of a chunk is not valid. The list is empty if `offset` is after
    ///   the end of the section.
    public func chunks(
        layout: ChunkLayout, from offset: Int = 0, canEndEarly: Bool,
        until isLast: (_ chunk: Chunk) -> Bool = { _ in false }
    ) -> Result<[Chunk], ByteReaderError> {
        unfold(from: offset, until: isLast) { offset in
            // If too few bytes are left for a header, they are padding, or the zeros at the end
            // of a QuickTime list
            offset <= lastChunkOffset(layout)
                ? chunk(layout, at: offset, canEndEarly: canEndEarly) : .success(nil)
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
    ///   ``ByteReaderError/damaged`` if `offset` is negative or the length of a chunk is not valid.
    public func chunk(
        named name: ChunkName, layout: ChunkLayout, from offset: Int = 0
    ) -> Result<ByteSection?, ByteReaderError> {
        chunk(named: name, layout: layout, from: offset, canEndEarly: false)
    }

    /// Returns the content of the first chunk with the given name, in a section that can end in the
    /// middle of a chunk.
    ///
    /// If the section ends in the middle of the chunk that you look for, the content is the part
    /// that is there. To find out if a part is missing, use
    /// ``chunks(layout:from:canEndEarly:until:)``, because a ``Chunk`` has the size that the file
    /// states.
    ///
    /// - Parameters:
    ///   - name: The name of the chunk.
    ///   - layout: The layout of the chunks.
    ///   - offset: The offset of the first chunk to look at.
    ///   - canEndEarly: A Boolean value that indicates whether the section can end in the middle of
    ///     a chunk. If it is `false`, this function is the same as ``chunk(named:layout:from:)``.
    /// - Returns: The content of the chunk, or `nil` if no chunk has the name. The error is
    ///   ``ByteReaderError/damaged`` if `offset` is negative or the length of a chunk is not valid.
    public func chunk(
        named name: ChunkName, layout: ChunkLayout, from offset: Int = 0, canEndEarly: Bool
    ) -> Result<ByteSection?, ByteReaderError> {
        // This does not use `chunks`, because it needs no array of the chunks before the match
        var offset = offset
        while offset <= lastChunkOffset(layout) {
            switch chunk(layout, at: offset, canEndEarly: canEndEarly) {
                case .failure(let error): return .failure(error)
                case .success(nil): return .success(nil)
                case .success(let (chunk, _)?) where chunk.name == name:
                    return .success(chunk.content)
                case .success(let (_, next)?): offset = next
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
    /// - Returns: The part after the header, or ``ByteReaderError/damaged`` if the section has
    ///   fewer than 12 bytes.
    public func form() -> Result<ByteSection, ByteReaderError> {
        section(from: 12)
    }

    /// The last offset at which enough bytes are left for the shortest header of a chunk.
    ///
    /// The value is at least -1, also in a section that is too short for a header. So a negative
    /// offset always leads to a read, which fails, and never looks like the end of the chunks.
    private func lastChunkOffset(_ layout: ChunkLayout) -> Int {
        max(-1, size - layout.shortestHeader)
    }

    /// Reads the header of the chunk at `offset`.
    ///
    /// - Returns: The chunk and the offset of the next one, which is always larger than `offset`.
    ///   The result is `nil` if the section ends in the middle of the header and `canEndEarly` is
    ///   `true`.
    private func chunk(
        _ layout: ChunkLayout, at offset: Int, canEndEarly: Bool
    ) -> Result<(value: Chunk, next: Int)?, ByteReaderError> {
        // Two switches, because the compiler does not specialize a chain of `Result` functions here,
        // and a file can have very many chunks
        let header = decode(at: offset, upTo: 16) { bytes in
            // This can overflow for an offset that is not valid, for which no closure runs
            let available = size - offset
            return switch layout {
                case .jpeg: ChunkExtent(jpeg: bytes, available: available)
                case .flac: ChunkExtent(flac: bytes, available: available)
                case .ebml: ChunkExtent(ebml: bytes, available: available)
                default: ChunkExtent(bytes, layout, available: available)
            }
        }
        let extent: ChunkExtent
        switch header {
            case .success(let value?): extent = value
            case .success(nil):
                let marker = layout == .jpeg ? lastFillingByte(from: offset) : .success(offset)
                return marker.flatMap { marker in
                    if marker > offset {
                        return chunk(layout, at: marker, canEndEarly: canEndEarly)
                    }
                    return canEndEarly ? .success(nil) : .failure(.damaged)
                }
            case .failure(let error): return .failure(error)
        }
        let start = offset + extent.header
        // The header is inside the section, so this is not negative
        let isCut = canEndEarly && extent.content > size - start
        switch section(at: start, count: isCut ? size - start : extent.content) {
            case .success(let content):
                let end = start + content.size
                // A file can end without the last padding byte or checksum
                let next = end + min(isCut ? 0 : extent.trailer, size - end)
                let chunk = Chunk(name: extent.name, content: content, statedSize: extent.stated)
                return .success((chunk, next))
            case .failure(let error): return .failure(error)
        }
    }

    /// Returns the offset of the last byte in a row of filling bytes in a JPEG file, which is the
    /// first byte of the marker.
    ///
    /// The row can be as long as the file. This is a loop, because a function that calls itself for
    /// each part of the row can use all of the stack.
    private func lastFillingByte(from offset: Int) -> Result<Int, ByteReaderError> {
        var offset = offset
        while true {
            let filling = decode(at: offset, upTo: 16) { bytes in
                bytes.byteOffsets.first { bytes[$0] != 0xFF } ?? bytes.byteCount
            }
            switch filling {
                case .success(16): offset += 15
                case .success(let count): return .success(offset + max(count, 1) - 1)
                case .failure(let error): return .failure(error)
            }
        }
    }
}

/// The name of a chunk and the sizes of its parts, in bytes.
private struct ChunkExtent {
    let name: ChunkName
    /// The size of the header.
    let header: Int
    /// The size of the content. It is negative if the header is not valid.
    let content: Int
    /// The size of what follows the content, such as padding or a checksum.
    let trailer: Int
    /// The size of the content that the file states, or `nil` if it does not state one.
    let stated: Int?

    /// A header that is not valid in any file.
    private static let invalid = ChunkExtent(
        name: ChunkName(code: 0), header: 0, content: -1, trailer: 0, stated: nil)

    private init(name: ChunkName, header: Int, content: Int, trailer: Int, stated: Int?) {
        self.name = name
        self.header = header
        self.content = content
        self.trailer = trailer
        self.stated = stated
    }

    /// Decodes a header with a name of four characters, in a section that has `available` bytes
    /// from there.
    ///
    /// Returns `nil` if the header is not complete. The content can be longer than the section.
    init?(_ bytes: RawSpan, _ layout: ChunkLayout, available: Int) {
        let isNameFirst = layout != .iso && layout != .png
        let order: ByteOrder = layout == .riff ? .littleEndian : .bigEndian
        guard let name = bytes.name(at: isNameFirst ? 0 : 4),
            let length = bytes.integer(UInt32.self, at: isNameFirst ? 4 : 0, order: order)
        else {
            return nil
        }
        var header = 8
        // On a device with 32 bits, a length can be more than the largest `Int`
        var content = Int(clamping: length)
        var stated: Int? = content
        var trailer = 0
        switch layout {
            // Zero means that the box continues to the end
            case .iso where length == 0:
                content = available - header
                stated = nil
            // One means that a length of 64 bits follows the name
            case .iso where length == 1:
                guard let long = bytes.integer(UInt64.self, at: 8, order: .bigEndian) else {
                    return nil
                }
                header = 16
                content = long < 16 ? -1 : Int(clamping: long - 16)
                stated = content
            case .iso, .icns:
                content -= header
                stated = content
            case .png: trailer = 4
            case .caf:
                guard let long = bytes.integer(Int64.self, at: 4, order: .bigEndian) else {
                    return nil
                }
                header = 12
                // Minus one means that the chunk continues to the end
                stated = long == -1 ? nil : Int(clamping: long)
                content = stated ?? available - header
            // The real length does not fit into 32 bits
            case .riff where length == .max:
                content = available - header
                stated = nil
            // If no chunk follows a `data` chunk without a length, it contains the sound of a
            // recording that was interrupted
            case .riff
            where length == 0 && name == "data" && bytes.byteCount >= 12
                && (8..<12).contains(where: { !(0x20...0x7E).contains(bytes[$0]) }):
                content = available - header
                stated = nil
            case .riff, .iff:
                content = min(content, available - header)
                trailer = content % 2
            default: break
        }
        self.init(name: name, header: header, content: content, trailer: trailer, stated: stated)
    }

    /// Decodes the marker and the length of a segment in a JPEG file.
    ///
    /// Returns `nil` also if so many filling bytes come first that the header is not in `bytes`.
    init?(jpeg bytes: RawSpan, available: Int) {
        // A marker starts with the byte FF, and more bytes with this value can come before it
        guard let place = bytes.byteOffsets.first(where: { bytes[$0] != 0xFF }) else {
            return nil
        }
        guard place > 0 else {
            self = .invalid
            return
        }
        let marker = bytes[place]
        let name = ChunkName(code: 0xFF00 | UInt32(marker))
        // These markers have no length
        if marker == 0x01 || (0xD0...0xD9).contains(marker) {
            self.init(name: name, header: place + 1, content: 0, trailer: 0, stated: 0)
            return
        }
        guard let length = bytes.integer(UInt16.self, at: place + 1, order: .bigEndian) else {
            return nil
        }
        let header = place + 3
        // The length of the image is only the length of the parameters before it
        let stated = marker == 0xDA ? nil : Int(length) - 2
        self.init(
            name: name, header: header, content: stated ?? available - header, trailer: 0,
            stated: stated)
    }

    /// Decodes the header of a metadata block in a FLAC file.
    init?(flac bytes: RawSpan, available: Int) {
        guard let length = bytes.integer(at: 1, count: 3, order: .bigEndian) else {
            return nil
        }
        // The first bit marks the last block, and the sound follows that block
        let isLast = bytes[0] & 0x80 != 0
        self.init(
            name: ChunkName(code: UInt32(bytes[0] & 0x7F)), header: 4, content: length,
            trailer: isLast ? available - 4 - length : 0, stated: length)
    }

    /// Decodes the header of an element in a Matroska file.
    init?(ebml bytes: RawSpan, available: Int) {
        // The number of zero bits at the start of a number tells how many bytes follow the first
        let nameCount = bytes[0].leadingZeroBitCount + 1
        guard nameCount <= 4 else {
            self = .invalid
            return
        }
        guard nameCount < bytes.byteCount,
            let code = bytes.integer(at: 0, count: nameCount, order: .bigEndian)
        else {
            return nil
        }
        let lengthCount = bytes[nameCount].leadingZeroBitCount + 1
        guard lengthCount <= 8 else {
            self = .invalid
            return
        }
        let header = nameCount + lengthCount
        guard header <= bytes.byteCount else {
            return nil
        }
        // The bit that ends the zeros is not a part of the length, but it is a part of the name
        var length = UInt64(bytes[nameCount]) & 0xFF >> lengthCount
        for place in nameCount + 1..<header {
            length = length << 8 | UInt64(bytes[place])
        }
        // If all bits are one, the length is unknown
        let stated = length == 1 << (7 * lengthCount) - 1 ? nil : Int(clamping: length)
        self.init(
            name: ChunkName(code: UInt32(code)), header: header,
            content: stated ?? available - header, trailer: 0, stated: stated)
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
