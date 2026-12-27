import Foundation

/// The reason why a part of a file cannot be read.
///
/// The descriptions do not contain the path of the file. They are worded so that they can follow
/// it, for example `a.jpg: its content is damaged`.
public enum ReadError: Error, Sendable, Equatable, LocalizedError {
    /// The file cannot be opened or read. The text gives the reason, such as
    /// `permission denied`.
    case unreadable(String)
    /// The file contains a length, an offset or a value that is not valid.
    case damaged
    /// The reads cost more than the limit of the reader.
    ///
    /// The limit protects your app from files that are made to keep a parser busy.
    case readLimitExceeded

    /// A description that can follow the path of the file.
    public var errorDescription: String? {
        switch self {
            case .unreadable(let reason): "it could not be read: \(reason)"
            case .damaged: "its content is damaged"
            case .readLimitExceeded: "it takes too much reading"
        }
    }
}
