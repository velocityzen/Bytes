import Foundation

extension [Chunk] {
    /// Returns the chunks in the first RIFF list of the given type.
    ///
    /// RIFF files store related values in a chunk with the name `LIST`. The content of that chunk
    /// starts with four characters for the type of the list, and more chunks follow. This example
    /// reads the title of a WAV file from its `INFO` list:
    ///
    /// ```swift
    /// let title = chunks
    ///     .list(ofType: "INFO")
    ///     .flatMapFound { info in info.text(of: "INAM") }
    /// ```
    ///
    /// - Parameter type: The type of the list, such as `INFO`.
    /// - Returns: The chunks in the list, or `nil` if there is no list of this type.
    public func list(ofType type: ChunkName) -> Result<[Chunk]?, ByteReaderError> {
        filter { $0.name == "LIST" }
            .firstValue { list in
                list.content.decode(at: 0, upTo: 4) { $0.name(at: 0) == type ? list : nil }
            }
            .mapFound { list in list.content.chunks(layout: .riff, from: 4) }
    }

    /// Returns the text of the first chunk that has the given name and is not empty.
    ///
    /// RIFF does not specify an encoding for text. This function tries UTF-8 first, because text in
    /// another encoding is almost never valid UTF-8. If the bytes are not valid UTF-8, it uses
    /// Latin-1.
    ///
    /// - Parameter name: The name of the chunk, such as `INAM` for a title.
    /// - Returns: The text without white space at both ends, or `nil` if no chunk with the name
    ///   contains text.
    public func text(of name: ChunkName) -> Result<String?, ByteReaderError> {
        firstValue { chunk in
            chunk.name == name
                ? chunk.content.decode(at: 0, upTo: chunk.content.size) {
                    $0.text(encoding: .utf8) ?? $0.text(encoding: .isoLatin1)
                }
                : .success(nil)
        }
    }
}
