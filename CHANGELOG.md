# CHANGELOG

## 1.0.3

- Adds the protobuf encoding (`ProtobufMessageEncoding` and `ProtobufValueEncoding`), implemented without dependencies on protobuf libraries
- Fixes multiple receivers being set on the connection of remote components
- Fixes `DataMessageSplitter` dropping nodes without samples from responses (e.g. for requests with `count = 0`)
- Adds a configurable response timeout to `DataMessageSplitter`, after which incomplete responses are sent
- Fixes responses to requests being forwarded to the subscription receiver of remote components
- Adds an idle timeout (`idleTimeout`, 1 second by default) to `RemoteStorage`, `RemoteObservableStorage` and `DataMessageSplitter`: Responses without a `count` are complete once no further messages arrive, instead of waiting for the full request timeout (or, in `DataMessageSplitter`, being sent after the first message)

## 1.0.2

- Fixes an issue with dropped messages when hosting components

## 1.0.1

- Fixes CI builds
- Ensures byte streams are processed in order
- Buffer data until receiver is set
- Restructure and extend tests

## 1.0.0

The first release of the SOIL core implementation in Swift.

### Soil

- Primitives: values, paths, samples, timestamps and sample trees
- Component protocols (`Receiver`, `Provider`, `Storage`, `SynchronousStorage`, `Distributor`, `Observable`, `ObservableStorage`)
- In-memory storages, and observable wrappers to track subscriptions with path rules
- Typed storage nodes, and conversion of Swift types with `ValueConvertible` and `SampleTreeConvertible`
- Value encodings (binary, JSON and compact JSON)
- Request tracking and timeout handling for network calls
- Layered transport: stream framing (`SyncByteLengthFraming`) and message encodings (binary, JSON and compact JSON)
- Connection adapters to host local components (`Hosted*`) and to use remote components as if they were local (`Remote*`)
- Logging and debugging utilities

### SoilFileStorage

- `FileStorage` to persist samples in a directory tree, with binary or text file formats, configurable directory naming, and segmented files

### Documentation

- DocC documentation for both modules, including guides on execution order, Swift types, trees, and connecting components

Supports macOS 13+, iOS 15+, tvOS 15+, watchOS 8+, Linux and Windows (Swift 6.2+).
