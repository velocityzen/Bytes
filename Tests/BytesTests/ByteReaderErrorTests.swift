import Foundation
import Testing

@testable import Bytes

@Suite("Byte reader errors")
struct ByteReaderErrorTests {
    @Test(
        "Each error reads well after the path of a file",
        arguments: [
            (.unreadable("permission denied"), "it could not be read: permission denied"),
            (.damaged, "its content is damaged"),
            (.readLimitExceeded, "it needs more reading than the read limit permits"),
        ] as [(ByteReaderError, String)])
    func descriptions(error: ByteReaderError, description: String) {
        #expect("\(error)" == description)
        // Code that shows an error usually knows only that it is an `Error`
        #expect((error as any Error).localizedDescription == description)
    }
}
