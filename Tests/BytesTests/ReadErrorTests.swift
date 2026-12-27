import Foundation
import Testing

@testable import Bytes

@Suite("Read errors")
struct ReadErrorTests {
    @Test(
        "Each error reads well after the path of a file",
        arguments: [
            (.unreadable("permission denied"), "it could not be read: permission denied"),
            (
                .unreadable("permission denied", code: .EACCES),
                "it could not be read: permission denied"
            ),
            (.damaged, "its content is damaged"),
            (.readLimitExceeded, "it takes too much reading"),
        ] as [(ReadError, String)])
    func descriptions(error: ReadError, description: String) {
        // Code that shows an error usually knows only that it is an `Error`
        #expect((error as any Error).localizedDescription == description)
    }
}
