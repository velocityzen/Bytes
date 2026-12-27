import Foundation

/// The number of bytes that a search reads at once.
private let searchWindow = 65_536

extension ByteSection {
    /// Returns the offset of the first place where a pattern occurs.
    ///
    /// The search reads the section in windows of a fixed size, so a large section takes no more
    /// memory than a small one. It stops at the first match, and costs about as much as the bytes
    /// up to there. If a section is larger than the limit of its reader, give the search a limit
    /// of its own with ``limited(to:)``.
    ///
    /// - Parameter pattern: The bytes to find. An empty pattern occurs at offset zero.
    /// - Returns: The offset, or `nil` if the pattern does not occur.
    public func firstOffset(of pattern: some Collection<UInt8>) -> Result<Int?, ReadError> {
        firstOffset(of: Array(pattern), window: searchWindow)
    }

    /// Returns the offset of the last place where a pattern occurs.
    ///
    /// This is the same as ``firstOffset(of:)``, but it starts at the end of the section and
    /// reads backward.
    ///
    /// - Parameter pattern: The bytes to find. An empty pattern occurs at the end.
    /// - Returns: The offset, or `nil` if the pattern does not occur.
    public func lastOffset(of pattern: some Collection<UInt8>) -> Result<Int?, ReadError> {
        lastOffset(of: Array(pattern), window: searchWindow)
    }

    func firstOffset(of pattern: [UInt8], window: Int) -> Result<Int?, ReadError> {
        // Two windows share the bytes in which a match can start in one and end in the other
        let shared = max(0, pattern.count - 1)
        let window = max(window, shared + 1)
        var buffer = Data()
        var start = 0
        while size - start >= pattern.count {
            let end = start + min(window, size - start)
            switch find(pattern, in: start..<end, &buffer, { $0.firstOffset(of: $1) }) {
                case .success(nil) where end < size: start = end - shared
                case let result: return result
            }
        }
        return .success(nil)
    }

    func lastOffset(of pattern: [UInt8], window: Int) -> Result<Int?, ReadError> {
        let shared = max(0, pattern.count - 1)
        let window = max(window, shared + 1)
        var buffer = Data()
        var end = size
        while end >= pattern.count {
            let start = max(0, end - window)
            switch find(pattern, in: start..<end, &buffer, { $0.lastOffset(of: $1) }) {
                case .success(nil) where start > 0: end = start + shared
                case let result: return result
            }
        }
        return .success(nil)
    }

    /// Searches in one window, and returns the offset of a match in the section.
    private func find(
        _ pattern: [UInt8], in window: Range<Int>, _ buffer: inout Data,
        _ search: (UnsafeRawBufferPointer, UnsafeRawBufferPointer) -> Int?
    ) -> Result<Int?, ReadError> {
        withBytes(at: window.lowerBound, count: window.count, buffer: &buffer) { bytes in
            pattern.withUnsafeBytes { search(bytes, $0) }.map { window.lowerBound + $0 }
        }
    }
}

extension UnsafeRawBufferPointer {
    /// Returns the offset of the first place where the bytes of `pattern` occur.
    fileprivate func firstOffset(of pattern: UnsafeRawBufferPointer) -> Int? {
        guard let first = pattern.first else {
            return 0
        }
        var start = 0
        while start <= count - pattern.count {
            if self[start] != first {
                // The system function skips the bytes between two candidates fast
                guard let next = offset(of: first, from: start) else {
                    return nil
                }
                start = next
            } else if hasBytes(of: pattern, at: start) {
                return start
            } else {
                start += 1
            }
        }
        return nil
    }

    /// Returns the offset of the last place where the bytes of `pattern` occur.
    fileprivate func lastOffset(of pattern: UnsafeRawBufferPointer) -> Int? {
        pattern.count <= count
            ? (0...count - pattern.count).last { hasBytes(of: pattern, at: $0) } : nil
    }

    /// Returns `true` if the bytes at `start` are those of `pattern`. All must be inside.
    private func hasBytes(of pattern: UnsafeRawBufferPointer, at start: Int) -> Bool {
        pattern.indices.allSatisfy { self[start + $0] == pattern[$0] }
    }
}
