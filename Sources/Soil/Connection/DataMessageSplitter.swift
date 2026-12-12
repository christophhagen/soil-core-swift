import Foundation

/**
 The messages of a response to transmit, collected until all messages of the response are available.
 */
private final class MessageSequence {

    /// The id of the request to which the messages respond
    let request: Int

    /**
     The list of messages to send for this response.

     Each entry contains either a single sample, or no sample for a leaf node without samples,
     so that the structure of the tree is preserved (e.g. for responses to requests with `count = 0`).
     */
    private(set) var messages: [(path: Path, sample: Sample?)] = []

    // The number of messages received for transmission
    private(set) var received = 0

    // The total number of messages expected for this response
    private(set) var total = 0

    /// The task that handles the timeout of the response
    var timeout: Task<Void, Never>?

    /// Indicates that the (incomplete) response was already transmitted after a timeout.
    /// Further messages of the response are dropped.
    var isFlushed = false

    /**
     Create a sequence to collect the messages of a response.
     - Parameter request: The id of the request to which the messages respond
     */
    init(request: Int) {
        self.request = request
    }

    /**
     Update the expected message count from a response message.
     */
    private func update(count: Int?) {
        if let count, count > total {
            total = count
        }
    }

    private func didReceiveMessage() {
        received += 1
        // Ensure that the sequence is marked as complete,
        // if more messages are received than expected
        if received > total {
            total = received
        }
    }

    /**
     Add the contents of a response message
     */
    func add(message: Message) {
        update(count: message.count)
        if !isFlushed {
            add(tree: message.data, path: message.path)
        }
        didReceiveMessage()
    }

    /**
     Add all samples of a tree to the message list.

     Leaf nodes without samples are added as an entry without a sample,
     so that the node is still transmitted.
     Inner nodes without samples don't need an entry, since they are implied by the paths of their children.
     */
    private func add(tree: SampleTree, path: Path) {
        if tree.samples.isEmpty && tree.children.isEmpty {
            messages.append((path, nil))
            return
        }
        for sample in tree.samples {
            messages.append((path, sample))
        }
        for (name, child) in tree.children {
            add(tree: child, path: path + [name])
        }
    }

    /// Indicate if all messages of the response are available for transmission
    var isComplete: Bool {
        received == total
    }
}

/**
 A converter that wraps a connection that sends complex messages and converts them to simple value messages.

 Messages over arbitrary connections may contain multiple samples or additional child data.
 The splitter splits responses to requests into multiple smaller messages only containing a single value,
 to support message encodings that can't handle these fields.

 Only responses (data messages with an `id`) are split, since SOIL allows responders to split a response
 into an arbitrary number of messages, which the requester collects into a single tree.
 Other data messages are processed independently by the receiver, so they are forwarded unchanged.

 For responses already split into multiple messages, it waits until all are received,
 and then sets the new total count with the same request id for all simple messages.
 Nodes without samples and without children (e.g. in responses to requests with `count = 0`)
 are transmitted as messages without data, so that the structure of the tree is preserved.

 If a response is not complete within the response timeout, then the messages received so far are transmitted
 as a complete response (best effort). Further messages of the response are dropped.
 */
public actor DataMessageSplitter {

    /// The wrapped connection for which to split the outgoing messages
    private let connection: MessageConnection

    /// The original receiver of the incoming messages
    private weak var receiver: (any MessageReceiver)?

    /// The messages received before the first receiver was set
    private var pending: ReceiverBuffer<Message>

    /// The logger for internal errors
    private var log: Logger?

    /// The cached outgoing responses, indexed by the request id,
    /// so that the total number of messages can be calculated
    private var outgoingMessages: [Int : MessageSequence] = [:]

    /// In internal flag to only once create a log message if no receiver is present
    private var shouldWarnAboutMissingReceiver = true

    /// The number of seconds to wait for all messages of a response
    private let responseTimeout: TimeInterval

    /**
     Wrap a connection to transmit responses as simple value messages.
     - Parameter connection: The connection for which to split outgoing messages
     - Parameter logger: The logger for internal errors
     - Parameter pendingMessageLimit: The maximum number of incoming messages buffered until the first receiver is set.
     Further incoming messages are dropped. Set to `0` to disable buffering.
     - Parameter responseTimeout: The number of seconds to wait for all messages of a response.
     After the timeout, the messages received so far are transmitted, and later messages of the response are dropped.
     */
    public init(wrapping connection: MessageConnection, logger: Logger? = nil, pendingMessageLimit: Int = 100, responseTimeout: TimeInterval = 30.0) async {
        self.connection = connection
        self.log = logger
        self.responseTimeout = responseTimeout
        self.pending = ReceiverBuffer(limit: pendingMessageLimit)
        await connection.setReceiver(self).wait()
    }

    // MARK: Sending

    /**
     Internal async function to process incoming messages.
     The data messages are tracked if needed, the rest is directly forwarded to the receiver.
     */
    private func send(_ message: Message) async {
        // Intercept data messages, forward the rest
        switch message.type {
            case .data:
                await send(data: message)
            default:
                await connection.send(message: message).wait()
        }
    }

    /**
     Transmit a response split into several simple messages.

     Data messages without an `id` are not responses, and are forwarded unchanged.
     */
    private func send(data message: Message) async {
        guard let id = message.id else {
            await connection.send(message: message).wait()
            return
        }
        // Create a sequence to store the message,
        // until all other messages of the same response are present.
        // Waiting is needed to calculate the new total number of messages,
        // which will be different from the `count` previously in the messages
        let sequence = createOrGet(request: id)
        sequence.add(message: message)

        guard sequence.isComplete else {
            // Wait for remaining messages (or the timeout)
            return
        }
        remove(sequence: sequence)
        guard !sequence.isFlushed else {
            // Response was already sent after a timeout, the remaining messages are dropped
            return
        }
        await send(sequence: sequence)
    }

    /**
     Send a response after all messages of the original response have been received, or after a timeout.

     Each sample is sent in a separate message.
     Leaf nodes without samples are sent as messages without data,
     which also covers responses without any data (a single message with the requested path and no data).
     */
    private func send(sequence: MessageSequence) async {
        let id = sequence.request
        let count = sequence.messages.count
        for message in sequence.messages {
            let samples = message.sample.map { [$0] } ?? []
            let out = Message.samples(samples, for: message.path, inResponseTo: id, totalMessages: count)
            await connection.send(message: out).wait()
        }
    }

    /**
     Start the timeout for a response.
     - Parameter sequence: The sequence of the response
     */
    private func startTimeout(for sequence: MessageSequence) {
        let seconds = responseTimeout
        let request = sequence.request
        let identifier = ObjectIdentifier(sequence)
        sequence.timeout = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
            guard !Task.isCancelled, let self else {
                return
            }
            await self.reachedTimeout(forRequest: request, sequence: identifier)
        }
    }

    /**
     Handle the timeout of an incomplete response.

     On the first timeout, the messages received so far are sent as the response (best effort),
     and the sequence is kept to drop late messages of the response.
     On the second timeout, the sequence is removed.
     */
    private func reachedTimeout(forRequest request: Int, sequence identifier: ObjectIdentifier) async {
        // Ignore timeouts of responses that are no longer tracked
        guard let sequence = outgoingMessages[request], ObjectIdentifier(sequence) == identifier else {
            return
        }
        guard !sequence.isFlushed else {
            remove(sequence: sequence)
            return
        }
        log?.warning("Response to request \(sequence.request) incomplete after timeout (\(sequence.received) of \(sequence.total) messages), sending partial response")
        sequence.isFlushed = true
        startTimeout(for: sequence)
        await send(sequence: sequence)
    }

    /**
     Get or create the message sequence of a response.
     - Parameter request: The id of the request to which the response belongs
     */
    private func createOrGet(request: Int) -> MessageSequence {
        if let existing = outgoingMessages[request] {
            return existing
        }
        let sequence = MessageSequence(request: request)
        outgoingMessages[request] = sequence
        startTimeout(for: sequence)
        return sequence
    }

    /**
     Remove a tracked response from the cache after completion.
     */
    private func remove(sequence: MessageSequence) {
        sequence.timeout?.cancel()
        if outgoingMessages[sequence.request] === sequence {
            outgoingMessages[sequence.request] = nil
        }
    }

    /**
     Remove all incomplete responses due to connection closure.
     */
    private func removeAll() {
        for sequence in outgoingMessages.values {
            sequence.timeout?.cancel()
        }
        outgoingMessages.removeAll()
    }
}

// MARK: Message Connection

extension DataMessageSplitter: MessageConnection {

    /**
     Send a message to the wrapped connection.
     - Parameter message: The message to send
     - Returns: A request to await for completion of the request, which may not include transmission.
     - Note: The message may not be immediately forwarded, if it is part of a response with several messages.
             If a response consists of a complex tree, then it is separated into multiple value messages.
     */
    public nonisolated func send(message: Message) -> any Request {
        AsyncRequest {
            await self.send(message)
        }
    }
}

extension DataMessageSplitter: MessageDistributor {

    /**
     Set the receiver for messages coming in over this connection.

     Messages received before the first receiver is set are buffered (up to a limit),
     and delivered to the first receiver.
     - Parameter receiver: The receiver of incoming messages.
     - Returns: A request which completes once the receiver is set, and any buffered messages are delivered.
     */
    @discardableResult
    public nonisolated func setReceiver(_ receiver: (any MessageReceiver)?) -> any Request {
        AsyncRequest {
            await self.set(receiver: receiver)
        }
    }

    private func set(receiver: (any MessageReceiver)?) async {
        self.receiver = receiver
        guard receiver != nil, pending.beginDelivery() else {
            return
        }
        await deliverPendingMessages()
    }

    public func getReceiver() async -> (any MessageReceiver)? {
        receiver
    }
}

// MARK: Connection

extension DataMessageSplitter: Connection {

    /// Indicate if the connection is open and can receive and transmit data
    public func isOpen() async -> Bool {
        await connection.isOpen()
    }

    /**
     * Close the connection
     - Returns: A request to optionally wait for closure.
     */
    public nonisolated func close() -> any Request {
        connection.close()
    }

    /**
     * Execute a closure when the connection is closed
     * - Parameter block: The closure to execute
     */
    public func onClose(perform block: @escaping @Sendable () -> Void) async {
        await connection.onClose { [weak self] in
            if let self {
                Task {
                    await self.removeAll()
                }
            }
            block()
        }
    }
}

// MARK: Message Receiver

extension DataMessageSplitter: MessageReceiver {

    /**
     Process a message received over the connection.
     - Note: This message is called automatically by the connection, and should not be called manually.
     - Parameter message: The received message
     */
    @discardableResult
    public nonisolated func accept(message: Message) -> any Request {
        AsyncRequest {
            await self.didReceive(message: message)
        }
    }

    private func didReceive(message: Message) async {
        if pending.isBuffering {
            if !pending.append(message), pending.droppedCount == 1 {
                log?.warning("No receiver set and buffer full, dropping messages")
            }
            return
        }
        guard let receiver else {
            if shouldWarnAboutMissingReceiver {
                log?.warning("No receiver for message")
                shouldWarnAboutMissingReceiver = false
            }
            return
        }
        shouldWarnAboutMissingReceiver = true // Reset flag
        await receiver.accept(message: message).wait()
    }

    /**
     Deliver the messages received before the first receiver was set.

     Messages arriving during delivery are buffered as well, so that all messages are delivered in order.
     */
    private func deliverPendingMessages() async {
        if pending.droppedCount > 0 {
            log?.warning("Dropped \(pending.droppedCount) messages received before the receiver was set")
        }
        while let message = pending.next() {
            guard let receiver else {
                // Receiver was removed during delivery
                pending.discardAll()
                return
            }
            await receiver.accept(message: message).wait()
        }
    }
}
