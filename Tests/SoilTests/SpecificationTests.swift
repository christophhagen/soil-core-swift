import Testing
import Foundation
@testable import Soil

@Suite("Specification rules")
struct SpecificationTests {

    private static let encodings: [any MessageEncoding] = [JsonMessageEncoding(), CompactJsonMessageEncoding(), BinaryMessageEncoding(), ProtobufMessageEncoding()]

    @Test("Timestamps of the component survive an encoding round trip")
    func timestampRoundTrip() throws {
        for _ in 0..<1000 {
            let time = Timestamp.current().addingTimeInterval(Double.random(in: -1e9...1e9))
            // Timestamps of the component are created with the rounding initializer
            let timestamp = Timestamp(roundingSecondsSince1970: time.timeIntervalSince1970)
            let message = Message.request([], from: timestamp, to: timestamp)
            for encoding in Self.encodings {
                let decoded = try encoding.decode(encoding.encode(message))
                #expect(decoded.time == timestamp)
                #expect(decoded.end == timestamp)
            }
        }
    }

    @Test("A sample with an existing timestamp replaces the existing sample")
    func uniqueTimestamps() async {
        let storage = InMemoryStorage()
        let time = Timestamp(timeIntervalSince1970: 10)
        await storage.accept(.integer(1), for: ["a"], at: time).wait()
        await storage.accept(.integer(0), for: ["a"], at: time.addingTimeInterval(-1)).wait()
        await storage.accept(.integer(2), for: ["a"], at: time).wait()
        // Several samples with the same timestamp in one message: the last one wins
        let tree = SampleTree(samples: [
            Sample(value: .integer(3), timestamp: time.addingTimeInterval(-1)),
            Sample(value: .integer(4), timestamp: time.addingTimeInterval(-1)),
        ])
        await storage.accept(tree, for: ["a"]).wait()
        let samples = await storage.samples(for: ["a"])
        #expect(samples.map(\.value) == [.integer(2), .integer(4)])
    }

    @Test("History without start and end is sorted newest first")
    func defaultOrder() async {
        let storage = InMemoryStorage()
        for index in 1...3 {
            await storage.accept(.integer(index), for: ["a"], at: Timestamp(timeIntervalSince1970: Double(index))).wait()
        }
        #expect(await storage.samples(for: ["a"]).map(\.value) == [.integer(3), .integer(2), .integer(1)])
        #expect(await storage.samples(for: ["a"], limit: 1).map(\.value) == [.integer(3)])
        #expect(await storage.currentValue(for: ["a"]) == .integer(3))
        // Equal start and end select no samples
        let time = Timestamp(timeIntervalSince1970: 2)
        #expect(await storage.samples(for: ["a"], from: time, to: time).isEmpty)
    }

    @Test("JSON values must match their type")
    func jsonNullType() throws {
        #expect(throws: (any Error).self) {
            try JsonMessageEncoding().decode(Data(#"{"type": "null", "value": 1}"#.utf8))
        }
        let message = try JsonMessageEncoding().decode(Data(#"{"type": "null", "value": null}"#.utf8))
        #expect(message.data.samples.map(\.value) == [.null])
    }

    @Test("The JSON value is the first sample of a node")
    func jsonValueIsFirstSample() throws {
        let message = try JsonMessageEncoding().decode(Data(#"{"value": 1, "time": 5, "samples": [{"value": 2, "time": 5}]}"#.utf8))
        // Both samples have the same timestamp, and the entry of `samples` follows the `value`
        #expect(message.data.samples.map(\.value).last == .double(2))
    }

    /// Wait until the connection has sent a number of messages
    private func messages(of connection: RecordingMessageConnection, count: Int) async throws -> [Message] {
        for _ in 0..<100 {
            let messages = await connection.sentMessages
            if messages.count >= count {
                return messages
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        return await connection.sentMessages
    }

    @Test("Requests without data receive a single empty message, also without id")
    func emptyResponse() async throws {
        let connection = RecordingMessageConnection()
        let hosted = await HostedStorage(hosting: InMemoryStorage(), through: connection)
        await connection.receive(.request(["a"]))
        let messages = try await messages(of: connection, count: 1)
        try #require(messages.count == 1)
        #expect(messages[0].type == .data)
        #expect(messages[0].path == ["a"])
        #expect(messages[0].id == nil)
        #expect(messages[0].count == 1)
        #expect(messages[0].data.isEmpty)
        _ = hosted
    }

    @Test("Responses with several messages always contain the count")
    func responseCount() async throws {
        let connection = RecordingMessageConnection()
        let storage = InMemoryStorage()
        await storage.accept(.integer(1), for: ["a", "b"]).wait()
        await storage.accept(.integer(2), for: ["a", "c"]).wait()
        let hosted = await HostedStorage(hosting: storage, through: connection)
        await connection.receive(.request(["a"]))
        let messages = try await messages(of: connection, count: 2)
        #expect(messages.count == 2)
        #expect(messages.allSatisfy { $0.count == 2 && $0.id == nil })
        _ = hosted
    }

    @Test("A request with a count of zero returns the nodes without samples")
    func structureRequest() async throws {
        let connection = RecordingMessageConnection()
        let storage = InMemoryStorage()
        await storage.accept(.integer(1), for: ["a", "b"]).wait()
        await storage.accept(.integer(2), for: ["a", "c", "d"]).wait()
        let hosted = await HostedStorage(hosting: storage, through: connection)
        await connection.receive(.request(["a"], limit: 0, id: 3))
        let messages = try await messages(of: connection, count: 1)
        try #require(messages.count == 1)
        #expect(messages[0].id == 3)
        #expect(messages[0].count == 1)
        #expect(messages[0].data.numberOfNodesWithSamples == 0)
        #expect(Set(messages[0].data.children.keys) == ["b", "c"])
        #expect(messages[0].data.children["c"]?.children["d"] != nil)
        _ = hosted
    }

    @Test("Requesters drop samples that were not requested")
    func responseFiltering() async throws {
        let connection = RecordingMessageConnection()
        let remote = await RemoteStorage(connection: connection, requestTimeout: 5)
        let start = Timestamp(timeIntervalSince1970: 10)
        let task = Task {
            await remote.tree(for: ["a"], from: start, to: nil, depth: 0, limitPerNode: nil)
        }
        let request = try #require(try await messages(of: connection, count: 1).first)
        let response = SampleTree(
            samples: [
                Sample(value: .integer(1), timestamp: start),
                Sample(value: .integer(2), timestamp: start.addingTimeInterval(1)),
            ],
            children: ["b": SampleTree(samples: [Sample(value: .integer(3), timestamp: start.addingTimeInterval(1))])])
        await connection.receive(.tree(response, for: ["a"], inResponseTo: request.id, totalMessages: 1))
        let tree = await task.value
        // The start is exclusive, and the child is beyond the requested depth
        #expect(tree.samples.map(\.value) == [.integer(2)])
        #expect(tree.children.isEmpty)
    }

    /// Create a storage with the integer samples 1 to 5 at the times 1 to 5 at the path `a`
    private func storageWithFiveSamples() async -> InMemoryStorage {
        let storage = InMemoryStorage()
        let samples = (1...5).map { Sample(value: .integer($0), timestamp: Timestamp(timeIntervalSince1970: Double($0))) }
        await storage.accept(SampleTree(samples: samples), for: ["a"]).wait()
        return storage
    }

    private func remainingValues(in storage: InMemoryStorage) async -> [Int] {
        await storage.samples(for: ["a"]).compactMap { $0.value(as: Int.self) }.sorted()
    }

    @Test("Deletions with a count remove the first samples in request order", arguments: [
        // Without interval: newest first
        (nil, nil, 1, [1, 2, 3, 4]),
        (nil, nil, 2, [1, 2, 3]),
        // Start only: ascending, after start
        (2.0, nil, 1, [1, 2, 4, 5]),
        // End only: descending, up to end
        (nil, 4.0, 2, [1, 2, 5]),
        // Interval: ascending
        (1.0, 4.0, 2, [1, 4, 5]),
        // Reversed interval: descending, `end <= t < start`
        (4.0, 1.0, 2, [1, 4, 5]),
        // Equal bounds: no samples
        (3.0, 3.0, 1, [1, 2, 3, 4, 5]),
        // A count of zero deletes nothing
        (nil, nil, 0, [1, 2, 3, 4, 5]),
        // Negative counts are treated as zero
        (nil, nil, -1, [1, 2, 3, 4, 5]),
    ] as [(Double?, Double?, Int, [Int])])
    func limitedDeletion(start: Double?, end: Double?, limit: Int, remaining: [Int]) async {
        let storage = await storageWithFiveSamples()
        await storage.delete(
            path: ["a"],
            from: start.map(Timestamp.init(timeIntervalSince1970:)),
            to: end.map(Timestamp.init(timeIntervalSince1970:)),
            depth: nil,
            limitPerNode: limit).wait()
        #expect(await remainingValues(in: storage) == remaining)
    }

    @Test("The deletion count applies to each node")
    func limitedDeletionPerNode() async {
        let storage = InMemoryStorage()
        for index in 1...3 {
            let time = Timestamp(timeIntervalSince1970: Double(index))
            await storage.accept(.integer(index), for: ["a"], at: time).wait()
            await storage.accept(.integer(index), for: ["a", "b"], at: time).wait()
        }
        await storage.delete(path: ["a"], from: nil, to: nil, depth: nil, limitPerNode: 1).wait()
        #expect(await storage.samples(for: ["a"]).map(\.value) == [.integer(2), .integer(1)])
        #expect(await storage.samples(for: ["a", "b"]).map(\.value) == [.integer(2), .integer(1)])
    }

    @Test("The deletion count is transmitted in deletion messages")
    func deletionMessages() async throws {
        let message = Message.delete(["a"], from: Timestamp(timeIntervalSince1970: 1), depth: 2, limit: 3)
        for encoding in Self.encodings {
            let decoded = try encoding.decode(encoding.encode(message))
            #expect(decoded.type == .deletionRequest)
            #expect(decoded.count == 3)
            #expect(decoded.id == nil)
        }

        // The remote storage sends the count
        let connection = RecordingMessageConnection()
        let remote = await RemoteStorage(connection: connection)
        await remote.delete(path: ["a"], from: nil, to: nil, depth: nil, limitPerNode: 2).wait()
        let sent = try #require(await connection.sentMessages.first)
        #expect(sent.type == .deletionRequest)
        #expect(sent.count == 2)

        // The hosted storage applies the count, and doesn't respond
        let storage = await storageWithFiveSamples()
        let hostConnection = RecordingMessageConnection()
        let hosted = await HostedStorage(hosting: storage, through: hostConnection)
        await hostConnection.receive(.delete(["a"], limit: 2))
        #expect(await remainingValues(in: storage) == [1, 2, 3])
        #expect(await hostConnection.sentMessages.isEmpty)
        _ = hosted
    }
}
