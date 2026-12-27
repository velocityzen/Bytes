import Foundation

/// Runs a test with a folder for its files, and removes the folder when the test ends.
package func withTemporaryDirectory(_ body: (URL) throws -> Void) throws {
    let directory = URL.temporaryDirectory.appending(path: "bytes-reader-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try body(directory)
}
