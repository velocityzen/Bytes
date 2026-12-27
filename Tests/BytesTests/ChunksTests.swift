import Foundation
import Testing

@testable import Bytes

@Suite("Chunks")
struct ChunksTests {
    private func section(_ bytes: [UInt8]) -> ByteSection {
        ByteSection(ByteReader(bytes))
    }

    @Test("A chunk that is longer than the file is damage, unless the wanted one is before it")
    func tooLong() throws {
        let file = section(
            [0, 0, 0, 9] + Array("wide".utf8) + [1] + [0, 0, 0, 99] + Array("mdat".utf8))
        #expect(try file.chunk(named: "wide", layout: .iso).get()?.readAll().get() == [1])
        #expect(throws: ReadError.damaged) { try file.chunk(named: "moov", layout: .iso).get() }
    }

    @Test("The last chunk of a recording that was stopped has the bytes that are there")
    func cutOff() throws {
        let file = section(
            Array("RIFF".utf8) + [0, 0, 0, 0] + Array("WAVEfmt ".utf8) + [1, 0, 0, 0, 7, 0]
                + Array("data".utf8) + [255, 255, 255, 255, 1, 2, 3])
        let chunks = try file.form().flatMap { $0.chunks(layout: .riff) }.get()
        #expect(chunks.map(\.name) == ["fmt ", "data"])
        #expect(try chunks.map { try $0.content.readAll().get() } == [[7], [1, 2, 3]])
    }

    @Test("The sound of a recording that was interrupted is there, although its length is zero")
    func noLength() throws {
        let start = Array("RIFF".utf8) + [0, 0, 0, 0] + Array("WAVE".utf8)
        let data = Array("data".utf8) + [0, 0, 0, 0]
        let chunks = { (bytes: [UInt8]) in
            try section(start + data + bytes).form().flatMap { $0.chunks(layout: .riff) }.get()
        }
        let sound = try chunks([1, 200, 3, 4, 5])
        #expect(sound.map(\.name) == ["data"])
        #expect(try sound.map { try $0.content.readAll().get() } == [[1, 200, 3, 4, 5]])

        // The name of a chunk follows, so the sound is really empty
        let empty = try chunks(Array("LIST".utf8) + [2, 0, 0, 0, 7, 8])
        #expect(empty.map(\.name) == ["data", "LIST"])
        #expect(empty.map(\.content.size) == [0, 2])
    }

    @Test("A box shorter than its own header is damage", arguments: 2...7)
    func tooShort(length: UInt8) {
        let file = section([0, 0, 0, length] + Array("moov".utf8))
        #expect(throws: ReadError.damaged) { try file.chunks(layout: .iso).get() }
    }

    @Test("A section gives nothing from outside it")
    func sections() throws {
        let part = try section(Array(0..<10)).section(at: 2, count: 5).get()
        #expect(try part.readAll().get() == [2, 3, 4, 5, 6])
        #expect(try part.read(at: 3, upTo: 100).get() == [5, 6])
        #expect(part.read(at: 3, count: 3) == .failure(.damaged))
        #expect(part.read(at: -1, count: 1) == .failure(.damaged))
        #expect(part.read(at: 6, upTo: 1) == .failure(.damaged))
        #expect(try part.section(from: 5).get().size == 0)
    }

    @Test("An offset before the section is damage", arguments: [.min, .min + 1, -100, -1])
    func offsetsBeforeTheStart(offset: Int) {
        let file = section(Array(repeating: 0, count: 20))
        #expect(file.read(at: offset, count: 1) == .failure(.damaged))
        #expect(file.read(at: offset, upTo: 1) == .failure(.damaged))
        #expect(file.scan(at: offset, upTo: 1) == .failure(.damaged))
        #expect(file.integer(UInt8.self, at: offset, order: .bigEndian) == .failure(.damaged))
        #expect(file.decode(at: offset, upTo: 1) { $0.byteCount } == .failure(.damaged))
        #expect(throws: ReadError.damaged) { try file.section(at: offset, count: 1).get() }
        #expect(throws: ReadError.damaged) { try file.section(from: offset).get() }
        // A section without space for a header has no chunks, but the offset is still not valid
        for file in [file, section([])] {
            #expect(throws: ReadError.damaged) { try file.chunks(layout: .png, from: offset).get() }
            #expect(throws: ReadError.damaged) {
                try file.chunk(named: "IHDR", layout: .png, from: offset).get()
            }
        }
    }

    @Test("An offset after the section is damage, but a chunk list ends", arguments: [21, .max])
    func offsetsAfterTheEnd(offset: Int) throws {
        let file = section(Array(repeating: 0, count: 20))
        #expect(file.read(at: offset, count: 0) == .failure(.damaged))
        #expect(file.read(at: offset, upTo: 1) == .failure(.damaged))
        #expect(file.scan(at: offset, upTo: 1) == .failure(.damaged))
        #expect(throws: ReadError.damaged) { try file.section(from: offset).get() }
        #expect(try file.chunks(layout: .png, from: offset).get().isEmpty)
        #expect(try file.chunk(named: "IHDR", layout: .png, from: offset).get() == nil)
    }

    /// A PNG file that has only chunks of pixels, all with the same size. The bytes are made when
    /// they are read.
    private func pixels(chunkSize: Int, count: Int) -> ByteSection {
        let header =
            withUnsafeBytes(of: UInt32(chunkSize).bigEndian, Array.init) + Array("IDAT".utf8)
        let step = header.count + chunkSize + 4
        return ByteSection(
            ByteReader(size: count * step, limit: ByteReader.defaultLimit, windowSize: 4_096) {
                bytes, offset in
                bytes.append(repeating: 0, count: bytes.freeCapacity)
                for chunk in offset / step...(offset + bytes.count) / step {
                    for (index, byte) in header.enumerated() {
                        let place = chunk * step + index - offset
                        if bytes.indices.contains(place) { bytes[place] = byte }
                    }
                }
                return .success(())
            })
    }

    @Test("A large file with the chunks of 4 KB that ffmpeg writes is not over the limit")
    func manyChunks() {
        let result = pixels(chunkSize: 4_096, count: 193_000_000 / 4_108)
            .chunk(named: "eXIf", layout: .png)
        #expect(result.map { $0 == nil } == .success(true))
    }

    @Test("A file that is made of very many small chunks reaches the limit")
    func tooManyChunks() {
        #expect(throws: ReadError.readLimitExceeded) {
            try pixels(chunkSize: 0, count: 10_000_000).chunk(named: "eXIf", layout: .png).get()
        }
    }

    @Test("A last chunk without its checksum or padding ends at the largest offset")
    func largestOffset() throws {
        let file = { (byte: UInt8) in
            ByteSection(
                ByteReader(size: .max) { bytes, _ in
                    bytes.append(repeating: byte, count: bytes.freeCapacity)
                    return .success(())
                })
        }
        let png = try file(0).chunks(layout: .png, from: .max - 8).get()
        #expect(png.map(\.content.size) == [0])
        // The length is larger than the file, so the content is the one byte that is left
        for layout in [ChunkLayout.riff, .iff] {
            let chunks = try file(0xFF).chunks(layout: layout, from: .max - 9).get()
            #expect(chunks.map(\.content.size) == [1])
        }
    }

    @Test("Pieces that are larger together than any file are damage")
    func hugePieces() throws {
        let file = ByteSection(ByteReader(size: .max / 2) { _, _ in .success(()) })
        #expect(try ByteSection.joined([file, file]).get().size == .max - 1)
        #expect(throws: ReadError.damaged) {
            try ByteSection.joined([file, file, file]).get()
        }
    }

    @Test("A scan of joined pieces costs as little as a scan of each piece")
    func joinedScan() throws {
        let size = 1_000_000
        // Enough for two scans of a piece, but not for a normal read of one
        let cost = 2 * (size / ByteReader.scanDiscount)
        let joined = { () throws -> (joined: ByteSection, piece: ByteSection) in
            let piece = ByteSection(ByteReader([UInt8](repeating: 7, count: size), limit: cost))
            return (try ByteSection.joined([piece, piece]).get(), piece)
        }

        let (section, piece) = try joined()
        #expect(section.scan(at: 0, upTo: .max) == .success([UInt8](repeating: 7, count: 2 * size)))
        #expect(piece.read(at: 0, count: 1) == .failure(.readLimitExceeded))

        let nested = try ByteSection.joined([try joined().joined]).get().limited(to: .max)
        #expect(nested.scan(at: 0, upTo: .max).map(\.count) == .success(2 * size))
        #expect(try joined().joined.read(at: 0, count: size) == .failure(.readLimitExceeded))
    }

    @Test("One piece that a file uses very many times reaches the limit, and does not crash")
    func repeatedPiece() throws {
        // Together the pieces have 100 TB, which is more memory than a process can have
        let piece = ByteSection(
            ByteReader(size: 100_000_000, limit: ByteReader.defaultLimit) { bytes, _ in
                bytes.append(repeating: 0, count: bytes.freeCapacity)
                return .success(())
            })
        let joined = try ByteSection.joined(Array(repeating: piece, count: 1_000_000)).get()
        #expect(joined.readAll() == .failure(.readLimitExceeded))
        #expect(throws: ReadError.readLimitExceeded) { try joined.loaded().get() }
    }
}
