# Bytes

A Swift library that reads any part of a file safely, without loading the whole file. Use it to write parsers for binary formats.

A parser takes its offsets and lengths from the file itself. So a damaged or hostile file can ask for any part, or send the parser in circles. Bytes protects the parser in two ways:

- A read outside the file fails with `ReadError.damaged`. It does not crash.
- Each read has a cost, and the total cost has a limit. A read over the limit fails with `ReadError.readLimitExceeded`.

## Installation

Add the package to your `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/velocityzen/Bytes", from: "0.3.0")
]
```

Then add `Bytes` to the dependencies of your target. It needs Swift 6.4 or later. It runs on macOS, iOS, tvOS, watchOS and visionOS 27 or later, and on Linux.

## Read a file

`ByteReader.file(at:)` returns a `Bracket`, which is a value that opens a file, runs your function and closes the file. `ByteSection` is a part of the file. Its offsets count from its own start, and a read outside of it fails.

This function reads the width of a PNG image:

```swift
import Bytes

func width(ofPNG path: String) -> Result<UInt32?, ReadError> {
    let withFile = ByteReader.file(at: path)
    return withFile { reader in
        ByteSection(reader)
            // The chunks start after the signature of 8 bytes
            .chunk("IHDR", .png, from: 8)
            .mapFound { header in header.integer(UInt32.self, at: 0, .big) }
    }
}
```

`Bracket` comes from [fp-swift-bracket](https://github.com/velocityzen/fp-swift-bracket). If your target enables the compiler feature `MemberImportVisibility`, add that package and `import FPBracket` too.

`ByteReader(_:)` reads `Data` in the same way, so a parser does not know where its bytes are. `ByteReader.file(descriptor:)` reads a file that you opened, and leaves its position as it is.

## What else it does

| Function | What it does |
| --- | --- |
| `ByteSection.chunks(_:from:until:)` | lists the chunks of ISO media (MP4, HEIC), RIFF, IFF and PNG files, and reads only their headers |
| `ByteSection.firstOffset(of:)`, `lastOffset(of:)` | search for a byte pattern in windows of a fixed size, so a large file takes no more memory than a small one |
| `ByteSection.loaded()` | reads a small part with many values into memory, under the same limit |
| `ByteSection.scan(at:upTo:)` | reads bytes that the parser does not keep, at a lower cost |
| `ByteSection.limited(to:)` | gives a step a read limit of its own |
| `ByteSection.joined(_:)` | reads pieces of a file as one section |
| `Data.integer(_:at:_:)`, `Data.text(_:)` | decode integers and text, and return `nil` if the bytes are not valid |
| `unfold(from:until:_:)` | collects values, where each value says where the next one is |

The usual read limit is 16 MB. Give another limit to `file(at:limit:)`, or use `limited(to:)` for one step.

## Tests

`swift test` runs example tests and property tests. The property tests use [hegel-swift](https://github.com/velocityzen/hegel-swift), and run on macOS and Linux only.

The [benchmarks](Benchmarks/README.md) are in a package of their own.

## License

MIT
