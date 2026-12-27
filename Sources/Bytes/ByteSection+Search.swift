import Foundation

/// The number of bytes that a search reads at once.
private let searchWindow = 65_536

extension ByteSection {
    /// Finds the first place where a sequence of bytes occurs in the section.
    ///
    /// ```swift
    /// let offset = file.firstOffset(of: "%PDF-".utf8)
    /// ```
    ///
    /// The search reads a small part of the section at a time, so a large section takes no more
    /// memory than a small one. It stops at the first match. The cost is about the number of bytes
    /// before the match, or the size of the section if there is no match. For a pattern of more
    /// than 32 KB, it can be twice as much.
    ///
    /// The search fails with ``ReadError/readLimitExceeded`` if it goes over the read limit. To
    /// search a large section, use ``limited(to:)`` to give the search a limit of its own.
    ///
    /// - Parameter pattern: The bytes to find. An empty pattern occurs at offset zero.
    /// - Returns: The offset of the first byte of the match, or `nil` if there is no match.
    public func firstOffset(of pattern: some Collection<UInt8>) -> Result<Int?, ReadError> {
        firstOffset(of: Array(pattern), window: searchWindow)
    }

    /// Finds the last place where a sequence of bytes occurs in the section.
    ///
    /// This function works like ``firstOffset(of:)``, but it starts at the end of the section and
    /// reads backward. Use it for formats that store their index at the end, such as ZIP.
    ///
    /// - Parameter pattern: The bytes to find. An empty pattern occurs at the end of the section.
    /// - Returns: The offset of the first byte of the match, or `nil` if there is no match.
    public func lastOffset(of pattern: some Collection<UInt8>) -> Result<Int?, ReadError> {
        lastOffset(of: Array(pattern), window: searchWindow)
    }

    func firstOffset(of pattern: [UInt8], window: Int) -> Result<Int?, ReadError> {
        // Two windows share the bytes in which a match can start in one and end in the other
        let shared = max(0, pattern.count - 1)
        // More than half of each window is new, so the search reads each byte at most twice
        let window = max(window, 2 * pattern.count)
        var buffer: [UInt8] = []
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
        let window = max(window, 2 * pattern.count)
        var buffer: [UInt8] = []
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

    /// Searches one window, and returns the offset of the match in the section.
    private func find(
        _ pattern: [UInt8], in window: Range<Int>, _ buffer: inout [UInt8],
        _ search: (_ bytes: RawSpan, _ pattern: RawSpan) -> Int?
    ) -> Result<Int?, ReadError> {
        withBytes(at: window.lowerBound, count: window.count, buffer: &buffer) { bytes in
            search(bytes, pattern.span.bytes).map { window.lowerBound + $0 }
        }
    }
}

extension RawSpan {
    /// Returns the offset of the first place where the bytes of `pattern` occur.
    fileprivate func firstOffset(of pattern: RawSpan) -> Int? {
        guard !pattern.isEmpty else {
            return 0
        }
        let first = pattern[0]
        var start = 0
        while start <= byteCount - pattern.byteCount {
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
    fileprivate func lastOffset(of pattern: RawSpan) -> Int? {
        guard !pattern.isEmpty else {
            return byteCount
        }
        let first = pattern[0]
        var start = byteCount - pattern.byteCount
        while start >= 0 {
            if self[start] == first, hasBytes(of: pattern, at: start) {
                return start
            }
            start -= 1
        }
        return nil
    }

    /// Returns `true` if the bytes at `start` are those of `pattern`, which is not empty. All must
    /// be inside.
    private func hasBytes(of pattern: RawSpan, at start: Int) -> Bool {
        let last = pattern.byteCount - 1
        // At most offsets the last byte is different, and a call to the system function is slower
        guard self[start + last] == pattern[last] else {
            return false
        }
        return extracting(start...start + last).withUnsafeBytes { bytes in
            pattern.withUnsafeBytes { expected in
                guard let first = bytes.baseAddress, let other = expected.baseAddress else {
                    return false
                }
                return unsafe memcmp(first, other, expected.count) == 0
            }
        }
    }
}
