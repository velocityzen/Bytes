import Foundation

/// An error that tells you why a part of a file cannot be read.
///
/// The error does not know the path of the file. If you show the error to a person, put the path
/// before the description:
///
/// ```swift
/// print("\(path): \(error.localizedDescription)")  // photo.png: its content is damaged
/// ```
public enum ReadError: Error, Sendable, Equatable, LocalizedError {
    /// The system cannot open or read the file.
    ///
    /// The associated value is the reason in words, such as `permission denied`.
    case unreadable(String)
    /// The file contains an offset, a length or a value that is not valid.
    ///
    /// For example, a chunk is longer than the file that contains it.
    case damaged
    /// The total cost of the reads is over the limit of the reader.
    ///
    /// The limit stops a parser that a hostile file keeps busy. If a valid file causes this error,
    /// give the reader a higher limit. See ``ByteReader``.
    case readLimitExceeded

    /// A description of the error that reads well after the path of the file.
    public var errorDescription: String? {
        switch self {
            case .unreadable(let reason): "it could not be read: \(reason)"
            case .damaged: "its content is damaged"
            case .readLimitExceeded: "it takes too much reading"
        }
    }
}
