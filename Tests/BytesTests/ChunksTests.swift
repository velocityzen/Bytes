import Foundation
import Testing

@testable import Bytes

@Suite("Chunks")
struct ChunksTests {
    @Test("The last chunk of a recording that was stopped has the bytes that are there")
    func cutOff() throws {
        let file = ByteReader(
            Array("RIFF".utf8) + [0, 0, 0, 0] + Array("WAVEfmt ".utf8) + [1, 0, 0, 0, 7, 0]
                + Array("data".utf8) + [255, 255, 255, 255, 1, 2, 3])
        let chunks = try ByteSection(file).form().flatMap { $0.chunks(layout: .riff) }.get()
        #expect(chunks.map(\.name) == ["fmt ", "data"])
        #expect(try chunks.map { try $0.content.readAll().get() } == [[7], [1, 2, 3]])
    }

    @Test("A recording of more than 4 GB, which has the largest length, has all of its bytes")
    func largeRecording() throws {
        let file = ByteReader(size: .max, limit: ByteReader.defaultLimit) { bytes, _ in
            bytes.append(repeating: 0xFF, count: bytes.freeCapacity)
            return .success(())
        }
        let chunks = try ByteSection(file).chunks(layout: .riff).get()
        #expect(chunks.map(\.content.size) == [.max - 8])
    }

    @Test("A large file with the chunks of 4 KB that ffmpeg writes is not over the limit")
    func manyChunks() {
        let header = [0, 0, 0x10, 0] + Array("IDAT".utf8)
        let file = ByteReader(size: 47_000 * 4_108, limit: ByteReader.defaultLimit) { bytes, _ in
            // Without a window, each read starts at the header of a chunk
            for byte in header { bytes.append(byte) }
            bytes.append(repeating: 0, count: bytes.freeCapacity)
            return .success(())
        }
        let result = ByteSection(file).chunk(named: "eXIf", layout: .png)
        #expect(result.map { $0 == nil } == .success(true))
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

    @Test("The markers of a JPEG file that have no length have no content")
    func markersWithoutLength() throws {
        let file = ByteSection(ByteReader([0xFF, 0xD8, 0xFF, 0x01, 0xFF, 0xD0, 0xFF, 0xD9]))
        let chunks = try file.chunks(layout: .jpeg).get()
        #expect(chunks.map(\.name.code) == [0xFFD8, 0xFF01, 0xFFD0, 0xFFD9])
        #expect(chunks.allSatisfy { $0.content.size == 0 })
    }

    @Test("A JPEG file can have a long row of filling bytes, but not more than the limit permits")
    func longFilling() throws {
        let marker: [UInt8] = [0xE1, 0, 3, 7]
        let file = ByteSection(ByteReader([UInt8](repeating: 0xFF, count: 100_000) + marker))
        let found = try file.chunk(named: ChunkName(code: 0xFFE1), layout: .jpeg).get()
        #expect(try found?.readAll().get() == [7])

        let endless = ByteReader(size: .max, limit: ByteReader.defaultLimit) { bytes, _ in
            bytes.append(repeating: 0xFF, count: bytes.freeCapacity)
            return .success(())
        }
        #expect(
            ByteSection(endless).chunks(layout: .jpeg).map(\.count) == .failure(.readLimitExceeded))
    }

    @Test("The stated size of a WAV file shows that a part of its sound is missing")
    func missingSound() throws {
        let file = ByteSection(ByteReader(Array("data".utf8) + [8, 0, 0, 0, 1, 2, 3]))
        let sound = try #require(try file.chunks(layout: .riff).get().first)
        #expect(sound.content.size == 3)
        #expect(sound.statedSize == 8)
    }

    @Test("A length that no file can have is damage, also if the file can end early")
    func invalidLength() {
        // A box that is shorter than its own header, and a segment without a marker
        let box = ByteSection(ByteReader([0, 0, 0, 7] + Array("moov".utf8)))
        let segment = ByteSection(ByteReader([0xE1, 0, 2]))
        for (file, layout) in [(box, ChunkLayout.iso), (segment, .jpeg)] {
            let chunks = file.chunks(layout: layout, canEndEarly: true)
            #expect(chunks.map(\.count) == .failure(.damaged))
        }
    }

    @Test(
        "A Matroska number that is too wide is damage",
        arguments: [[0x08, 0, 0, 0, 1, 0x80], [0xEC, 0, 0, 0, 0, 0, 0, 0, 0, 0]] as [[UInt8]])
    func tooWide(bytes: [UInt8]) {
        let chunks = ByteSection(ByteReader(bytes)).chunks(layout: .ebml)
        #expect(chunks.map(\.count) == .failure(.damaged))
    }

    @Test("Pieces that are larger together than any file are damage")
    func hugePieces() throws {
        let file = ByteSection(ByteReader(size: .max / 2) { _, _ in .success(()) })
        #expect(try ByteSection.joined([file, file]).get().size == .max - 1)
        #expect(throws: ByteReaderError.damaged) {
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
}
