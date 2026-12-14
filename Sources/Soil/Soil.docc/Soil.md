# ``Soil``

Build modular, network-transparent components that exchange timestamped values over hierarchical paths.

## Overview

SOIL (States/Outputs/Inputs/Logic) is a component model for building modular data systems.
Components exchange *timestamped values* over *hierarchical paths*, whether in-process or across a network.

This library provides the definitions, protocols and commonly used functions to build SOIL components:

- **Primitives**: values, paths, samples, timestamps and sample trees
- **Storage** interface definitions and an in-memory database
- **Components** to track subscriptions (both from external components and code)
- **Request tracking** and timeout handling for network calls
- **Access control** interfaces
- **Transport layer** definitions and encoding interfaces
- **Connection adapters** to expose local components over connections, and to use remote
  components as if they were local

The simplest building block is an in-memory storage:

```swift
import Soil

let storage = InMemoryStorage()

// Receive a value without being asked for it, and wait until it is stored
await storage.accept(.integer(123), for: ["my", "value"], at: .current()).wait()

// Read the current value of a path
let current = await storage.currentValue(for: ["my", "value"])
// current == .integer(123)
```

For more information about the concepts, see the [SOIL documentation repository](https://github.com/DLR-RB/soil-documentation).

## Topics

### Essentials

- <doc:ExecutionOrder>
- <doc:WorkingWithSwiftTypes>
- <doc:StoringTrees>
- <doc:ConnectingComponents>

### Primitives

- ``Value``
- ``ValueType``
- ``Path``
- ``PathComponent``
- ``Timestamp``
- ``Sample``
- ``SampleTree``

### Component Protocols

- ``Receiver``
- ``Provider``
- ``Storage``
- ``SynchronousStorage``
- ``Distributor``
- ``Observable``
- ``ObservableStorage``

### Storages

- ``InMemoryStorage``
- ``InMemorySynchronousStorage``
- ``ObservingStorage``
- ``SharedObservingStorage``

### Subscriptions

- ``PathRules``

### Nodes

- ``StorageNode``
- ``AnyStorageNode``
- ``ValueStorageNode``
- ``TreeStorageNode``
- ``ReceiverNode``

### Swift Type Conversion

- ``ValueConvertible``
- ``SampleTreeConvertible``
- ``ValueEncoder``
- ``ValueDecoder``

### Value Encodings

- ``ValueEncoding``
- ``BinaryValueEncoding``
- ``JSONValueEncoding``
- ``CompactJSONValueEncoding``
- ``ProtobufValueEncoding``

### Requests

- ``Request``
- ``AsyncRequest``
- ``CompletedRequest``

### Messages

- ``Message``
- ``MessageType``
- ``MessageEncoding``
- ``BinaryMessageEncoding``
- ``JsonMessageEncoding``
- ``CompactJsonMessageEncoding``
- ``ProtobufMessageEncoding``

### Transport

- ``Connection``
- ``DataConnection``
- ``StreamConnection``
- ``StreamReceiver``
- ``StreamDistributor``
- ``FrameConnection``
- ``FrameReceiver``
- ``FrameDistributor``
- ``MessageConnection``
- ``MessageReceiver``
- ``MessageDistributor``
- ``DecodedConnection``
- ``DecodedStream``

### Framing

- ``StreamFraming``
- ``SyncByteLengthFraming``
- ``ByteRingBuffer``

### Hosting Local Components

- ``HostedStorage``
- ``HostedObservable``
- ``HostedObservableStorage``

### Using Remote Components

- ``RemoteStorage``
- ``RemoteObservable``
- ``RemoteObservableStorage``
- ``RemoteConnection``
- ``RemoteTransmitter``
- ``DataMessageSplitter``

### Logging

- ``Logger``
- ``LogLevel``
- ``SimpleLogger``
- ``HierarchicalLogger``
- ``NoLogger``

### Debugging

- ``PrintReceiver``
- ``PrintingMessageConnection``
- ``PathFormatter``
- ``SeparatedPathFormatter``
