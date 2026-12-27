import Foundation
import TemporaryFiles
import Testing

@testable import Bytes

/// The name of the limit on open files. Its type is not the same on all systems.
#if os(Linux)
private let openFiles = __rlimit_resource_t(RLIMIT_NOFILE.rawValue)
#else
private let openFiles = RLIMIT_NOFILE
#endif

@Suite("Byte reader")
struct ByteReaderTests {
    @Test("A file reads as the bytes it holds", arguments: [0, 1, 4_095, 4_096, 4_097, 100_000])
    func files(size: Int) throws {
        try withTemporaryDirectory { directory in
            let contents = (0..<size).map { UInt8($0 % 251) }
            let file = directory.appending(path: "file")
            try Data(contents).write(to: file)
            let withFile = ByteReader.file(at: file.path(percentEncoded: false))
            #expect(withFile { $0.read(at: 0, count: $0.size) } == .success(contents))
        }
    }

    @Test("A file that the caller opened stays open, at the same position")
    func descriptors() throws {
        try withTemporaryDirectory { directory in
            let file = directory.appending(path: "file")
            try Data("0123456789".utf8).write(to: file)
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            try handle.seek(toOffset: 4)

            let reader = try ByteReader.file(descriptor: handle.fileDescriptor).get()
            #expect(reader.size == 10)
            #expect(reader.read(at: 0, count: 3) == .success(Array("012".utf8)))
            #expect(try handle.offset() == 4)
            #expect(try handle.readToEnd() == Data("456789".utf8))
        }
    }

    @Test("A descriptor that is no open file fails")
    func badDescriptors() throws {
        let error = { (descriptor: Int32) -> ReadError? in
            switch ByteReader.file(descriptor: descriptor) {
                case .success: nil
                case .failure(let error): error
            }
        }
        let pipe = Pipe()
        #expect(
            error(pipe.fileHandleForReading.fileDescriptor) == .unreadable("it is not a file"))
        guard case .unreadable(_, code: .EBADF) = error(-1) else {
            Issue.record("a closed descriptor gave a reader, or the wrong code")
            return
        }
    }

    @Test("If the system cannot read an open file, the read fails with the code of the system")
    func systemError() throws {
        try withTemporaryDirectory { directory in
            let file = directory.appending(path: "file")
            try Data(count: 10).write(to: file)
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }

            let reader = try ByteReader.file(descriptor: handle.fileDescriptor).get()
            #expect(reader.size == 10)
            guard case .failure(.unreadable(_, code: .EBADF)) = reader.read(at: 0, count: 1) else {
                Issue.record("a file that is open only for writing gave bytes, or the wrong code")
                return
            }
        }
    }

    @Test("A reader with a limit of its own leaves the limit of the first one alone")
    func ownLimit() throws {
        let cost = ByteReader.minimumCost
        let whole = ByteSection(ByteReader([UInt8](0..<10), limit: cost))
        let part = try whole.section(at: 2, count: 5).get().limited(to: 2 * cost)

        #expect(part.size == 5)
        #expect(part.read(at: 0, count: 2) == .success([2, 3]))
        #expect(part.read(at: 4, count: 1) == .success([6]))
        #expect(part.read(at: 0, count: 1) == .failure(.readLimitExceeded))
        #expect(part.read(at: 5, count: 1) == .failure(.damaged))
        #expect(whole.read(at: 0, count: 1) == .success([0]))
        #expect(whole.read(at: 0, count: 1) == .failure(.readLimitExceeded))
    }

    @Test("A part in memory counts against the limit of its file, however deep it is")
    func loaded() throws {
        let cost = ByteReader.minimumCost
        let whole = ByteSection(ByteReader(Data(0..<10), limit: 5 * cost))
        let part = try whole.section(at: 2, count: 5).get().loaded().get()
        #expect(part.readAll() == .success([2, 3, 4, 5, 6]))
        let inner = try part.section(at: 1, count: 2).get().loaded().get()
        #expect(inner.readAll() == .success([3, 4]))
        #expect(inner.read(at: 2, count: 1) == .failure(.damaged))
        #expect(whole.read(at: 0, count: 1) == .success([0]))

        #expect(whole.read(at: 0, count: 1) == .failure(.readLimitExceeded))
        #expect(part.read(at: 0, count: 1) == .failure(.readLimitExceeded))
        #expect(inner.read(at: 0, count: 1) == .failure(.readLimitExceeded))
        #expect(part.limited(to: cost).read(at: 0, count: 1) == .success([2]))
    }

    @Test("What is not a file fails, a pipe without waiting for someone to write to it")
    func notFiles() throws {
        try withTemporaryDirectory { directory in
            let read = { (path: String) in
                let withFile = ByteReader.file(at: path)
                return withFile { $0.read(at: 0, count: 0) }
            }
            let missing = directory.appending(path: "missing").path(percentEncoded: false)
            #expect(
                read(missing)
                    == .failure(.unreadable("no such file or directory", code: .ENOENT)))

            let folder = directory.path(percentEncoded: false)
            #expect(read(folder) == .failure(.unreadable("it is not a file")))

            let pipe = directory.appending(path: "pipe").path(percentEncoded: false)
            try #require(mkfifo(pipe, 0o600) == 0)
            #expect(read(pipe) == .failure(.unreadable("it is not a file")))
        }
    }

    // The user `root` can open each file
    @Test("A file that the user must not read fails with its code", .enabled(if: geteuid() != 0))
    func noPermission() throws {
        try withTemporaryDirectory { directory in
            let path = directory.appending(path: "secret").path(percentEncoded: false)
            try Data([1]).write(to: URL(filePath: path))
            try #require(chmod(path, 0) == 0)
            let withFile = ByteReader.file(at: path)
            #expect(
                withFile { $0.read(at: 0, count: 1) }
                    == .failure(.unreadable("permission denied", code: .EACCES)))
        }
    }

    @Test("A path with a NUL character does not open the file before it")
    func pathsWithNUL() throws {
        try withTemporaryDirectory { directory in
            let file = directory.appending(path: "file")
            try Data([1, 2, 3]).write(to: file)
            let withFile = ByteReader.file(at: file.path(percentEncoded: false) + "\0.png")
            #expect(
                withFile { $0.read(at: 0, count: 3) }
                    == .failure(.unreadable("its path contains a NUL character")))
        }
    }

    @Test("A source with a negative size is empty, and a negative window reads nothing ahead")
    func negativeSizes() {
        let empty = ByteReader(size: -1, windowSize: -1) { _, _ in .success(()) }
        #expect(empty.size == 0)
        #expect(empty.read(at: 0, count: 0) == .success([]))
        #expect(empty.read(at: 0, count: 1) == .failure(.damaged))
        #expect(ByteSection(empty).read(at: 0, upTo: 1) == .success([]))
        #expect(ByteSection(empty).readAll() == .success([]))

        for windowSize in [-1, .min] {
            var taken: [Int] = []
            let reader = ByteReader(size: 10, windowSize: windowSize) { bytes, _ in
                taken.append(bytes.freeCapacity)
                bytes.append(repeating: 7, count: bytes.freeCapacity)
                return .success(())
            }
            #expect(reader.read(at: 2, count: 3) == .success([7, 7, 7]))
            #expect(taken == [3])
        }
    }

    #if os(macOS) || os(Linux)
    @Test("A bracket closes its file after a success and after each failure")
    func closing() async {
        // The limit on open files is for a whole process, so the body runs in one of its own
        await #expect(processExitsWith: .success) {
            var limit = rlimit()
            try #require(getrlimit(openFiles, &limit) == 0)
            limit.rlim_cur = 64
            try #require(setrlimit(openFiles, &limit) == 0)

            try withTemporaryDirectory { directory in
                let file = directory.appending(path: "file")
                try Data(count: 10).write(to: file)
                let read = { (url: URL, count: Int) in
                    let withFile = ByteReader.file(at: url.path(percentEncoded: false))
                    return withFile { $0.read(at: 0, count: count) }
                }
                for _ in 0..<100 {
                    #expect(read(file, 10) == .success([UInt8](repeating: 0, count: 10)))
                    #expect(read(file, 11) == .failure(.damaged))
                    #expect(read(directory, 1) == .failure(.unreadable("it is not a file")))
                }
            }
        }
    }
    #endif

    @Test("After its file is closed, no reader or section gives bytes, but a part in memory does")
    func afterClosing() throws {
        try withTemporaryDirectory { directory in
            let path = { (name: String) in directory.appending(path: name) }
            try Data(repeating: 1, count: 10_000).write(to: path("first"))
            try Data(repeating: 2, count: 10_000).write(to: path("second"))

            var kept: [ByteSection] = []
            var loaded: ByteSection?
            let withFile = ByteReader.file(at: path("first").path(percentEncoded: false))
            let result = withFile { reader in
                let whole = ByteSection(reader)
                // These bytes stay in a window of the reader
                return whole.read(at: 0, count: 4).flatMap { _ in
                    ByteSection.joined([whole, whole]).flatMap { joined in
                        whole.section(at: 0, count: 100).flatMap { $0.loaded() }.map { part in
                            kept = [
                                whole, whole.limited(to: .max), joined, joined.limited(to: .max),
                            ]
                            kept.append(whole.limited(to: 9_999).limited(to: 9_999))
                            loaded = part
                        }
                    }
                }
            }
            #expect(throws: Never.self) { try result.get() }

            // The system gives the number of the closed file to the next one
            let second = try FileHandle(forReadingFrom: path("second"))
            defer { try? second.close() }
            let closed = ReadError.unreadable("the file is closed")
            for section in kept {
                #expect(section.read(at: 0, count: 4) == .failure(closed))
                #expect(section.read(at: 5_000, count: 100) == .failure(closed))
                #expect(section.scan(at: 0, upTo: 10_000) == .failure(closed))
                #expect(section.firstOffset(of: [2]) == .failure(closed))
            }
            #expect(loaded?.readAll() == .success([UInt8](repeating: 1, count: 100)))
        }
    }

    @Test("A file that gets shorter while it is read fails, and gives no made-up bytes")
    func shrinking() throws {
        try withTemporaryDirectory { directory in
            let file = directory.appending(path: "shrinking")
            try Data(repeating: 7, count: 100).write(to: file)
            let path = file.path(percentEncoded: false)
            let withFile = ByteReader.file(at: path)
            let read = withFile { reader in
                truncate(path, 40) == 0
                    ? reader.read(at: 0, count: 100) : .failure(.unreadable("not truncated"))
            }
            #expect(read == .failure(.unreadable("it got shorter while it was read")))
        }
    }

    @Test("A parser that a file sends in circles ends")
    func circles() {
        let reader = ByteReader(Data(count: 10), limit: 100 * ByteReader.minimumCost)
        let reads = sequence(first: reader.read(at: 0, count: 1)) { previous in
            (try? previous.get()) == nil ? nil : reader.read(at: 0, count: 1)
        }
        #expect(Array(reads.prefix(1_000)).count == 101)
    }

    /// Reads `places` of a source of 20,000 bytes that reads 100 bytes ahead.
    ///
    /// - Returns: The ranges that the reader took from the source.
    private func taken(byReading places: [Range<Int>]) -> [Range<Int>] {
        var taken: [Range<Int>] = []
        let reader = ByteReader(size: 20_000, windowSize: 100) { bytes, offset in
            taken.append(offset..<offset + bytes.freeCapacity)
            while !bytes.isFull {
                bytes.append(UInt8((offset + bytes.count) % 251))
            }
            return .success(())
        }
        for place in places {
            let expected = place.map { UInt8($0 % 251) }
            #expect(reader.read(at: place.lowerBound, count: place.count) == .success(expected))
        }
        return taken
    }

    @Test("Short reads that are close together take one read of the source")
    func readsAhead() {
        #expect(taken(byReading: [0..<8, 8..<16, 90..<100, 4..<12]) == [0..<100])
        #expect(taken(byReading: [0..<8, 96..<104, 104..<110]) == [0..<100, 96..<196])
    }

    @Test("A parser that goes around between four places reads each place once")
    func keepsFourPlaces() {
        let places = [0..<8, 5_000..<5_016, 9_000..<9_016, 15_000..<15_016]
        let taken = taken(byReading: places + places.reversed() + places)
        #expect(taken == [0..<100, 5_000..<5_100, 9_000..<9_100, 15_000..<15_100])
    }

    @Test("A fifth place replaces the oldest one")
    func replacesTheOldestPlace() {
        let places = [0, 2_000, 4_000, 6_000, 8_000].map { $0..<$0 + 16 }
        let taken = taken(byReading: places + [places[1], places[0]])
        #expect(taken == (places + [places[0]]).map { $0.lowerBound..<$0.lowerBound + 100 })
    }

    @Test("After many large steps, a read takes only its own bytes")
    func stopsReadingAhead() {
        let places = (0..<12).map { $0 * 1_000..<$0 * 1_000 + 16 }
        let taken = taken(byReading: places + [11_016..<11_020, 11_020..<11_030])
        #expect(taken.map(\.count) == Array(repeating: 100, count: 9) + [16, 16, 16, 100])
    }

    @Test("A long read takes only its own bytes, and no read goes past the end")
    func readsNoMoreThanNeeded() {
        #expect(taken(byReading: [0..<150]) == [0..<150])
        #expect(taken(byReading: [0..<8, 19_990..<19_994]) == [0..<100, 19_990..<20_000])
    }

    @Test(
        "Each way to read gives the same bytes from each source", arguments: [1, 14, 15, 20, 150])
    func sources(count: Int) throws {
        let contents = (0..<250).map(UInt8.init)
        let ahead = ByteReader(size: contents.count, windowSize: 200) { bytes, offset in
            while !bytes.isFull { bytes.append(contents[offset + bytes.count]) }
            return .success(())
        }
        // The indices of this data do not start at zero
        let slice = (Data([9, 9, 9]) + contents + [9]).dropFirst(3).dropLast()
        for reader in [ahead, ByteReader(contents), ByteReader(Data(contents)), ByteReader(slice)] {
            #expect(reader.size == contents.count)
            let section = try ByteSection(reader).section(at: 10, count: 10 + count).get()
            let part = try section.section(from: 10).get()
            // The first read can fill a window, and the others take their bytes from it
            for result in [
                reader.read(at: 20, count: count), reader.read(at: 20, count: count),
                reader.scan(at: 20, count: count), section.read(at: 10, count: count),
                section.read(at: 10, upTo: .max), section.scan(at: 10, upTo: .max),
                part.readAll(), try part.loaded().get().readAll(),
                try ByteSection.joined([part]).get().readAll(),
            ] {
                #expect(result == .success(Array(contents[20..<20 + count])))
            }
        }
    }

    @Test("A reader does not copy bytes that are in memory, until a read returns them")
    func copiesNothing() throws {
        let address = { (view: BytesView) in
            view.withSpan { $0.withUnsafeBytes { Int(bitPattern: $0.baseAddress) } }
        }
        let array = [UInt8](repeating: 7, count: 100_000)
        let data = Data(array)
        let inArray = array.withUnsafeBytes { Int(bitPattern: $0.baseAddress) }
        let inData = data.withUnsafeBytes { Int(bitPattern: $0.baseAddress) }
        #expect(address(try ByteReader(array).view(at: 50, count: 1_000).get()) == inArray + 50)
        #expect(address(try ByteReader(data).view(at: 50, count: 1_000).get()) == inData + 50)
    }

    @Test("The error of a source is the error of each kind of read")
    func failingSource() {
        let error = ReadError.unreadable("the network is down")
        let reader = ByteReader(size: .max, windowSize: 100) { bytes, _ in
            // The bytes before the error do not count
            bytes.append(repeating: 1, count: bytes.freeCapacity)
            return .failure(error)
        }
        let section = ByteSection(reader)
        #expect(reader.read(at: 0, count: 10) == .failure(error))
        #expect(reader.read(at: 0, count: 1_000) == .failure(error))
        #expect(reader.read(at: 0, count: 20 * 1_024 * 1_024) == .failure(error))
        #expect(section.integer(UInt8.self, at: 0, order: .bigEndian) == .failure(error))
        #expect(section.decode(at: 0, upTo: 10) { $0.byteCount } == .failure(error))
        #expect(section.firstOffset(of: [1]) == .failure(error))
    }

    @Test("A source that ends too early gives the bytes that it has")
    func shortSource() {
        let ended = ReadError.unreadable("it got shorter while it was read")
        let reader = ByteReader(size: 1_000, windowSize: 100) { bytes, offset in
            while !bytes.isFull, offset + bytes.count < 50 {
                bytes.append(UInt8(offset + bytes.count))
            }
            return .success(())
        }
        #expect(reader.read(at: 0, count: 2) == .success([0, 1]))
        #expect(reader.read(at: 48, count: 2) == .success([48, 49]))
        #expect(reader.read(at: 48, count: 3) == .failure(ended))
        #expect(reader.read(at: 0, count: 500) == .failure(ended))
        #expect(ByteSection(reader).firstOffset(of: [255]) == .failure(ended))
    }

    @Test("A short read does not keep the bytes around it in memory", arguments: [15, 20, 99])
    func keepsNoWindow(count: Int) throws {
        let reader = ByteReader(size: 1_000, windowSize: 200) { bytes, _ in
            bytes.append(repeating: 0, count: bytes.freeCapacity)
            return .success(())
        }
        let address = { (bytes: [UInt8]) in
            bytes.withUnsafeBytes { Int(bitPattern: $0.baseAddress) }
        }
        let first = try reader.read(at: 0, count: count).get()
        let second = try reader.read(at: count, count: count).get()
        // A view is a part of the window, so it shows where the window is
        let window = try reader.view(at: 0, count: count).get().withSpan { bytes in
            bytes.withUnsafeBytes { Int(bitPattern: $0.baseAddress) }
        }
        #expect(!(window..<window + 200).contains(address(first)))
        #expect(!(window..<window + 200).contains(address(second)))
    }

    @Test("A very long read takes its memory in steps, and gives all bytes in order")
    func longReads() throws {
        let megabyte = 1_024 * 1_024
        var steps: [Range<Int>] = []
        let reader = ByteReader(size: 50 * megabyte) { bytes, offset in
            steps.append(offset..<offset + bytes.freeCapacity)
            bytes.append(repeating: UInt8(steps.count), count: bytes.freeCapacity)
            return .success(())
        }
        let data = try reader.read(at: megabyte, count: 40 * megabyte).get()
        #expect(
            steps
                == [1..<17, 17..<33, 33..<41].map {
                    $0.lowerBound * megabyte..<$0.upperBound * megabyte
                })
        #expect(data.count == 40 * megabyte)
        let edges = [0, 16 * megabyte - 1, 16 * megabyte, 32 * megabyte - 1, 32 * megabyte]
        #expect((edges + [data.count - 1]).map { data[$0] } == [1, 1, 2, 2, 3, 3])
    }

    @Test("A source that has fewer bytes than its size says fails, and takes little memory")
    func wrongSize() {
        var largest = 0
        let reader = ByteReader(size: .max) { bytes, offset in
            largest = max(largest, bytes.freeCapacity)
            if offset == 0 { bytes.append(repeating: 0, count: bytes.freeCapacity) }
            return .success(())
        }
        #expect(
            reader.read(at: 0, count: .max)
                == .failure(.unreadable("it got shorter while it was read")))
        #expect(largest == 16 * 1_024 * 1_024)
    }
}
