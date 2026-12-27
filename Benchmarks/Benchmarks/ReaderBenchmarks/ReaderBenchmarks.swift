import Benchmark
import Bytes
import Foundation

// These benchmarks measure reads, integers, lists of chunks and searches, in memory and in a file.
//
// The name with "(baseline)" is the minimum for a file: it opens the file and reads 64 bytes with
// `FileHandle`.

/// A PNG file with 1,000 chunks of 4,000 bytes.
private let png =
    Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    + (0..<1_000).reduce(into: Data()) { file, _ in
        file += Data([0, 0, 0x0F, 0xA0]) + Data("tEXt".utf8) + Data(count: 4_004)
    }

/// Runs a benchmark with a file that exists only while it runs.
private func benchmarkFile(
    _ name: String, scaling: BenchmarkScalingFactor = .kilo,
    _ body: @escaping (URL) throws -> Void
) {
    let url = URL.temporaryDirectory.appending(path: "bytes-reader-benchmark-\(UUID().uuidString)")
    Benchmark(name, configuration: .reader(["source": "file"], scaling: scaling)) { benchmark in
        for _ in benchmark.scaledIterations {
            // `FileHandle` returns objects that stay in memory until a pool ends
            try autoreleasepool { try body(url) }
        }
    } setup: {
        try png.write(to: url)
    } teardown: {
        try? FileManager.default.removeItem(at: url)
    }
}

/// Runs a benchmark with the same bytes in memory.
private func benchmarkMemory(
    _ name: String, scaling: BenchmarkScalingFactor = .kilo,
    _ body: @escaping (ByteSection) throws -> Void
) {
    Benchmark(name, configuration: .reader(["source": "memory"], scaling: scaling)) { benchmark in
        for _ in benchmark.scaledIterations {
            try body(ByteSection(ByteReader(png)))
        }
    }
}

/// Opens a file, and passes a section with the whole file to a closure.
private func withSection<Value>(
    _ url: URL, _ body: (ByteSection) -> Result<Value, ByteReaderError>
) throws -> Value {
    let withFile = ByteReader.file(at: url.path(percentEncoded: false))
    return try withFile { body(ByteSection($0)) }.get()
}

let benchmarks: @Sendable () -> Void = {
    benchmarkFile("read the start (baseline)") { url in
        let file = try FileHandle(forReadingFrom: url)
        blackHole(try file.read(upToCount: 64))
        try file.close()
    }

    benchmarkFile("read the start") { url in
        blackHole(try withSection(url) { $0.read(at: 0, count: 64) })
    }
    benchmarkMemory("read the start") { section in
        blackHole(try section.read(at: 0, count: 64).get())
    }

    benchmarkFile("read an integer") { url in
        blackHole(try withSection(url) { $0.integer(UInt32.self, at: 8, order: .bigEndian) })
    }
    benchmarkMemory("read an integer") { section in
        blackHole(try section.integer(UInt32.self, at: 8, order: .bigEndian).get())
    }

    // A parser often loads a part of a part that is already in memory
    benchmarkMemory("load a part of 4 KB") { section in
        blackHole(try section.section(at: 8, count: 4_096).flatMap { $0.loaded() }.get())
    }

    benchmarkFile("list 1,000 chunks", scaling: .one) { url in
        blackHole(try withSection(url) { $0.chunks(layout: .png, from: 8) }.count)
    }
    benchmarkMemory("list 1,000 chunks", scaling: .one) { section in
        blackHole(try section.chunks(layout: .png, from: 8).get().count)
    }

    benchmarkFile("search 4 MB forward", scaling: .one) { url in
        blackHole(try withSection(url) { $0.firstOffset(of: "IEND".utf8) })
    }
    benchmarkMemory("search 4 MB forward", scaling: .one) { section in
        blackHole(try section.firstOffset(of: "IEND".utf8).get())
    }
    benchmarkMemory("search 4 MB backward", scaling: .one) { section in
        blackHole(try section.lastOffset(of: "IEND".utf8).get())
    }
}
