
/**
 Connect to an observable component via a transport layer.
 */
public actor RemoteObservable {

    /// The connection to the remote component via the underlying transport layer
    public let connection: any MessageConnection

    /// The subscription tree with the inclusion and exclusion rules
    private(set) var subscriptions: PathRules

    /// The receiver of the subscription updates
    private var receiver: (any Receiver)?

    /**
     Create an interface to work with a remote observable component.
     - Parameter connection: The connection to the component
     */
    public init(connection: any MessageConnection) async {
        await self.init(connection: connection, receivingFromConnection: true)
    }

    /**
     Create an interface to work with a remote observable component.
     - Parameter connection: The connection to the component
     - Parameter receivingFromConnection: Set to `false` if the messages of the connection are delivered by another receiver.
       This prevents intermediate receivers being set on the connection,
       which would receive messages held by the connection (e.g. for ``RemoteObservableStorage``).
     */
    init(connection: any MessageConnection, receivingFromConnection: Bool) async {
        self.connection = connection
        self.subscriptions = .init()

        // Register to receive messages from the component
        if receivingFromConnection {
            await connection.setReceiver(self).wait()
        }
    }

    // MARK: Transport layer interaction

    /**
     Process a data message, by checking which request it matches
     - Parameter message: The received data message
     */
    private func didReceive(data message: Message) {
        // Note: We know that the message is a data message
        guard let receiver else {
            return
        }

        // Reduce the received tree according to the subscription rules
        guard let reduced = subscriptions.reduce(message.data, at: message.path) else {
            return
        }
        // Note: We don't wait for subscription receiver requests
        receiver.accept(reduced, for: message.path)
    }

    /**
     Send a message to the component.
     - Parameter message: The message to send.
     - Note: If no message callback is available, then the message is discarded.
     - Returns: The request to send the message
     */
    @discardableResult
    private func send(_ message: Message) -> any Request {
        connection.send(message: message)
    }
}

// MARK: Message receiver

extension RemoteObservable: MessageReceiver {

    /**
     Callback to receive messages from the remote component.
     - Parameter message: The message received over the connection
     - Note: This function is called automatically by the connection, and should not be called manually.
     */
    @discardableResult
    public nonisolated func accept(message: Message) -> any Request {
        switch message.type {
        case .data:
            return AsyncRequest {
                await self.didReceive(data: message)
            }
        case .request:
            break
        case .deletionRequest:
            break
        case .subscriptionInclusion, .subscriptionDeletion, .subscriptionExclusion:
            break
        }
        return CompletedRequest()
    }
}

// MARK: Distributor

extension RemoteObservable: Distributor {

    /**
     Set the receiver for subscription data
     - Parameter receiver: The receiver of data matching the subscription rules
     */
    @discardableResult
    public nonisolated func setReceiver(_ receiver: (any Receiver)?) -> any Request {
        AsyncRequest {
            await self.set(receiver: receiver)
        }
    }

    private func set(receiver: (any Receiver)?) {
        self.receiver = receiver
    }

    /**
     Get the receiver for matching data.
     - Returns: The receiver, if set
     */
    public func getReceiver() -> (any Receiver)? {
        receiver
    }
}

// MARK: Observable

extension RemoteObservable: Observable {

    /**
     Include a path in the subscription.

     The internal subscription state is updated, and a request to include the path is sent to the remote.
     - Parameter path: The path to include
     - Parameter depth: The depth of the inclusion (`nil` indicates the full sub-tree)
     - Returns: The request to send the message to the component.
     */
    public nonisolated func include(_ path: Path, depth: Int?) -> any Request {
        AsyncRequest {
            await self.includeSynchronized(path, depth: depth)
        }
    }

    private func includeSynchronized(_ path: Path, depth: Int?) async {
        // Track the state of the subscription internally,
        // to ensure that updates are properly matched
        subscriptions.include(path, depth: depth)

        await connection.send(message: .include(path, depth: depth)).wait()
    }

    /**
     Exclude a path from the subscription.

     The internal subscription state is updated, and a request to exclude the path is sent to the remote.
     - Parameter path: The path to exclude
     - Parameter depth: The depth of the exclusion (`nil` indicates the full sub-tree)
     - Returns: The request to send the message to the component.
     */
    public nonisolated func exclude(_ path: Path, depth: Int?) -> any Request {
        AsyncRequest {
            await self.excludeSynchronized(path, depth: depth)
        }
    }

    private func excludeSynchronized(_ path: Path, depth: Int?) async {
        // Track the state of the subscription internally,
        // to ensure that updates are properly matched
        subscriptions.exclude(path, depth: depth)

        await connection.send(message: .exclude(path, depth: depth)).wait()
    }

    /**
     Delete the subscription rules of a path.

     The internal subscription state is updated, and a request to delete the rules is sent to the remote.
     - Parameter path: The path for which to delete subscription rules
     - Parameter depth: The depth of the rules to delete (`nil` indicates the full sub-tree)
     - Returns: The request to send the message to the component.
     */
    public nonisolated func deleteRules(at path: Path, depth: Int?) -> any Request {
        AsyncRequest {
            await self.deleteRulesSynchronized(path: path, depth: depth)
        }
    }

    private func deleteRulesSynchronized(path: Path, depth: Int?) async {
        // Track the state of the subscription internally,
        // to ensure that updates are properly matched
        subscriptions.deleteRules(at: path, depth: depth)

        await connection.send(message: .deleteRules(at: path, depth: depth)).wait()
    }


    /**
     Check if a particular path is covered by the current subscription rules.
     - Parameter path: The path to check against the subscription rules
     - Returns: `true`, if the path matches
     */
    public func isSubscribed(to path: Path) -> Bool {
        subscriptions.isIncluded(path)
    }

    /**
     Use the subscription rules to remove all excluded parts of a tree.
     - Parameter tree: The original tree to strip
     - Parameter path: The path of the tree in relation to the subscription tree
     - Returns: The reduced tree, if any inclusion rules match, otherwise `null`
     */
    public func reduce(_ tree: SampleTree, at path: Path) -> SampleTree? {
        subscriptions.reduce(tree, at: path)
    }
}
