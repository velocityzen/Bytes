import Foundation

/// Reads parts of one file at any offset, without loading the whole file.
///
/// A parser takes its offsets and lengths from the file itself, so a damaged or hostile file can
/// ask for any part. The reader protects the parser in two ways:
///
/// - A read outside the file fails with ``ReadError/damaged``.
/// - Each read has a cost, and the total cost has a limit. A read over the limit fails with
///   ``ReadError/readLimitExceeded``. A file that sends its parser in circles stops there.
public final class ByteReader {
    /// The limit on the total cost of all reads, in bytes, if the caller sets none.
    ///
    /// It is large enough for tags that contain a large cover picture. Ogg files store the cover
    /// together with the text, so the parser must read both.
    public static let defaultLimit = 16 * 1024 * 1024
    /// The lowest cost of one read, in bytes. Even a short read takes time.
    ///
    /// The default limit permits 262,144 short reads, which take less than a second. A valid file
    /// can need many of them. For example, ffmpeg divides the pixels of a PNG file into chunks of
    /// 4 KB, and a parser reads the header of each chunk.
    ///
    /// Use this value to choose a limit for a parser that reads many short parts.
    public static let minimumCost = 64
    /// How much less a byte costs if the parser only looks at it and does not keep it.
    public static let scanDiscount = 32

    /// The size of the file, in bytes.
    public let size: Int
    /// The cost that is left for later reads, in bytes. It has no use if there is an ``owner``.
    private var budget: Int
    /// The reader that pays for the reads of this one. A reader over a part in memory has one, so
    /// that the whole file has one limit.
    private let owner: ByteReader?
    /// The parts of the source that later reads can take without a call to `fill`.
    ///
    /// Parsers go back to the same few headers again and again, and those can be far from each
    /// other. For example, the index of an MP4 file is one large list with small headers. A reader
    /// in memory keeps all its bytes in the first window.
    private var windows = InlineArray<4, Window>(repeating: Window())
    /// The index of the window that gave the bytes of the last read.
    private var latest = 0
    /// The index of the window that was filled first, and is replaced next.
    private var oldest = 0
    /// The offset where the last read ended.
    private var lastEnd = 0
    /// The number of calls to `fill` in a row that were each far from the read before them.
    private var farFills = 0
    /// The number of bytes that a short read takes from the source, to fill a window.
    ///
    /// The cost of a read does not include the bytes ahead.
    private let windowSize: Int
    /// Fills a buffer from an offset and returns the number of bytes it read.
    private let fill: (UnsafeMutableRawBufferPointer, Int) -> Result<Int, ReadError>
    /// The descriptor of the file to close after use, if the reader opened the file itself.
    var openDescriptor: Int32?

    /// Creates a reader over any source of bytes.
    ///
    /// - Parameters:
    ///   - size: The number of bytes in the source.
    ///   - limit: The total cost of the reads that this reader permits. The default is no limit,
    ///     for a source whose parts come from readers with limits of their own.
    ///   - windowSize: The number of bytes to read ahead. The default is zero, for a source
    ///     where each byte has a cost.
    ///   - fill: Fills a buffer from an offset and returns the number of bytes it read.
    public convenience init(
        size: Int, limit: Int = .max, windowSize: Int = 0,
        fill: @escaping (UnsafeMutableRawBufferPointer, Int) -> Result<Int, ReadError>
    ) {
        self.init(size: size, limit: limit, windowSize: windowSize, owner: nil, fill: fill)
    }

    private init(
        size: Int, limit: Int, windowSize: Int, owner: ByteReader?,
        fill: @escaping (UnsafeMutableRawBufferPointer, Int) -> Result<Int, ReadError>
    ) {
        self.size = size
        self.budget = limit
        self.owner = owner
        self.windowSize = windowSize
        self.fill = fill
    }

    /// Creates a reader over bytes in memory.
    public convenience init(_ data: Data, limit: Int = defaultLimit) {
        self.init(data, limit: limit, owner: nil)
    }

    private convenience init(_ data: Data, limit: Int, owner: ByteReader?) {
        self.init(size: data.count, limit: limit, windowSize: 0, owner: owner) { _, _ in
            .success(0)
        }
        windows[0] = Window(data)
    }

    /// Creates a reader over bytes that this reader gave. Its reads count against the same limit.
    func reader(of data: Data) -> ByteReader {
        ByteReader(data, limit: 0, owner: owner ?? self)
    }

    /// Returns a reader of the same source with a limit of its own.
    ///
    /// Use it for a step that reads much more than the others, such as a search through the whole
    /// file. Its reads do not count against the limit of this reader.
    ///
    /// - Parameter limit: The total cost of the reads that the new reader permits, in bytes.
    public func limited(to limit: Int) -> ByteReader {
        let reader = ByteReader(size: size, limit: limit, windowSize: windowSize, fill: fill)
        // A reader in memory has all its bytes in a window
        reader.windows = windows
        reader.latest = latest
        reader.oldest = oldest
        return reader
    }

    /// Reads exactly `count` bytes, starting at `offset`.
    ///
    /// - Parameters:
    ///   - offset: The offset of the first byte.
    ///   - count: The number of bytes.
    ///   - isScan: If this is `true`, the read costs less, because the parser goes through the
    ///     bytes once and does not keep them.
    /// - Returns: The bytes, or a failure if the range is not inside the file, the cost is over
    ///   the limit, or the file cannot be read.
    public func read(
        at offset: Int, count: Int, isScan: Bool = false
    ) -> Result<Data, ReadError> {
        if let error = charge(at: offset, count: count, isScan: isScan) {
            return .failure(error)
        }
        let isNear = (-windowSize...windowSize).contains(offset - lastEnd)
        lastEnd = offset + count
        if let data = kept(at: offset, count: count) {
            return .success(data)
        }
        farFills = isNear ? 0 : farFills + 1
        // After many large steps the next step is probably as large, and does not use a window
        let isAhead = count < windowSize && farFills <= 2 * windows.count
        var data = Data(count: isAhead ? max(count, min(windowSize, size - offset)) : count)
        // One closure for the check and the window, because each closure more counts references
        return data.withUnsafeMutableBytes { fill($0, offset) }.flatMap { filled in
            guard filled >= count else {
                return .failure(.endedEarly)
            }
            guard isAhead else {
                return .success(data)
            }
            windows[oldest] = Window(data.prefix(filled), at: offset)
            latest = oldest
            oldest = (oldest + 1) % windows.count
            return .success(data.prefix(count))
        }
    }

    /// Reads exactly `count` bytes, and gives them to a body that does not keep them.
    ///
    /// This is for many long reads after one another, because they all use the same memory.
    ///
    /// - Parameters:
    ///   - offset: The offset of the first byte.
    ///   - count: The number of bytes.
    ///   - buffer: The memory for the bytes. Start with an empty value, and use it for all reads.
    ///   - body: Makes a value from the bytes.
    func withBytes<Value>(
        at offset: Int, count: Int, buffer: inout Data, _ body: (UnsafeRawBufferPointer) -> Value
    ) -> Result<Value, ReadError> {
        if let error = charge(at: offset, count: count, isScan: false) {
            return .failure(error)
        }
        lastEnd = offset + count
        if let data = kept(at: offset, count: count) {
            return .success(data.withUnsafeBytes(body))
        }
        if buffer.count < count {
            buffer = Data(count: count)
        }
        return buffer.withUnsafeMutableBytes { bytes in
            let bytes = UnsafeMutableRawBufferPointer(rebasing: bytes[..<count])
            return fill(bytes, offset).flatMap { filled in
                filled >= count
                    ? .success(body(UnsafeRawBufferPointer(bytes))) : .failure(.endedEarly)
            }
        }
    }

    /// Takes the cost of a read from the budget.
    ///
    /// - Returns: The reason why the read is not permitted, or `nil`.
    private func charge(at offset: Int, count: Int, isScan: Bool) -> ReadError? {
        // The sum of the offset and the count can overflow, so compare without it
        guard offset >= 0, count >= 0, offset <= size, count <= size - offset else {
            return .damaged
        }
        let cost = max(isScan ? count / Self.scanDiscount : count, Self.minimumCost)
        return pay(cost) ? nil : .readLimitExceeded
    }

    /// Takes a cost from the budget. Returns `false`, and takes nothing, if too little is left.
    private func pay(_ cost: Int) -> Bool {
        if let owner {
            return owner.pay(cost)
        }
        guard cost <= budget else {
            return false
        }
        budget -= cost
        return true
    }

    /// Returns the bytes from a window, or `nil` if no window has them all.
    ///
    /// The range must be inside the source, so that the sum of the offset and the count is valid.
    private func kept(at offset: Int, count: Int) -> Data? {
        for step in windows.indices {
            // Most reads are close to the last one, so its window comes first
            let index = (latest + step) % windows.count
            let range = windows[index].range
            // This looks only at the numbers, because a use of the bytes counts a reference
            if range.lowerBound <= offset, offset + count <= range.upperBound {
                latest = index
                return windows[index].bytes(at: offset - range.lowerBound, count: count)
            }
        }
        return nil
    }
}

extension ReadError {
    /// The source has fewer bytes than its size says.
    fileprivate static let endedEarly = ReadError.unreadable("it got shorter while it was read")
}

/// A part of a source that is in memory.
private struct Window {
    /// The offsets of the bytes in the source.
    let range: Range<Int>
    private let bytes: Data

    init(_ bytes: Data = Data(), at start: Int = 0) {
        self.range = start..<start + bytes.count
        self.bytes = bytes
    }

    /// Returns `count` bytes, starting at `offset` in the window.
    ///
    /// `Data` keeps up to 14 bytes in the value itself. A slice refers to the memory of the whole,
    /// and each use of it then counts references. For a header, a copy costs less.
    func bytes(at offset: Int, count: Int) -> Data {
        let start = bytes.startIndex + offset
        return count > 14
            ? bytes[start..<start + count]
            : bytes.withUnsafeBytes { bytes in
                Data(UnsafeRawBufferPointer(rebasing: bytes[offset..<offset + count]))
            }
    }
}
