# Connecting Components

Expose local components over a connection, and use remote components as if they were local.

## Overview

The pattern below works with any transport that satisfies the ``StreamConnection``
or ``FrameConnection`` protocol — you supply the bytes, and this package handles the framing
and messaging on top.

The two building blocks are:

- `Hosted*` (e.g. ``HostedStorage``) wraps a local component so it can be used by a remote peer.
- `Remote*` (e.g. ``RemoteStorage``) wraps a remote connection and exposes it like a local component.

```swift
import Soil

let hostConnection: any StreamConnection = /* your socket */
let clientConnection: any StreamConnection = /* your socket */

// --- Host side: publish local data over the connection ---
let hostStorage = InMemoryStorage()
let host = await hostConnection.apply(framing: SyncByteLengthFraming(), encoding: JsonMessageEncoding())
let hosted = await HostedStorage(hosting: hostStorage, through: host)

// --- Client side: use the remote as if it were local ---
let client = await clientConnection.apply(framing: SyncByteLengthFraming(), encoding: JsonMessageEncoding())
let remoteStorage = await RemoteStorage(connection: client)

// Store data on the host side, then read it from the client side
let path: Path = ["a", "b"]
await hostStorage.accept(.integer(123), for: path, at: .current()).wait()
let sample = await remoteStorage.currentSample(for: path)
// sample?.value == .integer(123)
```

> Note: The concrete socket/websocket wiring that produces a ``StreamConnection`` is **not**
> bundled in this core package yet. Provide your own transport, or adapt an existing byte stream to that protocol.

### Subscriptions

For observable components (where a client subscribes to changes rather than polling), use
``HostedObservableStorage`` together with ``RemoteObservableStorage``:

```swift
// --- Host side ---
let hostStorage = ObservingStorage(wrapping: InMemoryStorage())
let hosted = await HostedObservableStorage(host: hostStorage, through: host)

// --- Client side ---
let remote = await RemoteObservableStorage(connection: client)

// Subscribe to a path; updates will be pushed to `localStorage`
let localStorage = InMemoryStorage()
await remote.setReceiver(localStorage).wait()
await remote.include(["a", "b"], depth: 0).wait()
```

### Framing and decoding

Transport is layered. A raw ``Connection`` carries bytes, which can be:

1. **Framed** with ``StreamConnection/apply(framing:logger:pendingMessageLimit:)`` to split a byte stream into frames
   (e.g. ``SyncByteLengthFraming``).
2. **Decoded** with ``FrameConnection/apply(encoding:logger:pendingMessageLimit:)`` to turn frames into ``Message`` values
   (e.g. ``JsonMessageEncoding``, ``CompactJsonMessageEncoding``, ``BinaryMessageEncoding`` or ``ProtobufMessageEncoding``).

``StreamConnection/apply(framing:encoding:logger:pendingMessageLimit:)`` combines both steps,
and ``DecodedConnection/init(wrapping:encoding:logger:pendingMessageLimit:)`` decodes an existing ``FrameConnection``.

Each layer registers with the layer below when it is created, while its own receiver is usually set afterwards.
Frames and messages arriving in between are buffered (up to `pendingMessageLimit`, 100 by default)
and delivered to the first receiver, so that no data is lost while the layers are connected.
Once a receiver was set, removing it (by setting `nil`) drops further data instead of buffering it.

Each layer keeps a strong reference to the layer it wraps, but only a weak reference to its receiver.
Keep a reference to the outermost component (e.g. ``RemoteObservableStorage``) for as long as the connection is used.
