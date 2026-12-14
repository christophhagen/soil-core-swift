import Foundation

/**
 Encodes values using Google Protocol Buffers.

 Values use the same representation as the values within messages of ``ProtobufMessageEncoding``:

 - **Tagged** (``encode(_:)`` and ``decode(_:)``): A serialized `soil.PbValue` message,
   which consists of exactly one field of the `value` oneof.
 - **Content only** (``encodeContent(of:)`` and ``decodeContent(_:as:)``): The payload of the oneof field,
   without the field tag and length prefix. Paths, lists and maps are serialized `PbPath`, `PbList` and `PbMap` messages.

 ### Implementation details

 - **Tagged values:** The data must consist of exactly one known field of the `value` oneof.
   Data with unknown or repeated top-level fields is rejected. Nested values follow the decoding rules of messages.
 - **Equivalent strings:** Map keys are compared using Unicode canonical equivalence.
   Equivalent keys with different bytes are treated as duplicates, and the last entry is used.
 - **Deterministic encoding:** Map entries are sorted by key (using the ordering of `String`),
   and varints use the shortest form.
 - **Nesting:** Values with more than 50 nested lists and maps are rejected.
   This is approximately the default recursion limit of 100 messages of the official protobuf libraries,
   since each nested list or map consists of two protobuf messages (`PbValue` and `PbList` or `PbMap`).
 - **Integers:** Integers are converted to `Int` by truncation, which only affects platforms where `Int` has less than 64 bits.
 */
public struct ProtobufValueEncoding: ValueEncoding {

    public init() { }

    public func encode(_ value: Value) throws -> Data {
        var writer = ProtobufWriter()
        writer.prependTagged(value)
        return writer.data
    }

    public func decode(_ data: Data) throws -> Value {
        try read(data) { reader in
            var value: Value?
            var fieldCount = 0
            while let tag = try reader.readTag() {
                fieldCount += 1
                guard try reader.readValueField(tag, into: &value) else {
                    throw reader.error("Unexpected field \(tag.field) with wire type \(tag.wireType.rawValue)")
                }
            }
            guard fieldCount == 1, let value else {
                throw reader.error("Expected exactly one value field, found \(fieldCount)")
            }
            return value
        }
    }

    public func encodeContent(of value: Value) throws -> Data {
        var writer = ProtobufWriter()
        writer.prependContent(of: value)
        return writer.data
    }

    public func decodeContent(_ data: Data, as type: ValueType) throws -> Value {
        try read(data) { try $0.readContent(as: type) }
    }

    /// Read a value, and ensure that all data is used
    private func read(_ data: Data, using body: (inout ProtobufReader) throws -> Value) throws -> Value {
        try data.withUnsafeBytes { bytes in
            var reader = ProtobufReader(bytes: bytes)
            let value = try body(&reader)
            guard reader.isAtEnd else {
                throw reader.error("Unexpected bytes after encoded value")
            }
            return value
        }
    }
}
