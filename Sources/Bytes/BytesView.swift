import Foundation

/// Bytes that a reader has in memory, for code in this library that does not pass them on.
///
/// A span cannot leave the function that creates it. So this type keeps the owner of the bytes, and
/// gives a span to a closure. It does not copy the bytes, but it keeps all bytes of the owner in
/// memory.
@usableFromInline
struct BytesView {
    /// A value that owns bytes in memory.
    @usableFromInline
    enum Owner {
        case array([UInt8])
        /// Bytes from the user of the library. This can be a file that is mapped into memory, and a
        /// copy into an array reads the whole file.
        case data(Data)

        /// The number of bytes.
        var count: Int {
            switch self {
                case .array(let bytes): bytes.count
                case .data(let data): data.count
            }
        }
    }

    @usableFromInline
    let owner: Owner
    /// The place of the bytes in the owner. The first byte of the owner is at zero.
    @usableFromInline
    let range: Range<Int>

    init(owner: Owner, range: Range<Int>) {
        self.owner = owner
        self.range = range
    }

    /// Passes the bytes to a closure.
    @inlinable
    func withSpan<Value>(_ body: (_ bytes: RawSpan) -> Value) -> Value {
        switch owner {
            case .array(let bytes): body(bytes.span.bytes.extracting(range))
            case .data(let data): body(data.bytes.extracting(range))
        }
    }

    /// The bytes as an array that does not keep other bytes in memory.
    var array: [UInt8] {
        if case .array(let bytes) = owner, bytes.count == range.count {
            return bytes
        }
        // For a few bytes, this is twice as fast as an array that a closure fills
        return withSpan { bytes in bytes.withUnsafeBytes { unsafe Array($0) } }
    }
}

extension OutputSpan<UInt8> {
    /// Appends all bytes of a span. There must be enough free space for them.
    ///
    /// A loop over the bytes needs no pointers, but it is very slow in a debug build.
    mutating func append(copying bytes: RawSpan) {
        // In a release build, the system function does not look at the size
        precondition(bytes.byteCount <= freeCapacity, "the bytes do not fit into the span")
        unsafe withUnsafeMutableBufferPointer { buffer, count in
            let free = unsafe UnsafeMutableBufferPointer(rebasing: buffer[count...])
            bytes.withUnsafeBytes {
                unsafe UnsafeMutableRawBufferPointer(free).copyMemory(from: $0)
            }
            count += bytes.byteCount
        }
    }
}
