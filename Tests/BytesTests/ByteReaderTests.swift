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
            let contents = Data((0..<size).map { UInt8($0 % 251) })
            let file = directory.appending(path: "file")
            try contents.write(to: file)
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
            #expect(reader.read(at: 0, count: 3) == .success(Data("012".utf8)))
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
        guard case .unreadable = error(-1) else {
            Issue.record("a closed descriptor gave a reader")
            return
        }
    }

    @Test("A reader with a limit of its own leaves the limit of the first one alone")
    func ownLimit() throws {
        let cost = ByteReader.minimumCost
        let whole = ByteSection(ByteReader(Data(0..<10), limit: cost))
        let part = try whole.section(at: 2, count: 5).get().limited(to: 2 * cost)

        #expect(part.size == 5)
        #expect(part.read(at: 0, count: 2) == .success(Data([2, 3])))
        #expect(part.read(at: 4, count: 1) == .success(Data([6])))
        #expect(part.read(at: 0, count: 1) == .failure(.readLimitExceeded))
        #expect(part.read(at: 5, count: 1) == .failure(.damaged))
        #expect(whole.read(at: 0, count: 1) == .success(Data([0])))
        #expect(whole.read(at: 0, count: 1) == .failure(.readLimitExceeded))
    }

    @Test("A part in memory counts against the limit of its file, however deep it is")
    func loaded() throws {
        let cost = ByteReader.minimumCost
        let whole = ByteSection(ByteReader(Data(0..<10), limit: 5 * cost))
        let part = try whole.section(at: 2, count: 5).get().loaded { Data($0.reversed()) }.get()
        #expect(part.readAll() == .success(Data([6, 5, 4, 3, 2])))
        let inner = try part.section(at: 1, count: 2).get().loaded().get()
        #expect(inner.readAll() == .success(Data([5, 4])))
        #expect(inner.read(at: 2, count: 1) == .failure(.damaged))
        #expect(whole.read(at: 0, count: 1) == .success(Data([0])))

        #expect(whole.read(at: 0, count: 1) == .failure(.readLimitExceeded))
        #expect(part.read(at: 0, count: 1) == .failure(.readLimitExceeded))
        #expect(inner.read(at: 0, count: 1) == .failure(.readLimitExceeded))
        #expect(part.limited(to: cost).read(at: 0, count: 1) == .success(Data([6])))
    }

    @Test("What is not a file fails, a pipe without waiting for someone to write to it")
    func notFiles() throws {
        try withTemporaryDirectory { directory in
            let read = { (path: String) in
                let withFile = ByteReader.file(at: path)
                return withFile { $0.read(at: 0, count: 0) }
            }
            let missing = directory.appending(path: "missing").path(percentEncoded: false)
            #expect(read(missing) == .failure(.unreadable("no such file or directory")))

            let folder = directory.path(percentEncoded: false)
            #expect(read(folder) == .failure(.unreadable("it is not a file")))

            let pipe = directory.appending(path: "pipe").path(percentEncoded: false)
            try #require(mkfifo(pipe, 0o600) == 0)
            #expect(read(pipe) == .failure(.unreadable("it is not a file")))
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
                    #expect(read(file, 10) == .success(Data(count: 10)))
                    #expect(read(file, 11) == .failure(.damaged))
                    #expect(read(directory, 1) == .failure(.unreadable("it is not a file")))
                }
            }
        }
    }
    #endif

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
        let reader = ByteReader(size: 20_000, windowSize: 100) { buffer, offset in
            taken.append(offset..<offset + buffer.count)
            for index in buffer.indices {
                buffer[index] = UInt8((offset + index) % 251)
            }
            return .success(buffer.count)
        }
        for place in places {
            let expected = Data(place.map { UInt8($0 % 251) })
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
}
