import Foundation

/// The outline file and, beside it, the file with the sync state.
///
/// The two are a pair. A sync state newer than its outline would make every
/// difference look like an edit made here, and send old text and deletions to
/// other devices. So the outline is always written first, and each file
/// carries a stamp that shows whether they still belong together. If they do
/// not, because one was replaced or lost, the sync state is dropped. The next
/// sync then keeps what is on both sides.
///
/// The stamp of the outline file is an extended attribute, so the file itself
/// is the same as before there was sync.
public struct OutlineStorage: Sendable {
    /// Which version of the outline a file holds. Generations only compare
    /// within one lineage.
    struct Stamp: Codable, Equatable, Sendable {
        var lineage = UUID()
        var generation = 0
    }

    private struct Header: Codable {
        var format = 1
        var stamp: Stamp
        var extras: OutlineSyncState.Extras
    }

    private static let attribute = "com.faizmokh.aras.stamp"

    public let outlineURL: URL
    public let syncURL: URL
    private var stamp = Stamp()

    /// `server` names the server that is synced with, if it is not the usual
    /// one. Each has a file of its own, as what one holds says nothing of another.
    public init(outlineURL: URL, server: String? = nil) {
        self.outlineURL = outlineURL
        let name = outlineURL.deletingPathExtension()
        syncURL = (server.map { name.appendingPathExtension($0) } ?? name).appendingPathExtension("sync")
    }

    /// Reads both files. The sync state is `nil` if there is none that goes
    /// with this outline.
    public mutating func load() throws -> (outline: Outline, sync: OutlineSyncState?) {
        // Until both files prove to be a pair, what is saved next is a new
        // lineage, so a sync state left over can never match it.
        stamp = Stamp()
        let outline = Outline(nodes: try OutlineFile.nodes(from: Data(contentsOf: outlineURL)))
        let hasSync = FileManager.default.fileExists(atPath: syncURL.path)
        guard let found = Self.readStamp(of: outlineURL) else { return (outline, nil) }
        guard hasSync else {
            stamp = found
            return (outline, nil)
        }
        guard let (sync, synced) = readSync(),
              synced.lineage == found.lineage, synced.generation <= found.generation else { return (outline, nil) }
        stamp = found
        return (outline, sync)
    }

    /// Writes the outline and then, if given, the sync state that goes with
    /// it. The sync state may be left out when it has not changed.
    public mutating func save(_ outline: Outline, sync: OutlineSyncState?) throws {
        var next = stamp
        next.generation += 1
        try write(OutlineFile.data(for: outline), to: outlineURL, stamp: next)
        stamp = next
        if let sync {
            var data = try JSONEncoder().encode(Header(stamp: next, extras: sync.extras))
            data.append(UInt8(ascii: "\n"))
            data.append(OutlineFile.data(count: sync.count, forEachNode: sync.forEachNode))
            try data.write(to: syncURL, options: .atomic)
        }
    }

    private func readSync() -> (OutlineSyncState, Stamp)? {
        guard let data = try? Data(contentsOf: syncURL),
              let end = data.firstIndex(of: UInt8(ascii: "\n")),
              let header = try? JSONDecoder().decode(Header.self, from: data[..<end]), header.format == 1,
              let nodes = try? OutlineFile.nodes(from: Data(data[(end + 1)...])) else { return nil }
        return (OutlineSyncState(nodes: nodes, extras: header.extras), header.stamp)
    }

    /// Replaces the file in one step, stamp included.
    private func write(_ data: Data, to url: URL, stamp: Stamp) throws {
        let temporary = url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).\(UUID().uuidString)")
        do {
            try data.write(to: temporary)
            // Without a stamp the outline is still good. Only the sync state
            // will be dropped.
            if let value = try? JSONEncoder().encode(stamp) {
                _ = value.withUnsafeBytes { setxattr(temporary.path, Self.attribute, $0.baseAddress, $0.count, 0, 0) }
            }
            guard rename(temporary.path, url.path) == 0 else {
                throw CocoaError(.fileWriteUnknown, userInfo: [
                    NSUnderlyingErrorKey: POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO),
                    NSFilePathErrorKey: url.path,
                ])
            }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }

    private static func readStamp(of url: URL) -> Stamp? {
        var buffer = [UInt8](repeating: 0, count: 256)
        let count = getxattr(url.path, attribute, &buffer, buffer.count, 0, 0)
        guard count > 0 else { return nil }
        return try? JSONDecoder().decode(Stamp.self, from: Data(buffer[..<count]))
    }
}
