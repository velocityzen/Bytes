# ``BytesReader``

Read any part of a file safely, without loading the whole file.

## Overview

A parser takes its offsets and lengths from the file itself. So a damaged or hostile file can ask for any part, or send the parser in circles. A ``ByteReader`` protects the parser: a read outside the file fails, and the total cost of all reads has a limit.

A ``ByteSection`` is a part of a file, such as one chunk. Its offsets count from its own start, and a parser cannot leave it.

```swift
let withFile = ByteReader.file(at: "photo.png")
let width = withFile { reader in
    ByteSection(reader)
        .chunk("IHDR", .png, from: 8)
        .mapFound { header in header.integer(UInt32.self, at: 0, .big) }
}
```

Each function returns a `Result`, so you can join steps with `flatMap`. The first failure ends the work.

## Topics

### Reading

- ``ByteReader``
- ``ByteSection``
- ``ReadError``

### Values

- ``ByteOrder``
- ``TextEncoding``

### Chunks

- ``Chunk``
- ``ChunkLayout``
- ``ChunkName``

### Going through a file

- ``unfold(from:until:_:)``
