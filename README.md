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
    .package(url: "https://github.com/velocityzen/Bytes", .upToNextMinor(from: "0.5.0"))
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

Many formats are a sequence of parts that have a name and a length. Bytes calls all of them chunks. A layout tells how a format writes the name and the length:

| Layout | Files | Offset of the first chunk |
| --- | --- | --- |
| `.iso` | MP4, MOV, HEIC | 0 |
| `.riff` | WAV, AVI, WebP | 12 |
| `.iff` | AIFF | 12 |
| `.png` | PNG | 8 |
| `.caf` | CAF | 8 |
| `.midi` | MIDI | 0 |
| `.icns` | ICNS | 8 |
| `.jpeg` | JPEG | 0 |
| `.flac` | FLAC | 4 |
| `.ebml` | Matroska, WebM | 0 |

In JPEG, FLAC and Matroska files, the name is a number. For example, the Exif data of a JPEG file is in the chunk `ChunkName(code: 0xFFE1)`.

| Function | What it does |
| --- | --- |
| `chunks(layout:from:until:)` | Lists the chunks, and reads only their headers |
| `chunk(named:layout:from:)` | Returns the content of the first chunk with a name |
| `firstOffset(of:)` | Finds the first place where a sequence of bytes occurs |
| `lastOffset(of:)` | Finds the last place where a sequence of bytes occurs |

A search reads a small part of the file at a time, so a large file takes no more memory than a small one.

### Read a file that ends early

A file can end in the middle of a chunk, for example because a download was interrupted. The two functions above then fail with the error `damaged`. To read what is there, use the functions with `canEndEarly`:

```swift
// All boxes of an MP4 file that is not complete
let boxes = file.chunks(layout: .iso, canEndEarly: true)

// The index of the file, or the part of it that is there
let index = file.chunk(named: "moov", layout: .iso, canEndEarly: true)
```

The last chunk then has the bytes up to the end of the file. To find such a chunk, compare `statedSize`, which is the size that the file states, with `content.size`. The `statedSize` is `nil` if the file does not contain the real length, as in a live recording.

The layouts `.riff` and `.iff` always permit a last chunk that is longer than the file, because an interrupted recording often has one.

### Read a format with another layout

You cannot add a case to `ChunkLayout`, but `unfold` reads any list in which each part tells where the next one starts. Your closure gets the offset of a part. It returns the part and the offset of the next one, or `nil` at the end of the list. This example lists the tags of a Flash video (FLV) file:

```swift
extension ByteSection {
    func flashTags() -> Result<[(name: ChunkName, content: ByteSection)], ByteReaderError> {
        // The first tag is at offset 13
        unfold(from: 13) { offset in
            guard offset < size else {
                return .success(nil)
            }
            // A tag starts with a type of one byte and a length of three bytes
            return integer(UInt32.self, at: offset, order: .bigEndian).flatMap { field in
                let name = ChunkName(code: field >> 24)
                let length = Int(field & 0xFF_FFFF)
                // The header has 11 bytes, and four more bytes follow the content
                return section(at: offset + 11, count: length).map { content in
                    (value: (name, content), next: offset + 11 + length + 4)
                }
            }
        }
    }
}
```

If the file is cut off in the middle of a tag, the result is the error `damaged`. To stop at one tag, use the `until` parameter of `unfold`.

## Decode values

The closure of `decode(at:upTo:_:)` gets a `RawSpan`, which is a view of the bytes without a copy. If you leave out both numbers, the closure gets the whole section. These functions decode its bytes. They return `nil` if the bytes do not contain a valid value.

| Function | What it does |
| --- | --- |
| `byte(at:)` | Returns one byte |
| `integer(_:at:order:)` | Decodes an integer of a type, such as `UInt32`, in either byte order |
| `integer(at:count:order:)` | Decodes an unsigned integer of 1 to 8 bytes |
| `text(encoding:)` | Decodes all bytes as text in a `String.Encoding`, such as `.utf8` |
| `text(at:count:encoding:)` | Decodes one text field |
| `name(at:)` | Decodes the name of a chunk |
| `offset(of:from:)` | Finds a byte |

Three more help you with a signature, with unused space and with bytes that you want to keep:

| Function | What it does |
| --- | --- |
| `starts(with:)` | Compares the first bytes with a signature, such as `"RIFF".utf8` |
| `isZero` | Tells if all bytes are zero |
| `[UInt8](copying:)` | Creates an array with a copy of the bytes |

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

To read many values from a small section, load it into memory with `loaded()`. Later reads are faster, but they still count against the limit. If the section is already in memory, `loaded()` copies nothing and has no cost.

## Development

Run the tests with this command:

```bash
swift test
```

The tests include property tests, which try many random inputs. They use [hegel-swift](https://github.com/velocityzen/hegel-swift) and run only on macOS and Linux.

The benchmarks are in a separate package. See [Benchmarks](Benchmarks/README.md).

## License

Bytes is available under the MIT license. See [LICENSE](LICENSE).
