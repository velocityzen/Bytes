# ``Bytes/ByteSection``

## Topics

### Creating a section

- ``init(_:)``
- ``section(at:count:)``
- ``section(from:)``
- ``joined(_:)``

### Reading bytes

- ``size``
- ``read(at:count:)``
- ``read(at:upTo:)``
- ``readAll()``
- ``scan(at:upTo:)``

### Decoding values

- ``integer(_:at:order:)``
- ``decode(at:upTo:_:)``

### Finding chunks

- ``chunks(layout:from:until:)``
- ``chunk(named:layout:from:)``
- ``chunks(layout:from:canEndEarly:until:)``
- ``chunk(named:layout:from:canEndEarly:)``
- ``form()``

### Searching for bytes

- ``firstOffset(of:)``
- ``lastOffset(of:)``

### Controlling the cost of reads

- ``limited(to:)``
- ``loaded()``
