import Testing
import Foundation
@testable import Soil

/// Create data from a hex string, ignoring whitespace
private func hex(_ string: String) -> Data {
    let digits = string
        .split(separator: "\n")
        .map { $0.split(separator: "//", maxSplits: 1, omittingEmptySubsequences: false).first ?? "" }
        .joined()
        .filter { !$0.isWhitespace }
    var data = Data()
    var index = digits.startIndex
    while index < digits.endIndex {
        let next = digits.index(index, offsetBy: 2)
        data.append(UInt8(digits[index..<next], radix: 16)!)
        index = next
    }
    return data
}

private let encoding = ProtobufMessageEncoding()
private let valueEncoding = ProtobufValueEncoding()

@Suite("Protobuf message encoding")
struct ProtobufMessageEncodingTests {

    // MARK: Specification examples

    @Test("Data message with an integer at the root path")
    func integerAtRoot() throws {
        let message = Message.value(.integer(42), for: [])
        let expected = hex("42 04 42 02 10 54")
        #expect(try encoding.encode(message) == expected)
        #expect(try encoding.decode(expected) == message)
    }

    @Test("Data message with a timestamped double")
    func timestampedDouble() throws {
        let time = Timestamp(timeIntervalSince1970: 1700000000.125)
        let message = Message.value(.double(1.5), for: ["a"], at: time)
        let expected = hex("""
            12 01 61
            42 14
               42 12
                  09 00 00 08 40 FC 54 D9 41
                  19 00 00 00 00 00 00 F8 3F
            """)
        #expect(try encoding.encode(message) == expected)
        let decoded = try encoding.decode(expected)
        #expect(decoded == message)
        // The timestamp belongs to the sample, not to the message
        #expect(decoded.time == nil)
    }

    @Test("Data message with two children")
    func twoChildren() throws {
        let tree = SampleTree(children: [
            "a": SampleTree(value: .integer(1)),
            "b": SampleTree(value: .null),
        ])
        let message = Message.tree(tree, for: [])
        let expected = hex("""
            42 16
               4A 09 0A 01 61 12 04 42 02 10 02
               4A 09 0A 01 62 12 04 42 02 48 00
            """)
        #expect(try encoding.encode(message) == expected)
        #expect(try encoding.decode(expected) == message)
    }

    @Test("Request message")
    func request() throws {
        let message = Message.request(["sensor"], depth: 2, id: 7)
        let expected = hex("08 01 12 06 73 65 6E 73 6F 72 30 02 38 07")
        #expect(try encoding.encode(message) == expected)
        #expect(try encoding.decode(expected) == message)
    }

    @Test("Subscription to all data")
    func subscribeAll() throws {
        let message = Message.include([])
        #expect(try encoding.encode(message) == hex("08 03"))
        #expect(try encoding.decode(hex("08 03")) == message)
    }

    // MARK: Round trips

    @Test("All message types and fields survive a round trip", arguments: MessageType.allCases)
    func roundTrip(type: MessageType) throws {
        let time = Timestamp(roundingSecondsSince1970: 1_700_000_123.456789)
        let tree = SampleTree(
            samples: [
                Sample(value: .integer(-5), timestamp: time),
                Sample(value: .string("ä"), timestamp: nil),
            ],
            children: [
                "": SampleTree(value: .data(Data([0, 1, 2]))),
                "x": SampleTree(value: .list([.null, .double(-0.5), .path(["p", "q"]), .map(["k": .list([])])])),
            ])
        let message = Message(type: type, path: ["a", "", "b"], time: time, data: type == .data ? tree : .empty,
                              count: 0, depth: 0, end: time.addingTimeInterval(1), id: -1)
        let decoded = try encoding.decode(try encoding.encode(message))
        #expect(decoded == message)
        #expect(decoded.count == 0)
        #expect(decoded.depth == 0)
    }

    @Test("Absent optional fields are decoded as nil")
    func absentFields() throws {
        let decoded = try encoding.decode(Data())
        #expect(decoded.type == .data)
        #expect(decoded.path.isEmpty)
        #expect(decoded.time == nil && decoded.end == nil)
        #expect(decoded.count == nil && decoded.depth == nil && decoded.id == nil)
        #expect(decoded.data.isEqual(to: .empty))
    }

    @Test("Negative ids use 10 bytes")
    func negativeId() throws {
        let data = try encoding.encode(.include([]).with(id: -1))
        #expect(data == hex("08 03 38 FF FF FF FF FF FF FF FF FF 01"))
        #expect(try encoding.decode(data).id == -1)
    }

    @Test("Negative counts and depths are encoded as zero")
    func negativeCount() throws {
        let decoded = try encoding.decode(try encoding.encode(.request([], limit: -3, depth: -1)))
        #expect(decoded.count == 0)
        #expect(decoded.depth == 0)
    }

    @Test("Large counts are clamped")
    func largeCount() throws {
        // count: UInt64.max
        let decoded = try encoding.decode(hex("08 01 28 FF FF FF FF FF FF FF FF FF 01"))
        #expect(decoded.count == Int.max)
    }

    @Test("Children are encoded in a deterministic order")
    func deterministic() throws {
        let children = Dictionary(uniqueKeysWithValues: (0..<50).map { ("child\($0)", SampleTree(value: .integer($0))) })
        let message = Message.tree(SampleTree(children: children), for: [])
        let reference = try encoding.encode(message)
        for _ in 0..<10 {
            let copy = Message.tree(SampleTree(children: Dictionary(uniqueKeysWithValues: children.shuffled())), for: [])
            #expect(try encoding.encode(copy) == reference)
        }
    }

    // MARK: Decoding rules

    @Test("Unknown message types are rejected")
    func unknownType() {
        #expect(throws: DecodingError.self) { try encoding.decode(hex("08 06")) }
    }

    @Test("Samples without a known value are rejected")
    func sampleWithoutValue() {
        // Sample with only a timestamp
        #expect(throws: DecodingError.self) { try encoding.decode(hex("42 0B 42 09 09 00 00 00 00 00 00 F0 3F")) }
        // Sample with an unknown oneof field (10)
        #expect(throws: DecodingError.self) { try encoding.decode(hex("42 04 42 02 50 01")) }
    }

    @Test("Unknown fields are ignored")
    func unknownFields() throws {
        // Unknown fields of all wire types at the message, tree and sample level, including a group
        let data = hex("""
            78 05                                   // field 15, varint
            81 01 00 00 00 00 00 00 00 00           // field 16, fixed64
            8D 01 00 00 00 00                       // field 17, fixed32
            93 01 08 01 94 01                       // field 18, group containing a varint
            42 0B                                   // data
               52 01 FF                             //   field 10, unknown
               42 06 10 54 6A 02 00 00              //   sample: integer 42, field 13 unknown
            """)
        #expect(try encoding.decode(data) == .value(.integer(42), for: []))
    }

    @Test("Fields with a wrong wire type are ignored")
    func wrongWireType() throws {
        // depth as fixed64, id as length-delimited
        let decoded = try encoding.decode(hex("08 01 31 00 00 00 00 00 00 00 00 3A 00"))
        #expect(decoded.depth == nil)
        #expect(decoded.id == nil)
    }

    @Test("The last occurrence of a field is used")
    func duplicateFields() throws {
        let decoded = try encoding.decode(hex("08 03 08 01 30 01 30 05"))
        #expect(decoded.type == .request)
        #expect(decoded.depth == 5)
        // Two fields of the same oneof: integer 1, then string "x"
        let message = try encoding.decode(hex("42 07 42 05 10 02 22 01 78"))
        #expect(message.data.samples.map(\.value) == [.string("x")])
    }

    @Test("Duplicate child names use the last child")
    func duplicateChildren() throws {
        let decoded = try encoding.decode(hex("""
            42 16
               4A 09 0A 01 61 12 04 42 02 10 02
               4A 09 0A 01 61 12 04 42 02 10 04
            """))
        #expect(decoded.data.children.count == 1)
        #expect(decoded.data.children["a"]?.samples.map(\.value) == [.integer(2)])
    }

    @Test("Canonically equivalent child names are duplicates")
    func equivalentNames() throws {
        // "é" as precomposed (C3 A9) and decomposed (65 CC 81)
        let decoded = try encoding.decode(hex("""
            42 19
               4A 0A 0A 02 C3 A9 12 04 42 02 10 02
               4A 0B 0A 03 65 CC 81 12 04 42 02 10 04
            """))
        #expect(decoded.data.children.count == 1)
        #expect(decoded.data.children["\u{E9}"]?.samples.map(\.value) == [.integer(2)])
    }

    @Test("Repeated data fields are merged")
    func mergedData() throws {
        let decoded = try encoding.decode(hex("42 04 42 02 10 02  42 04 42 02 10 04"))
        #expect(decoded.data.samples.map(\.value) == [.integer(1), .integer(2)])
    }

    @Test("The data field is ignored in other messages")
    func ignoredData() throws {
        // A request with invalid data (a sample without value)
        let decoded = try encoding.decode(hex("08 01 42 02 42 00"))
        #expect(decoded.type == .request)
        #expect(decoded.data.isEqual(to: .empty))
    }

    @Test("Non-finite timestamps are rejected")
    func nonFiniteTimestamps() {
        #expect(throws: EncodingError.self) {
            try encoding.encode(.request([], from: Timestamp(timeIntervalSince1970: .infinity)))
        }
        #expect(throws: EncodingError.self) {
            try encoding.encode(.value(.null, for: [], at: Timestamp(timeIntervalSince1970: .nan)))
        }
        // start_time: NaN
        #expect(throws: DecodingError.self) { try encoding.decode(hex("19 00 00 00 00 00 00 F8 7F")) }
        // sample time: infinity
        #expect(throws: DecodingError.self) { try encoding.decode(hex("42 0D 42 0B 09 00 00 00 00 00 00 F0 7F 48 00")) }
    }

    @Test("Invalid UTF-8 is rejected")
    func invalidUTF8() {
        #expect(throws: DecodingError.self) { try encoding.decode(hex("12 01 FF")) }
        // Encoded surrogate
        #expect(throws: DecodingError.self) { try encoding.decode(hex("12 03 ED A0 80")) }
    }

    @Test("Malformed data is rejected")
    func malformed() {
        // Truncated length
        #expect(throws: DecodingError.self) { try encoding.decode(hex("12 05 61")) }
        // Truncated varint
        #expect(throws: DecodingError.self) { try encoding.decode(hex("30 80")) }
        // Varint with 11 bytes
        #expect(throws: DecodingError.self) { try encoding.decode(hex("30 80 80 80 80 80 80 80 80 80 80 01")) }
        // Field number 0
        #expect(throws: DecodingError.self) { try encoding.decode(hex("00 00")) }
        // Invalid wire type 6
        #expect(throws: DecodingError.self) { try encoding.decode(hex("0E")) }
        // Unterminated and unmatched groups
        #expect(throws: DecodingError.self) { try encoding.decode(hex("93 01 08 01")) }
        #expect(throws: DecodingError.self) { try encoding.decode(hex("93 01 9C 01")) }
        #expect(throws: DecodingError.self) { try encoding.decode(hex("94 01")) }
    }

    @Test("Deeply nested trees are limited")
    func nesting() throws {
        func nested(_ levels: Int) -> SampleTree {
            var tree = SampleTree(value: .null)
            for _ in 1..<levels {
                tree = SampleTree(children: ["a": tree])
            }
            return tree
        }
        let allowed = Message.tree(nested(ProtobufReader.maximumDepth), for: [])
        #expect(try encoding.decode(try encoding.encode(allowed)) == allowed)
        let exceeding = Message.tree(nested(ProtobufReader.maximumDepth + 1), for: [])
        #expect(throws: DecodingError.self) { try encoding.decode(try encoding.encode(exceeding)) }
    }
}

@Suite("Protobuf value encoding")
struct ProtobufValueEncodingTests {

    static let examples: [(Value, String, String)] = [
        (.null, "48 00", ""),
        (.integer(5), "10 0A", "0A"),
        (.double(1.5), "19 00 00 00 00 00 00 F8 3F", "00 00 00 00 00 00 F8 3F"),
        (.string("x"), "22 01 78", "78"),
        (.data(Data([1, 2, 3])), "2A 03 01 02 03", "01 02 03"),
        (.path(["a", "b"]), "32 06 0A 01 61 0A 01 62", "0A 01 61 0A 01 62"),
        (.list([.integer(1), .string("x")]), "3A 09 0A 02 10 02 0A 03 22 01 78", "0A 02 10 02 0A 03 22 01 78"),
        (.map(["a": .integer(1)]), "42 09 0A 07 0A 01 61 12 02 10 02", "0A 07 0A 01 61 12 02 10 02"),
    ]

    @Test("Specification examples", arguments: examples)
    func specificationExamples(value: Value, tagged: String, content: String) throws {
        #expect(try valueEncoding.encode(value) == hex(tagged))
        #expect(try valueEncoding.decode(hex(tagged)) == value)
        #expect(try valueEncoding.encodeContent(of: value) == hex(content))
        #expect(try valueEncoding.decodeContent(hex(content), as: value.type) == value)
    }

    @Test("Integer extremes survive a round trip", arguments: [Int.min, -1, 0, 1, Int.max])
    func integers(value: Int) throws {
        #expect(try valueEncoding.decode(try valueEncoding.encode(.integer(value))) == .integer(value))
        #expect(try valueEncoding.decodeContent(try valueEncoding.encodeContent(of: .integer(value)), as: .integer) == .integer(value))
    }

    @Test("Special doubles survive a round trip")
    func doubles() throws {
        for double in [Double.nan, .infinity, -.infinity, -0.0, .leastNonzeroMagnitude] {
            let decoded = try valueEncoding.decode(try valueEncoding.encode(.double(double)))
            #expect(decoded.doubleValue?.bitPattern == double.bitPattern)
        }
    }

    @Test("Empty values are transmitted")
    func emptyValues() throws {
        #expect(try valueEncoding.encode(.integer(0)) == hex("10 00"))
        #expect(try valueEncoding.encode(.string("")) == hex("22 00"))
        #expect(try valueEncoding.encode(.list([])) == hex("3A 00"))
        #expect(try valueEncoding.decode(hex("3A 00")) == .list([]))
    }

    @Test("Tagged values must contain exactly one field")
    func taggedStrict() {
        #expect(throws: DecodingError.self) { try valueEncoding.decode(Data()) }
        #expect(throws: DecodingError.self) { try valueEncoding.decode(hex("10 0A 10 0A")) }
        #expect(throws: DecodingError.self) { try valueEncoding.decode(hex("10 0A 78 00")) }
        #expect(throws: DecodingError.self) { try valueEncoding.decode(hex("50 00")) }
    }

    @Test("Nested values without a known type are rejected")
    func nestedUnknown() {
        // List with an empty element
        #expect(throws: DecodingError.self) { try valueEncoding.decode(hex("3A 02 0A 00")) }
        // Map entry without value
        #expect(throws: DecodingError.self) { try valueEncoding.decode(hex("42 05 0A 03 0A 01 61")) }
    }

    @Test("Content must use all data")
    func contentLength() {
        #expect(throws: DecodingError.self) { try valueEncoding.decodeContent(hex("00"), as: .null) }
        #expect(throws: DecodingError.self) { try valueEncoding.decodeContent(hex("0A 00"), as: .integer) }
        #expect(throws: DecodingError.self) { try valueEncoding.decodeContent(hex("00 00 00 00 00 00 F8 3F 00"), as: .double) }
        #expect(throws: DecodingError.self) { try valueEncoding.decodeContent(hex("00 00 00"), as: .double) }
    }

    @Test("Deeply nested lists are limited")
    func nesting() throws {
        func nested(_ levels: Int) -> Value {
            (0..<levels).reduce(Value.null) { value, _ in .list([value]) }
        }
        let allowed = nested(ProtobufReader.maximumDepth)
        #expect(try valueEncoding.decode(try valueEncoding.encode(allowed)) == allowed)
        let exceeding = nested(ProtobufReader.maximumDepth + 1)
        #expect(throws: DecodingError.self) { try valueEncoding.decode(try valueEncoding.encode(exceeding)) }
    }
}

private extension Message {

    func with(id: Int) -> Message {
        Message(type: type, path: path, time: time, data: data, count: count, depth: depth, end: end, id: id)
    }
}
