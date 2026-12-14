# Working with Swift Types

Store and read Swift types directly, and convert values to binary data.

## Overview

Types conforming to ``ValueConvertible`` can be stored and read directly.
Conformances exist for common types (integers, `Bool`, `Double`, `String`, `Data`, `Date`, `UUID`, `URL`,
optionals, arrays, sets and dictionaries), and enums with raw values as well as `Codable` types
only need to declare the conformance:

```swift
enum Mode: String, ValueConvertible {
    case idle, active
}

struct Position: Codable, ValueConvertible {
    var x: Double
    var y: Double
}

// Converting a value throws if it can't be represented (e.g. `UInt64.max`)
try await storage.accept(Position(x: 1, y: 2), for: ["robot", "position"]).wait()
let position = await storage.currentValue(for: ["robot", "position"], as: Position.self)
```

Literals can be used wherever a ``Value`` is expected, e.g. `storage.accept(123, for: ["my", "value"])`.

### Typed nodes

A ``ValueStorageNode`` only accepts and returns values of a single type:

```swift
let mode = storage.valueNode(at: ["robot", "mode"], as: Mode.self)
try await mode.set(.active).wait()
let current = await mode.value() // Mode?
```

To spread a type over multiple paths, so that other components can read and subscribe
to individual parts, see <doc:StoringTrees>.

### Number ranges

Received messages may come from systems with a wider number range.
When decoding messages, integer values outside of the range of `Int` are clamped to `Int.min` or `Int.max`,
and doubles that are too large become infinity.
Conversions within Swift (e.g. with ``ValueConvertible``) never clamp, and fail instead.

### Encoding values

Values can be converted to binary data with a ``ValueEncoding``, e.g. to store them in files or databases.
The data either includes the value type, or only the content, if the type is stored separately:

```swift
let encoding = BinaryValueEncoding()
let data = try encoding.encode(value)
let decoded = try encoding.decode(data)

let content = try encoding.encodeContent(of: value)
let restored = try encoding.decodeContent(content, as: value.type)
```

``BinaryValueEncoding`` uses a compact binary format, which is the same as for values within messages of ``BinaryMessageEncoding``.
``JSONValueEncoding`` and ``CompactJSONValueEncoding`` represent values in the same way as ``JsonMessageEncoding`` and ``CompactJsonMessageEncoding`` do within messages.
``ProtobufValueEncoding`` uses the `PbValue` message of ``ProtobufMessageEncoding``.
``Value`` is also `Codable`, and encoded as `[type, value]`.
