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
/// To read bytes that are already in memory, create a reader from an array or from `Data`. A parser
/// works the same way with all of them.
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
    /// let reader = ByteReader(bytes, limit: 500_000 * ByteReader.minimumCost)
    /// ```
    public static let minimumCost = 64

    /// The number of bytes that a scan reads for the cost of one byte in a normal read.
    ///
    /// For example, a scan of 64 KB costs as much as a read of 2 KB. See ``scan(at:count:)``.
    public static let scanDiscount = 32

    /// The largest number of bytes for which a read takes memory before the source gives any bytes.
    private static let firstStep = 16 * 1024 * 1024

    /// The size of the file, in bytes.
    public let size: Int
    /// The cost that later reads can still use, in bytes. A reader that is ``isPart`` ignores it.
    private var budget: Int
    /// The reader that this one comes from.
    ///
    /// For a part in memory, it pays for the reads, so the part and its file share one limit. For a
    /// reader with a limit of its own, it is the first reader of the source, which knows if the
    /// file is closed. One property for both counts fewer references than two.
    private let parent: ByteReader?
    /// A Boolean value that is `true` for a part in memory that came from another reader.
    private let isPart: Bool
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
    /// A closure that appends the bytes at an offset until the span is full.
    ///
    /// Only a joined section uses `isScan`, because its pieces have the limits that count.
    typealias Fill =
        (_ bytes: inout OutputSpan<UInt8>, _ offset: Int, _ isScan: Bool) -> Result<
            Void, ReadError
        >
    /// Gets bytes from the source.
    private let fill: Fill
    /// The descriptor of the file to close after use, if the reader opened the file itself.
    var openDescriptor: Int32?
    /// A Boolean value that is `true` after the file is closed. Only the first reader sets it.
    private var isClosed = false

    /// Creates a reader that gets its bytes from a closure.
    ///
    /// Use this initializer for a source that is not a file and not in memory, such as an archive
    /// from which your code decompresses only the parts that it needs.
    ///
    /// ```swift
    /// let reader = ByteReader(size: archive.size) { bytes, offset in
    ///     while !bytes.isFull {
    ///         bytes.append(archive.byte(at: offset + bytes.count))
    ///     }
    ///     return .success(())
    /// }
    /// ```
    ///
    /// The closure gets a span that has space for exactly the bytes that the reader needs, and it
    /// cannot write outside this space. To call a C function, use `withUnsafeMutableBufferPointer`
    /// of the span.
    ///
    /// The reader calls `fill` only for bytes that are inside the source, and the closure must
    /// append bytes until the span is full. If the source ends too early, append only the bytes that
    /// it has. A read that needs more bytes than that fails with
    /// ``ReadError/unreadable(_:code:)``.
    ///
    /// - Parameters:
    ///   - size: The number of bytes in the source. A negative number counts as zero.
    ///   - limit: The total cost of the reads that the reader permits, in bytes. By default there
    ///     is no limit, because a source often gets its bytes from a reader that has one.
    ///   - windowSize: The number of bytes to get from the source for a short read. The reader
    ///     keeps the extra bytes for the next reads. By default it gets no extra bytes. A negative
    ///     number counts as zero.
    ///   - fill: A closure that appends bytes to a span until it is full. The first one is the byte
    ///     at the given offset in the source.
    public convenience init(
        size: Int, limit: Int = .max, windowSize: Int = 0,
        fill:
            @escaping (_ bytes: inout OutputSpan<UInt8>, _ offset: Int) -> Result<Void, ReadError>
    ) {
        self.init(
            size: size, limit: limit, windowSize: windowSize,
            source: { bytes, offset, _ in fill(&bytes, offset) })
    }

    init(
        size: Int, limit: Int, windowSize: Int, parent: ByteReader? = nil, isPart: Bool = false,
        source fill: @escaping Fill
    ) {
        // The numbers can come from a damaged file, and a range with a negative size crashes
        self.size = max(0, size)
        self.budget = limit
        self.parent = parent
        self.isPart = isPart
        self.windowSize = max(0, windowSize)
        self.fill = fill
    }

    /// Creates a reader of an array of bytes.
    ///
    /// - Parameters:
    ///   - bytes: The bytes to read.
    ///   - limit: The total cost of the reads that the reader permits, in bytes.
    public convenience init(_ bytes: [UInt8], limit: Int = defaultLimit) {
        self.init(.array(bytes), limit: limit)
    }

    /// Creates a reader of bytes in `Data`.
    ///
    /// The reader does not copy the data. So if the data is a file that is mapped into memory, each
    /// read takes only the bytes that it needs from the file.
    ///
    /// - Parameters:
    ///   - data: The bytes to read.
    ///   - limit: The total cost of the reads that the reader permits, in bytes.
    public convenience init(_ data: Data, limit: Int = defaultLimit) {
        self.init(.data(data), limit: limit)
    }

    private convenience init(
        _ owner: BytesView.Owner, limit: Int, partOf parent: ByteReader? = nil
    ) {
        self.init(
            size: owner.count, limit: limit, windowSize: 0, parent: parent, isPart: parent != nil,
            source: { _, _, _ in .success(()) })
        windows[0] = Window(owner)
    }

    /// Returns a reader of bytes that came from this reader. Both readers share one limit.
    func reader(of bytes: [UInt8]) -> ByteReader {
        ByteReader(.array(bytes), limit: 0, partOf: isPart ? parent : self)
    }

    /// Returns a reader of the same source that has a read limit of its own.
    ///
    /// Use it for a step that reads much more than the others, such as a search through the whole
    /// file. The reads of the new reader do not count against the limit of this one.
    ///
    /// - Parameter limit: The total cost of the reads that the new reader permits, in bytes.
    /// - Returns: A new reader of the same source.
    public func limited(to limit: Int) -> ByteReader {
        let reader = ByteReader(
            size: size, limit: limit, windowSize: windowSize,
            parent: isPart ? self : parent ?? self, source: fill)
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
    /// - Returns: The bytes, or a failure. The error is ``ReadError/damaged`` if a part of the range
    ///   is outside the file, and ``ReadError/readLimitExceeded`` if the read goes over the limit.
    ///   It is ``ReadError/unreadable(_:code:)`` if the system cannot read the file.
    public func read(at offset: Int, count: Int) -> Result<[UInt8], ReadError> {
        view(at: offset, count: count).map(\.array)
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
    public func scan(at offset: Int, count: Int) -> Result<[UInt8], ReadError> {
        view(at: offset, count: count, isScan: true).map(\.array)
    }

    /// Reads exactly `count` bytes for code in this library that does not pass them on.
    ///
    /// This does not copy bytes that are in memory.
    ///
    /// - Parameter isScan: A Boolean value that is `true` for a read that costs as much as a scan.
    func view(at offset: Int, count: Int, isScan: Bool = false) -> Result<BytesView, ReadError> {
        let cost = isScan ? count / Self.scanDiscount : count
        if let error = charge(at: offset, count: count, cost: cost) {
            return .failure(error)
        }
        let isNear = (-windowSize...windowSize).contains(offset - lastEnd)
        lastEnd = offset + count
        if let view = kept(at: offset, count: count) {
            return .success(view)
        }
        farFills = isNear ? 0 : farFills + 1
        // After many large steps the next step is probably as large, and does not use a window
        let isAhead = count < windowSize && farFills <= 2 * windows.count
        guard isAhead || count <= Self.firstStep else {
            return readInSteps(at: offset, count: count, isScan: isScan)
        }
        var result: Result<Void, ReadError> = .success(())
        let space = isAhead ? max(count, min(windowSize, size - offset)) : count
        let bytes = [UInt8](capacity: space) { result = fill(&$0, offset, isScan) }
        if case .failure(let error) = result {
            return .failure(error)
        }
        guard bytes.count >= count else {
            return .failure(.endedEarly)
        }
        if isAhead {
            windows[oldest] = Window(.array(bytes), at: offset)
            latest = oldest
            oldest = (oldest + 1) % windows.count
        }
        return .success(BytesView(owner: .array(bytes), range: 0..<count))
    }

    /// Reads exactly `count` bytes in steps. Each step at most doubles the memory of the read.
    ///
    /// The size of a source can be much larger than what the source can give. For example, a
    /// hostile file can use one piece of a joined section a million times. Memory for all the bytes
    /// at once is then more than the process can have, and the process crashes.
    private func readInSteps(
        at offset: Int, count: Int, isScan: Bool
    ) -> Result<BytesView, ReadError> {
        var bytes: [UInt8] = []
        while bytes.count < count {
            let start = bytes.count
            let step = min(max(start, Self.firstStep), count - start)
            let result = append(step, at: offset + start, to: &bytes, isScan: isScan)
            if case .failure(let error) = result {
                return .failure(error)
            }
        }
        return .success(BytesView(owner: .array(bytes), range: 0..<count))
    }

    /// Takes exactly `count` bytes from the source, and appends them to an array.
    private func append(
        _ count: Int, at offset: Int, to bytes: inout [UInt8], isScan: Bool
    ) -> Result<Void, ReadError> {
        let end = bytes.count + count
        var result: Result<Void, ReadError> = .success(())
        bytes.append(addingCapacity: count) { result = fill(&$0, offset, isScan) }
        if case .success = result, bytes.count < end {
            return .failure(.endedEarly)
        }
        return result
    }

    /// Reads exactly `count` bytes, and passes them to a closure that does not keep them.
    ///
    /// Use this for many long reads in a row, because they can all use the same memory.
    ///
    /// - Parameters:
    ///   - offset: The offset of the first byte in the file.
    ///   - count: The number of bytes to read.
    ///   - buffer: The memory for the bytes. Start with an empty array, and pass it to each read.
    ///   - body: A closure that makes a value from the bytes.
    /// - Returns: The value that the closure returns, or a failure for the same reasons as
    ///   ``read(at:count:)``.
    func withBytes<Value>(
        at offset: Int, count: Int, buffer: inout [UInt8], _ body: (_ bytes: RawSpan) -> Value
    ) -> Result<Value, ReadError> {
        if let error = charge(at: offset, count: count, cost: count) {
            return .failure(error)
        }
        lastEnd = offset + count
        if let view = kept(at: offset, count: count) {
            return .success(view.withSpan(body))
        }
        buffer.removeAll(keepingCapacity: true)
        return append(count, at: offset, to: &buffer, isScan: false)
            .map { body(buffer.span.bytes) }
    }

    /// Takes the cost of a read from the budget, if the read is inside the source.
    ///
    /// - Returns: The reason why the reader does not permit the read, or `nil` if it does.
    private func charge(at offset: Int, count: Int, cost: Int) -> ReadError? {
        // The system gives the descriptor of a closed file to the next file that opens, so a read
        // can give bytes of the wrong file
        if !isPart, parent?.isClosed ?? isClosed {
            return .closed
        }
        // The sum of the offset and the count can overflow, so compare without it
        guard offset >= 0, count >= 0, offset <= size, count <= size - offset else {
            return .damaged
        }
        return pay(max(cost, Self.minimumCost)) ? nil : .readLimitExceeded
    }

    /// Closes the file, if the reader opened it. Later reads of all its sections then fail.
    ///
    /// A part that ``ByteSection/loaded()`` put in memory does not need the file, so it still works.
    func closeFile() {
        _ = openDescriptor.map(close)
        openDescriptor = nil
        isClosed = true
    }

    /// Takes a cost from the budget. Returns `false`, and takes nothing, if too little is left.
    private func pay(_ cost: Int) -> Bool {
        if isPart, let parent {
            return parent.pay(cost)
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
    private func kept(at offset: Int, count: Int) -> BytesView? {
        for step in windows.indices {
            // Most reads are close to the last one, so its window comes first
            let index = (latest + step) % windows.count
            let range = windows[index].range
            // This looks only at the numbers, because a use of the bytes counts a reference
            if range.lowerBound <= offset, offset + count <= range.upperBound {
                latest = index
                let start = offset - range.lowerBound
                return BytesView(owner: windows[index].owner, range: start..<start + count)
            }
        }
        return nil
    }
}

extension ReadError {
    /// The source has fewer bytes than its size says.
    fileprivate static let endedEarly = ReadError.unreadable("it got shorter while it was read")
    /// The closure that got the reader returned, and the bracket closed the file.
    fileprivate static let closed = ReadError.unreadable("the file is closed")
}

/// A part of a source that is in memory.
private struct Window {
    /// The offsets of the bytes in the source.
    let range: Range<Int>
    /// The bytes.
    let owner: BytesView.Owner

    /// An empty window holds empty data, because an empty array counts references.
    init(_ owner: BytesView.Owner = .data(Data()), at start: Int = 0) {
        self.range = start..<start + owner.count
        self.owner = owner
    }
}
