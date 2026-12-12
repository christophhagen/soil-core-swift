import Testing
import Foundation
import Soil

@Suite("RemoteObservableStorage")
struct RemoteObservableStorageTests {

    @Test("Sets the receiver of the connection only once")
    func testSingleReceiverAssignment() async {
        let connection = HoldingMessageConnection()
        let remote = await RemoteObservableStorage(connection: connection)

        #expect(await connection.receiverAssignments == 1)
        #expect(await connection.getReceiver() as? RemoteObservableStorage === remote)
    }
}
