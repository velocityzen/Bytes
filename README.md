# Bytes

Bytes is a Swift library that reads any part of a file safely, without loading the whole file. Use it to write a parser for a binary format, such as an image, a sound or a video file.

A binary format stores the offsets and lengths of its parts in the file itself. Your parser must use those numbers, but a damaged or hostile file can contain any value. Bytes makes sure that such a file gives you an error:

- A read outside the file fails with `ByteReaderError.damaged`. It does not crash.
- A parser that reads too much fails with `ByteReaderError.readLimitExceeded`. This also stops a parser that a file sends in circles.

## Installation

Bytes needs Swift 6.4 or later. It runs on macOS, iOS, tvOS, watchOS and visionOS 27 or later, and on Linux.

Add the package to your `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/velocityzen/Bytes", .upToNextMinor(from: "0.4.0"))
]
```

Before version 1.0.0, a new minor version can change the API. With `upToNextMinor`, your package gets only the changes that keep your code working.

Then add the library to your target:

```swift
.target(
    name: "MyApp",
    dependencies: [
        .product(name: "Bytes", package: "Bytes")
    ]
)
```

## Read a value from a file

You need two types to read a file. A `ByteReader` opens the file and counts how much you read. A `ByteSection` is a part of the file with its own offsets and its own bounds.

This function reads the width of a PNG image. The chunks of a PNG file start after a signature of 8 bytes, and the width is the first integer in the `IHDR` chunk.

```swift
import Bytes

func width(ofPNGAt path: String) -> Result<UInt32?, ByteReaderError> {
    let withFile = ByteReader.file(at: path)
    return withFile { reader in
        ByteSection(reader)
            .chunk(named: "IHDR", layout: .png, from: 8)
            .mapFound { header in header.integer(UInt32.self, at: 0, order: .bigEndian) }
    }
}
```

The function returns `nil` if the file has no `IHDR` chunk. `mapFound` runs the next step only if the search finds something.

`ByteReader.file(at:)` returns a `Bracket`. This is a value that you call like a function. It opens the file, runs your closure and closes the file again. Do not use the reader after your closure returns, because each read then fails.

`Bracket` comes from [fp-swift-bracket](https://github.com/velocityzen/fp-swift-bracket). If your target enables the compiler feature `MemberImportVisibility`, add that package to your target and `import FPBracket`.

### Read from another source

A parser that takes a `ByteSection` works the same way with each of these sources:

| Source | How to create a reader |
| --- | --- |
| A path or a `URL` | `ByteReader.file(at: path)` |
| A file that you opened | `ByteReader.file(descriptor: descriptor)` |
| Bytes in memory | `ByteReader(bytes)`, with `[UInt8]` or `Data` |
| Your own source | `ByteReader(size:limit:windowSize:fill:)` |

## Read parts of a section

A read returns the bytes as `[UInt8]`.

| Function | What it does |
| --- | --- |
| `read(at:count:)` | Reads an exact number of bytes |
| `read(at:upTo:)` | Reads fewer bytes if the section ends first |
| `integer(_:at:order:)` | Reads one integer |
| `decode(at:upTo:_:)` | Reads a header with several fields in one read |
| `section(at:count:)` | Returns a smaller section, without a read |
| `ByteSection.joined(_:)` | Joins pieces of a file into one section |

## Find chunks and bytes

Many formats are a sequence of parts that have a name and a length. Bytes calls all of them chunks. It supports the layouts of ISO media files (MP4, MOV, HEIC), RIFF files (WAV, AVI, WebP), IFF files (AIFF) and PNG files.

| Function | What it does |
| --- | --- |
| `chunks(layout:from:until:)` | Lists the chunks, and reads only their headers |
| `chunk(named:layout:from:)` | Returns the content of the first chunk with a name |
| `firstOffset(of:)` | Finds the first place where a sequence of bytes occurs |
| `lastOffset(of:)` | Finds the last place where a sequence of bytes occurs |

A search reads a small part of the file at a time, so a large file takes no more memory than a small one.

## Decode values

The closure of `decode(at:upTo:_:)` gets a `RawSpan`, which is a view of the bytes without a copy. These functions decode its bytes. They return `nil` if the bytes do not contain a valid value.

| Function | What it does |
| --- | --- |
| `integer(_:at:order:)` | Decodes an integer of a type, such as `UInt32`, in either byte order |
| `integer(at:count:order:)` | Decodes an unsigned integer of 1 to 8 bytes |
| `text(encoding:)` | Decodes all bytes as text in a `String.Encoding`, such as `.utf8` |
| `text(at:count:encoding:)` | Decodes one text field |
| `name(at:)` | Decodes the name of a chunk |
| `offset(of:from:)` | Finds a byte |

```swift
// A TAR header starts with the name of the file, in a field of 100 bytes
let name = file.decode(at: 0, upTo: 512) { header in
    header.text(at: 0, count: 100, encoding: .utf8)
}
```

A bitmask is an integer in which each bit is one setting. To decode a bitmask, read the integer and make an `OptionSet` from it:

```swift
struct Features: OptionSet {
    let rawValue: UInt8
    static let animation = Self(rawValue: 1 << 1)
    static let alpha = Self(rawValue: 1 << 4)
}

// The first byte of the VP8X chunk tells which features a WebP image has
let features = file.chunk(named: "VP8X", layout: .riff, from: 12)
    .mapFound { header in
        header.integer(UInt8.self, at: 0, order: .littleEndian).map(Features.init(rawValue:))
    }
```

To decode bytes that you already have, get a `RawSpan` from them. For an array, use `bytes.span.bytes`. For `Data`, use `data.bytes`.

## Set the read limit

Each read has a cost. The cost is the number of bytes that you ask for, but at least 64. The total cost of all reads has a limit of 16 MB by default, which is enough for most parsers.

If your parser must read more, you have three options:

- To change the limit for the whole file, use `ByteReader.file(at:limit:)`.
- To give one step a limit of its own, use `limited(to:)`. This is useful for a search through a large file.
- To look at many bytes that you do not keep, use `scan(at:upTo:)`. It costs up to 32 times less than a read.

To read many values from a small section, load it into memory with `loaded()`. Later reads are faster, but they still count against the limit.

## Development

Run the tests with this command:

```bash
swift test
```

The tests include property tests, which try many random inputs. They use [hegel-swift](https://github.com/velocityzen/hegel-swift) and run only on macOS and Linux.

The benchmarks are in a separate package. See [Benchmarks](Benchmarks/README.md).

## License

Bytes is available under the MIT license. See [LICENSE](LICENSE).
