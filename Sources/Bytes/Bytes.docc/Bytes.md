# ``Bytes``

Read any part of a file safely, without loading the whole file.

## Overview

Use Bytes to write a parser for a binary format, such as an image, a sound or a video file.

A binary format stores the offsets and lengths of its parts in the file itself. Your parser must use those numbers, but a damaged or hostile file can contain any value. Bytes makes sure that such a file gives you an error:

- A read outside the file fails with ``ByteReaderError/damaged``. It does not crash.
- A parser that reads too much fails with ``ByteReaderError/readLimitExceeded``. This also stops a parser that a file sends in circles.

### Read a value from a file

You need two types to read a file. A ``ByteReader`` opens the file and counts how much you read. A ``ByteSection`` is a part of the file with its own offsets and its own bounds.

This example reads the width of a PNG image. The chunks of a PNG file start after a signature of 8 bytes, and the width is the first integer in the `IHDR` chunk.

```swift
import Bytes

let withFile = ByteReader.file(at: "photo.png")
let width = withFile { reader in
    ByteSection(reader)
        .chunk(named: "IHDR", layout: .png, from: 8)
        .mapFound { header in header.integer(UInt32.self, at: 0, order: .bigEndian) }
}
```

The file is open only while the closure runs. The type of `width` is `Result<UInt32?, ByteReaderError>`. The value is `nil` if the file has no `IHDR` chunk.

### Combine several steps

Each function that reads returns a `Result`, so you can join steps into one chain. The first failure ends the chain and becomes its result.

- Use `map` for a step that cannot fail.
- Use `flatMap` for a step that can fail.
- Use `mapFound` or `flatMapFound` after a search. The step runs only if the search finds something.

## Topics

### Reading a file

- ``ByteReader``
- ``ByteSection``
- ``ByteReaderError``

### Reading chunks

- ``Chunk``
- ``ChunkLayout``
- ``ChunkName``
- ``Swift/Array/list(ofType:)``
- ``Swift/Array/text(of:)``

### Decoding values

- ``Swift/RawSpan/byte(at:)``
- ``Swift/RawSpan/integer(_:at:order:)``
- ``Swift/RawSpan/integer(at:count:order:)``
- ``Swift/RawSpan/text(encoding:)``
- ``Swift/RawSpan/text(at:count:encoding:)``
- ``Swift/RawSpan/name(at:)``
- ``Swift/RawSpan/offset(of:from:)``
- ``Swift/RawSpan/starts(with:)``
- ``Swift/RawSpan/isZero``
- ``Swift/Array/init(copying:)``

### Combining steps

- ``Swift/Result/mapFound(_:)``
- ``Swift/Result/flatMapFound(_:)``
- ``Swift/Sequence/firstValue(_:)``
- ``unfold(from:until:_:)``
