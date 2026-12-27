import Foundation

/// A reader that gives you bytes from any offset in a file, without loading the whole file.
///
/// A binary format stores the offsets and lengths of its parts in the file itself. Your parser must
/// use those numbers, but a damaged or hostile file can contain any value. A byte reader protects
/// your parser in two ways:
///
/// - A read outside the file fails with ``ReadError/damaged``. It does not crash.
/// - Each read has a cost, and the total cost has a limit. A read that goes over the limit fails
///   with ``ReadError/readLimitExceeded``.
///
/// To read a file, use ``file(at:limit:)``. It opens the file, runs your closure and closes the
/// file again:
///
/// ```swift
/// let withFile = ByteReader.file(at: "photo.png")
/// let signature = withFile { reader in
///     reader.read(at: 0, count: 8)
/// }
/// ```
///
/// To read bytes that are already in memory, use ``init(_:limit:)``. A parser works the same way
/// with both.
///
/// Most parsers do not use the reader directly. They create a ``ByteSection`` from it, because a
/// section can also decode integers, list chunks and search for bytes.
///
/// ## The read limit
///
/// A hostile file can keep a parser busy forever. For example, a part can name itself as the next
/// part, so that the parser reads it again and again. The read limit stops such a parser.
///
/// The cost of a read is the number of bytes that you ask for, but at least ``minimumCost``. A read
/// that fails because it is outside the file or over the limit costs nothing.
///
/// The ``defaultLimit`` is enough for most parsers. If one step must read much more than the
/// others, use ``limited(to:)`` to give that step a limit of its own. If a step looks at many
/// bytes but does not keep them, use ``scan(at:count:)``, which costs less.
///
/// - Note: A byte reader is not `Sendable`. To read one file from several tasks, create a reader
///   for each task.
public final class ByteReader {
    /// The read limit of a reader if you do not set one.
    ///
    /// The value is 16 MB. This is enough for the tags of a media file with a large cover picture.
    /// Ogg files store the cover together with the text, so a parser must read both.
    public static let defaultLimit = 16 * 1024 * 1024

    /// The lowest cost of one read, in bytes.
    ///
    /// Even a read of one byte takes time, so it costs as much as a read of this many bytes. The
    /// ``defaultLimit`` permits 262,144 short reads, which take less than a second.
    ///
    /// A valid file can need many short reads. For example, ffmpeg divides the pixels of a PNG file
    /// into chunks of 4 KB, and a parser reads the header of each chunk. If your parser does many
    /// short reads, use this value to choose its limit:
    ///
    /// ```swift
    /// let reader = ByteReader(data, limit: 500_000 * ByteReader.minimumCost)
    /// ```
    public static let minimumCost = 64

    /// The number of bytes that a scan reads for the cost of one byte in a normal read.
    ///
    /// For example, a scan of 64 KB costs as much as a read of 2 KB. See ``scan(at:count:)``.
    public static let scanDiscount = 32

    /// The size of the file, in bytes.
    public let size: Int
    /// The cost that later reads can still use, in bytes. A reader with an ``owner`` ignores it.
    private var budget: Int
    /// The reader that pays for the reads of this one.
    ///
    /// Only a reader of a part in memory has an owner. The part and its file then share one limit.
    private let owner: ByteReader?
    /// The parts of the source that are in memory. A read inside one of them does not call `fill`.
    ///
    /// Parsers go back to the same few headers again and again, and those can be far from each
    /// other. For example, the index of an MP4 file is one large list with small headers. A reader
    /// of bytes in memory keeps all its bytes in the first window.
    private var windows = InlineArray<4, Window>(repeating: Window())
    /// The index of the window that gave the bytes of the last read.
    private var latest = 0
    /// The index of the oldest window, which the next call to `fill` replaces.
    private var oldest = 0
    /// The offset where the last read ended.
    private var lastEnd = 0
    /// The number of calls to `fill` in a row that were far from the read before them.
    private var farFills = 0
    /// The number of bytes that a short read takes from the source, to fill a window.
    ///
    /// The cost of a read does not include the bytes that it reads ahead.
    private let windowSize: Int
    /// Fills a buffer with the bytes at an offset, and returns the number of bytes that it wrote.
    private let fill:
        (_ buffer: UnsafeMutableRawBufferPointer, _ offset: Int) -> Result<Int, ReadError>
    /// The descriptor of the file to close after use, if the reader opened the file itself.
    var openDescriptor: Int32?

    /// Creates a reader that gets its bytes from a closure.
    ///
    /// Use this initializer for a source that is not a file or `Data`, such as the bytes of an
    /// archive that your code decompresses.
    ///
    /// The reader calls `fill` only for bytes that are inside the source, and the closure must fill
    /// the whole buffer. If the source ends too early, return the number of bytes that you wrote.
    /// A read that needs more bytes than that fails with ``ReadError/unreadable(_:)``.
    ///
    /// - Parameters:
    ///   - size: The number of bytes in the source.
    ///   - limit: The total cost of the reads that the reader permits, in bytes. By default there
    ///     is no limit, because a source often gets its bytes from a reader that has one.
    ///   - windowSize: The number of bytes to get from the source for a short read. The reader
    ///     keeps the extra bytes for the next reads. By default it gets no extra bytes.
    ///   - fill: A closure that fills a buffer with the bytes at an offset, and returns the number
    ///     of bytes that it wrote.
    public convenience init(
        size: Int, limit: Int = .max, windowSize: Int = 0,
        fill:
            @escaping (_ buffer: UnsafeMutableRawBufferPointer, _ offset: Int) -> Result<
                Int, ReadError
            >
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

    /// Creates a reader of bytes that are already in memory.
    ///
    /// - Parameters:
    ///   - data: The bytes to read.
    ///   - limit: The total cost of the reads that the reader permits, in bytes.
    public convenience init(_ data: Data, limit: Int = defaultLimit) {
        self.init(data, limit: limit, owner: nil)
    }

    private convenience init(_ data: Data, limit: Int, owner: ByteReader?) {
        self.init(size: data.count, limit: limit, windowSize: 0, owner: owner) { _, _ in
            .success(0)
        }
        windows[0] = Window(data)
    }

    /// Returns a reader of bytes that came from this reader. Both readers share one limit.
    func reader(of data: Data) -> ByteReader {
        ByteReader(data, limit: 0, owner: owner ?? self)
    }

    /// Returns a reader of the same source that has a read limit of its own.
    ///
    /// Use it for a step that reads much more than the others, such as a search through the whole
    /// file. The reads of the new reader do not count against the limit of this one.
    ///
    /// - Parameter limit: The total cost of the reads that the new reader permits, in bytes.
    /// - Returns: A new reader of the same source.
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
    ///   - offset: The offset of the first byte in the file.
    ///   - count: The number of bytes to read.
    /// - Returns: The bytes, or a failure. The error is ``ReadError/damaged`` if a part of the
    ///   range is outside the file, and ``ReadError/readLimitExceeded`` if the read goes over the
    ///   limit. It is ``ReadError/unreadable(_:)`` if the system cannot read the file.
    public func read(at offset: Int, count: Int) -> Result<Data, ReadError> {
        read(at: offset, count: count, cost: count)
    }

    /// Reads exactly `count` bytes that you look at once and do not keep.
    ///
    /// A scan returns the same bytes as ``read(at:count:)``, but costs less, so a parser can go
    /// through a large part of a file. The cost is the number of bytes divided by
    /// ``scanDiscount``, but at least ``minimumCost``.
    ///
    /// The lower cost is for bytes that you release before the next scan. If you keep the bytes,
    /// use ``read(at:count:)``, so that the read limit also limits the memory that you use.
    ///
    /// - Parameters:
    ///   - offset: The offset of the first byte in the file.
    ///   - count: The number of bytes to read.
    /// - Returns: The bytes, or a failure for the same reasons as ``read(at:count:)``.
    public func scan(at offset: Int, count: Int) -> Result<Data, ReadError> {
        read(at: offset, count: count, cost: count / Self.scanDiscount)
    }

    /// Reads exactly `count` bytes, and takes a cost from the budget.
    private func read(at offset: Int, count: Int, cost: Int) -> Result<Data, ReadError> {
        if let error = charge(at: offset, count: count, cost: cost) {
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

    /// Reads exactly `count` bytes, and passes them to a closure that does not keep them.
    ///
    /// Use this for many long reads in a row, because they can all use the same memory.
    ///
    /// - Parameters:
    ///   - offset: The offset of the first byte in the file.
    ///   - count: The number of bytes to read.
    ///   - buffer: The memory for the bytes. Start with an empty value, and pass it to each read.
    ///   - body: A closure that makes a value from the bytes.
    /// - Returns: The value that the closure returns, or a failure for the same reasons as
    ///   ``read(at:count:)``.
    func withBytes<Value>(
        at offset: Int, count: Int, buffer: inout Data, _ body: (UnsafeRawBufferPointer) -> Value
    ) -> Result<Value, ReadError> {
        if let error = charge(at: offset, count: count, cost: count) {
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

    /// Takes the cost of a read from the budget, if the read is inside the source.
    ///
    /// - Returns: The reason why the reader does not permit the read, or `nil` if it does.
    private func charge(at offset: Int, count: Int, cost: Int) -> ReadError? {
        // The sum of the offset and the count can overflow, so compare without it
        guard offset >= 0, count >= 0, offset <= size, count <= size - offset else {
            return .damaged
        }
        return pay(max(cost, Self.minimumCost)) ? nil : .readLimitExceeded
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

    /// Returns the bytes from a window, or `nil` if no window has all of them.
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
    /// `Data` stores up to 14 bytes in the value itself. A slice refers to the memory of the whole
    /// window instead, and each use of it counts references. For a short header, a copy is faster.
    func bytes(at offset: Int, count: Int) -> Data {
        let start = bytes.startIndex + offset
        return count > 14
            ? bytes[start..<start + count]
            : bytes.withUnsafeBytes { bytes in
                Data(UnsafeRawBufferPointer(rebasing: bytes[offset..<offset + count]))
            }
    }
}
