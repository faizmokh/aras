import CloudKit
import OutlineCore
import Security

/// Which iCloud data this build syncs with, and how a node is written there.
enum CloudSetup {
    static let containerID = "iCloud.com.faizmokh.aras"

    /// Whether the build is signed for iCloud. Asking CloudKit for the
    /// container without that ends the app.
    static let isAvailable = (entitlement("com.apple.developer.icloud-container-identifiers") as? [String])?
        .contains(containerID) == true

    /// Builds run from Xcode use a separate copy of the data on the server.
    static let isProduction = entitlement("com.apple.developer.icloud-container-environment") as? String == "Production"

    private static func entitlement(_ name: String) -> Any? {
        SecTaskCreateFromSelf(nil).flatMap { SecTaskCopyValueForEntitlement($0, name as CFString, nil) }
    }

    // MARK: Test runs

    /// A debug build can keep its outline in another folder and sync with
    /// another zone, so two copies can act as two Macs:
    /// `Aras -TestFolder MacA -TestZone Trial -SyncWithICloud YES`
    static let testFolder = testArgument("TestFolder")
    static var isTestRun: Bool { testFolder != nil }

    private static func testArgument(_ name: String) -> String? {
        #if DEBUG
        UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)[name] as? String
        #else
        nil
        #endif
    }

    // MARK: Records

    /// Every node is in one zone, which is what lets changes be fetched as a list.
    static let zoneID = CKRecordZone.ID(zoneName: testArgument("TestZone") ?? "Outline")
    static let recordType = "Node"

    static func recordID(_ id: UUID) -> CKRecord.ID {
        CKRecord.ID(recordName: id.uuidString, zoneID: zoneID)
    }

    /// The record to send for a node. `known` is the server's last version, if
    /// there is one here: with it the server can tell that nothing newer is
    /// being replaced.
    static func record(for change: SyncRecord, known: CKRecord?) -> CKRecord {
        let record = known?.copy() as? CKRecord ?? CKRecord(recordType: recordType, recordID: recordID(change.id))
        let node = change.node
        // What the user wrote is encrypted before it leaves this Mac.
        record.encryptedValues["text"] = node.text
        record.encryptedValues["note"] = node.note
        record["parent"] = node.parentID?.uuidString
        record["sortKey"] = node.sortKey
        record["kind"] = node.kind.rawValue
        record["completedAt"] = node.completedAt
        record["dueDate"] = node.dueDate
        record["createdAt"] = node.createdAt
        record["modifiedAt"] = node.modifiedAt
        record["deletedAt"] = change.deletedAt
        return record
    }

    /// The node in a record, or `nil` if it is not one this app wrote.
    static func change(from record: CKRecord) -> SyncRecord? {
        guard record.recordType == recordType, let id = UUID(uuidString: record.recordID.recordName),
              let sortKey = record["sortKey"] as? String,
              let text = record.encryptedValues["text"] as? String else { return nil }
        return SyncRecord(
            node: OutlineNode(
                id: id,
                parentID: (record["parent"] as? String).flatMap(UUID.init),
                sortKey: sortKey,
                text: text,
                note: record.encryptedValues["note"] as? String ?? "",
                kind: (record["kind"] as? String).flatMap(OutlineNode.Kind.init) ?? .bullet,
                completedAt: record["completedAt"] as? Date,
                dueDate: record["dueDate"] as? Date,
                createdAt: record["createdAt"] as? Date ?? record.creationDate ?? .now,
                modifiedAt: record["modifiedAt"] as? Date ?? record.modificationDate ?? .now
            ),
            deletedAt: record["deletedAt"] as? Date
        )
    }
}
