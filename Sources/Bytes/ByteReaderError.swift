import Foundation

/// An error that tells you why a part of a file cannot be read.
///
/// The error does not know the path of the file. If you show the error to a person, put the path
/// before the description:
///
/// ```swift
/// print("\(path): \(error)")  // photo.png: its content is damaged
/// ```
public enum ByteReaderError: Error, Sendable, Equatable {
    /// The system cannot open or read the file.
    ///
    /// The first value is the reason in words, such as `permission denied`. It is for people, and
    /// its text can change. To find out in code what happened, use `code`. It is the error code of
    /// the system, or `nil` if the reason does not come from the system:
    ///
    /// ```swift
    /// if case .failure(.unreadable(_, code: .ENOENT)) = result {
    ///     print("There is no such file.")
    /// }
    /// ```
    case unreadable(String, code: POSIXErrorCode? = nil)
    /// The file contains an offset, a length or a value that is not valid.
    ///
    /// For example, a chunk is longer than the file that contains it.
    case damaged
    /// The total cost of the reads is over the limit of the reader.
    ///
    /// The limit stops a parser that a hostile file keeps busy. If a valid file causes this error,
    /// give the reader a higher limit. See ``ByteReader``.
    case readLimitExceeded
}

extension ByteReaderError: CustomStringConvertible, LocalizedError {
    /// A description of the error that reads well after the path of the file.
    public var description: String {
        switch self {
            case .unreadable(let reason, _): "it could not be read: \(reason)"
            case .damaged: "its content is damaged"
            case .readLimitExceeded: "it needs more reading than the read limit permits"
        }
    }

    /// The same text as ``description``. Foundation uses it for `localizedDescription`.
    public var errorDescription: String? { description }
}
