import FP
import Foundation

extension ByteSection {
    /// Joins several sections into one.
    ///
    /// Some formats cut a value into pieces and store the pieces in different places. The joined
    /// section lets you read the value as if its bytes were in one place.
    ///
    /// Joining sections reads nothing from the file. Later reads take bytes only from the pieces
    /// that they need, and they count against the read limits of those pieces. A scan costs less
    /// than a read here too.
    ///
    /// - Parameter sections: The pieces, in the order in which they belong together.
    /// - Returns: The joined section, or ``ReadError/damaged`` if its size is too large for `Int`.
    ///   This can happen if a hostile file uses one large piece many times.
    public static func joined(_ sections: [ByteSection]) -> Result<ByteSection, ReadError> {
        Result.fromOptional(JoinedSections(sections), error: .damaged).map { pieces in
            ByteSection(
                ByteReader(
                    size: pieces.size, limit: .max, windowSize: 0,
                    source: pieces.append(to:at:isScan:)))
        }
    }
}

/// The pieces of a joined section, with the offset at which each piece starts.
private struct JoinedSections {
    /// The pieces that are not empty.
    private let sections: [ByteSection]
    /// The offset at which each piece starts. No two are equal, because no piece is empty.
    private let starts: [Int]
    /// The total size of all pieces, in bytes.
    let size: Int

    /// Finds the offset of each piece. Returns `nil` if the total size is too large for `Int`.
    init?(_ sections: [ByteSection]) {
        self.sections = sections.filter { $0.size > 0 }
        var end = 0
        var starts: [Int] = []
        starts.reserveCapacity(self.sections.count)
        for section in self.sections {
            starts.append(end)
            let (sum, isTooLarge) = end.addingReportingOverflow(section.size)
            guard !isTooLarge else {
                return nil
            }
            end = sum
        }
        self.starts = starts
        self.size = end
    }

    /// Appends the bytes at an offset until the span is full, from as many pieces as necessary.
    func append(
        to bytes: inout OutputSpan<UInt8>, at offset: Int, isScan: Bool
    ) -> Result<Void, ReadError> {
        var index = self.index(at: offset)
        while !bytes.isFull, sections.indices.contains(index) {
            let start = offset + bytes.count - starts[index]
            switch sections[index].view(at: start, upTo: bytes.freeCapacity, isScan: isScan) {
                case .failure(let error): return .failure(error)
                case .success(let view): view.withSpan { bytes.append(copying: $0) }
            }
            index += 1
        }
        return .success(())
    }

    /// Returns the index of the piece that contains `offset`.
    ///
    /// This is a binary search, because a file can have very many pieces.
    private func index(at offset: Int) -> Int {
        var range = 0..<starts.count
        while range.count > 1 {
            let middle = range.lowerBound + range.count / 2
            range = starts[middle] <= offset ? middle..<range.upperBound : range.lowerBound..<middle
        }
        return range.lowerBound
    }
}
