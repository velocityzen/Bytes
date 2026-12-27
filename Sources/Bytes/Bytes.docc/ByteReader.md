# ``Bytes/ByteReader``

## Topics

### Opening a file

- ``file(at:limit:)-(String,_)``
- ``file(at:limit:)-(URL,_)``
- ``file(descriptor:limit:)``

### Reading from another source

- ``init(_:limit:)-([UInt8],_)``
- ``init(_:limit:)-(Data,_)``
- ``init(size:limit:windowSize:fill:)``

### Reading bytes

- ``size``
- ``read(at:count:)``
- ``scan(at:count:)``

### Setting the read limit

- ``defaultLimit``
- ``minimumCost``
- ``scanDiscount``
- ``limited(to:)``
