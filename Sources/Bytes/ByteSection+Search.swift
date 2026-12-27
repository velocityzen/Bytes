import Foundation

/// The number of bytes that a search reads first. Each later window is twice as long as the one
/// before, so a long search needs few reads, and a short one does not read much too far.
private let searchWindow = 65_536
/// The number of bytes at which the windows of a search stop growing.
private let largestSearchWindow = 1_048_576

extension ByteSection {
    /// Finds the first place where a sequence of bytes occurs in the section.
    ///
    /// ```swift
    /// let offset = file.firstOffset(of: "%PDF-".utf8)
    /// ```
    ///
    /// The search reads a part of the section at a time, so a large section takes no more memory
    /// than a small one. The first part is 64 KB, and each later part is twice as long, up to 1 MB.
    /// The search stops after the part with the first match. So the cost can be about 1 MB more
    /// than the number of bytes before the match. If there is no match, the cost is about the size
    /// of the section. For a very long pattern, it can be twice as much.
    ///
    /// The search fails with ``ByteReaderError/readLimitExceeded`` if it goes over the read limit.
    /// To search a large section, use ``limited(to:)`` to give the search a limit of its own.
    ///
    /// - Parameter pattern: The bytes to find. An empty pattern occurs at offset zero.
    /// - Returns: The offset of the first byte of the match, or `nil` if there is no match.
    public func firstOffset(of pattern: some Collection<UInt8>) -> Result<Int?, ByteReaderError> {
        firstOffset(of: Array(pattern), window: searchWindow)
    }

    /// Finds the last place where a sequence of bytes occurs in the section.
    ///
    /// This function works like ``firstOffset(of:)``, but it starts at the end of the section and
    /// reads backward. Use it for formats that store their index at the end, such as ZIP.
    ///
    /// - Parameter pattern: The bytes to find. An empty pattern occurs at the end of the section.
    /// - Returns: The offset of the first byte of the match, or `nil` if there is no match.
    public func lastOffset(of pattern: some Collection<UInt8>) -> Result<Int?, ByteReaderError> {
        lastOffset(of: Array(pattern), window: searchWindow)
    }

    // Two windows share the bytes in which a match can start in one and end in the other. More than
    // half of each window is new, so a search reads each byte at most twice.

    func firstOffset(of pattern: [UInt8], window: Int) -> Result<Int?, ByteReaderError> {
        var window = max(window, 2 * pattern.count)
        var start = 0
        while size - start >= pattern.count {
            switch decode(at: start, upTo: window, { $0.firstOffset(of: pattern.span.bytes) }) {
                case .success(nil):
                    start += window - pattern.count + 1
                    window = max(window, min(2 * window, largestSearchWindow))
                case .success(let match?): return .success(start + match)
                case .failure(let error): return .failure(error)
            }
        }
        return .success(nil)
    }

    func lastOffset(of pattern: [UInt8], window: Int) -> Result<Int?, ByteReaderError> {
        var window = max(window, 2 * pattern.count)
        var end = size
        while end >= pattern.count {
            let start = max(0, end - window)
            switch decode(at: start, upTo: end - start, { $0.lastOffset(of: pattern.span.bytes) }) {
                case .success(nil):
                    end = start + pattern.count - 1
                    window = max(window, min(2 * window, largestSearchWindow))
                case .success(let match?): return .success(start + match)
                case .failure(let error): return .failure(error)
            }
        }
        return .success(nil)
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
