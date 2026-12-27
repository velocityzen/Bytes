import FPBracket
import Foundation

extension ByteReader {
    /// The number of bytes that a short read takes from the file.
    ///
    /// Most formats keep several headers in a part of this size, so one system call reads them all.
    private static let windowSize = 4_096

    /// Returns a bracket that opens a file, passes a reader to your closure, and closes the file.
    ///
    /// A `Bracket` is a value that you call like a function. This one closes the file when your
    /// closure returns, even if the closure returns a failure.
    ///
    /// ```swift
    /// let withFile = ByteReader.file(at: "photo.png")
    /// let signature = withFile { reader in
    ///     reader.read(at: 0, count: 8)
    /// }
    /// ```
    ///
    /// Each call opens the file again and starts with the full read limit. If the path is a
    /// symbolic link, the bracket opens the file that the link points to. A folder, a named pipe or
    /// a device fails with ``ByteReaderError/unreadable(_:code:)``.
    ///
    /// - Important: Do not use the reader or its sections after your closure returns, because the
    ///   file is then closed. Each read fails with ``ByteReaderError/unreadable(_:code:)``.
    ///
    /// - Parameters:
    ///   - path: The path of the file.
    ///   - limit: The total cost of the reads that each reader permits, in bytes.
    /// - Returns: A bracket that you call with a closure. The call returns the result of the
    ///   closure, or a failure if the file cannot be opened.
    public static func file(
        at path: String, limit: Int = defaultLimit
    ) -> Bracket<ByteReader, ByteReaderError> {
        Bracket(
            acquire: {
                openFile(at: path).flatMap { descriptor in
                    file(descriptor: descriptor, limit: limit)
                        .map { reader in
                            reader.openDescriptor = descriptor
                            return reader
                        }
                        .mapError { error in
                            _ = close(descriptor)
                            return error
                        }
                }
            },
            // Nothing was written, so a failure to close the file loses no data
            dispose: { reader in
                _ = reader.openDescriptor.map(close)
                reader.isClosed = true
                return .success(())
            }
        )
    }

    /// Returns a bracket that opens the file of a URL, and closes it when your closure returns.
    ///
    /// This is the same as ``file(at:limit:)-(String,_)`` with the path of the URL. A URL that is
    /// not for a file, such as a web address, fails with ``ByteReaderError/unreadable(_:code:)``.
    ///
    /// - Parameters:
    ///   - url: The URL of the file.
    ///   - limit: The total cost of the reads that each reader permits, in bytes.
    /// - Returns: A bracket that you call with a closure. The call returns the result of the
    ///   closure, or a failure if the file cannot be opened.
    public static func file(
        at url: URL, limit: Int = defaultLimit
    ) -> Bracket<ByteReader, ByteReaderError> {
        // The path of a web address can also be the path of a file on this computer
        guard url.isFileURL else {
            return Bracket(
                acquire: { .failure(.unreadable("its URL is not the URL of a file")) },
                dispose: { _ in .success(()) })
        }
        return file(at: url.path(percentEncoded: false), limit: limit)
    }

    /// Creates a reader of a file that you opened.
    ///
    /// Keep the file open while you use the reader, and close it yourself when you are done. The
    /// reader does not use or change the current position in the file.
    ///
    /// - Parameters:
    ///   - descriptor: The descriptor of a file that is open for reading.
    ///   - limit: The total cost of the reads that the reader permits, in bytes.
    /// - Returns: A reader, or ``ByteReaderError/unreadable(_:code:)`` if the descriptor does not
    ///   belong to an open file. A folder, a pipe or a device is not a file.
    public static func file(
        descriptor: Int32, limit: Int = defaultLimit
    ) -> Result<ByteReader, ByteReaderError> {
        var info = stat()
        guard unsafe fstat(descriptor, &info) == 0 else {
            return .failure(unreadable(errno))
        }
        guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
            return .failure(.unreadable("it is not a file"))
        }
        // Only a device with 32 bits has files that are too large
        guard let size = Int(exactly: info.st_size) else {
            return .failure(.unreadable("it is too large"))
        }
        return .success(
            ByteReader(
                size: size, limit: limit, windowSize: windowSize,
                source: { bytes, offset, _ in
                    read(from: descriptor, at: offset, into: &bytes)
                }))
    }

    /// Opens a file for reading and returns its descriptor.
    private static func openFile(at path: String) -> Result<Int32, ByteReaderError> {
        // For the system the path ends at the first NUL, so it would open a different file
        guard path.utf8.firstIndex(of: 0) == nil else {
            return .failure(.unreadable("its path contains a NUL character"))
        }
        // Without O_NONBLOCK, opening a named pipe waits until a program writes to it
        let descriptor = path.withCString { unsafe open($0, O_RDONLY | O_CLOEXEC | O_NONBLOCK) }
        return descriptor >= 0 ? .success(descriptor) : .failure(unreadable(errno))
    }

    /// Appends bytes of an open file, starting at an offset, until the span is full or the file
    /// ends.
    private static func read(
        from descriptor: Int32, at offset: Int, into bytes: inout OutputSpan<UInt8>
    ) -> Result<Void, ByteReaderError> {
        unsafe bytes.withUnsafeMutableBufferPointer { buffer, filled in
            while filled < buffer.count {
                let free = unsafe UnsafeMutableBufferPointer(rebasing: buffer[filled...])
                let count = unsafe pread(
                    descriptor, free.baseAddress, free.count, off_t(offset + filled))
                if count > 0 {
                    filled += count
                } else if count == 0 {
                    break
                } else if errno != EINTR {
                    return .failure(unreadable(errno))
                }
            }
            return .success(())
        }
    }

    /// Returns an error that describes a system error code in words.
    private static func unreadable(_ number: Int32) -> ByteReaderError {
        let code = POSIXErrorCode(rawValue: number)
        return switch code {
            case .ENOENT: .unreadable("no such file or directory", code: code)
            case .EACCES, .EPERM: .unreadable("permission denied", code: code)
            default: .unreadable(POSIXError(code ?? .EIO).localizedDescription, code: code)
        }
    }
}
