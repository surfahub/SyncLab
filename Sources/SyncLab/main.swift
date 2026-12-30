import Foundation
import SyncCore

@main
struct SyncLab {
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SyncLab-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }

        let seed = Note(text: "Plan a fictional studio session", revision: 0)
        let authority = try MemoryAuthority(initial: seed)
        let store = JSONStore(url: root.appendingPathComponent("outbox.json"))
        let offline = try Outbox.open(store: store, seed: seed)
        try await offline.edit("Draft the fictional shot list")
        print("OFFLINE:", await offline.state().visibleText)
        await authority.loseNextResponses(2)
        let lost = try await offline.sync(with: authority)
        guard lost == .awaitingRetry else { throw SyncError.invalidReply }
        print("ACK LOST: pending edit retained; remote writes =", await authority.acceptedWrites)

        let reopened = try Outbox.open(store: store, seed: seed)
        guard let pending = await reopened.state().pending else { throw SyncError.invalidSnapshot }
        let retry = try await reopened.sync(with: authority)
        guard case .accepted(let accepted) = retry else { throw SyncError.invalidReply }
        print("REPLAY:", pending.id, "revision", accepted.revision, "remote writes =", await authority.acceptedWrites)

        try await reopened.edit("Local revision")
        _ = try await authority.apply(Edit(baseRevision: accepted.revision, text: "Another editor's revision"))
        let conflict = try await reopened.sync(with: authority)
        guard case .conflict(let remote) = conflict else { throw SyncError.invalidReply }
        print("CONFLICT: local =", await reopened.state().visibleText, "| remote =", remote.text)
        try await reopened.resolve(keepLocal: true)
        let resolution = try await reopened.sync(with: authority)
        guard case .accepted(let final) = resolution else { throw SyncError.invalidReply }
        print("RESOLVED: revision", final.revision, "|", final.text)
    }
}
