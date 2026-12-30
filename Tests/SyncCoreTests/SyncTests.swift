import Foundation
import Testing
@testable import SyncCore

private let seed = Note(text: "Fictional note", revision: 0)

private struct TempStore {
    let root: URL
    let store: JSONStore
    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("SyncLab-test-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        store = JSONStore(url: root.appendingPathComponent("state.json"))
    }
    func clean() { try? FileManager.default.removeItem(at: root) }
}

private actor GatedAuthority: Authority {
    let backing: MemoryAuthority
    private var request: Edit?
    private var waiter: CheckedContinuation<Void, Never>?
    private var release: CheckedContinuation<Void, Never>?

    init(backing: MemoryAuthority) { self.backing = backing }

    func apply(_ edit: Edit) async throws -> Reply {
        await withCheckedContinuation { continuation in
            request = edit
            release = continuation
            waiter?.resume()
            waiter = nil
        }
        return try await backing.apply(edit)
    }

    func waitForRequest() async {
        if request != nil { return }
        await withCheckedContinuation { waiter = $0 }
    }

    func resume() {
        release?.resume()
        release = nil
    }
}

struct SyncTests {
    @Test func reopenRetainsExactEditAndLostResponseRetriesExactlyOnce() async throws {
        let temp = try TempStore()
        defer { temp.clean() }
        let authority = try MemoryAuthority(initial: seed)
        let client = try Outbox.open(store: temp.store, seed: seed)
        try await client.edit("Offline change")
        let original = try #require(await client.state().pending)
        let reopened = try Outbox.open(store: temp.store, seed: seed)
        #expect(await reopened.state().pending == original)
        #expect(await reopened.state().visibleText == "Offline change")
        await authority.loseNextResponses(2)
        #expect(try await reopened.sync(with: authority) == .awaitingRetry)
        #expect(await authority.acceptedWrites == 1)
        #expect(await reopened.state().pending == original)
        let retry = try Outbox.open(store: temp.store, seed: seed)
        #expect(await retry.state().pending == original)
        #expect(try await retry.sync(with: authority) == .accepted(Note(text: "Offline change", revision: 1)))
        #expect(await authority.acceptedWrites == 1)
        #expect(await authority.current().revision == 1)
        #expect(await retry.state().pending == nil)
        #expect(try temp.store.load()?.confirmed.revision == 1)
    }

    @Test func automaticReplayAndKeyReuseRejection() async throws {
        let temp = try TempStore()
        defer { temp.clean() }
        let authority = try MemoryAuthority(initial: seed)
        let client = try Outbox.open(store: temp.store, seed: seed)
        try await client.edit("One edit")
        let edit = try #require(await client.state().pending)
        await authority.loseNextResponses(1)
        #expect(try await client.sync(with: authority) == .accepted(Note(text: "One edit", revision: 1)))
        #expect(await authority.acceptedWrites == 1)
        #expect(try await authority.apply(edit) == .accepted(Note(text: "One edit", revision: 1)))
        await #expect(throws: SyncError.keyReuse) {
            try await authority.apply(Edit(id: edit.id, baseRevision: edit.baseRevision, text: "Different payload"))
        }
        #expect(await authority.acceptedWrites == 1)
    }

    @Test func conflictPersistsAndExplicitRebaseUsesNewOperation() async throws {
        let temp = try TempStore()
        defer { temp.clean() }
        let authority = try MemoryAuthority(initial: seed)
        let client = try Outbox.open(store: temp.store, seed: seed)
        try await client.edit("Local draft")
        let original = try #require(await client.state().pending)
        _ = try await authority.apply(Edit(baseRevision: 0, text: "Remote draft"))
        let remote = Note(text: "Remote draft", revision: 1)
        #expect(try await client.sync(with: authority) == .conflict(remote))
        let reopened = try Outbox.open(store: temp.store, seed: seed)
        #expect(await reopened.state().pending == original)
        #expect(await reopened.state().visibleText == "Local draft")
        #expect(await reopened.state().conflict == remote)
        #expect(try await reopened.sync(with: authority) == .conflict(remote))
        #expect(await authority.acceptedWrites == 1)
        try await reopened.resolve(keepLocal: true)
        let rebased = try #require(await reopened.state().pending)
        #expect(rebased.id != original.id)
        #expect(rebased.baseRevision == remote.revision)
        #expect(rebased.text == original.text)
        #expect(try await reopened.sync(with: authority) == .accepted(Note(text: "Local draft", revision: 2)))
        #expect(await authority.acceptedWrites == 2)
        #expect(try temp.store.load()?.conflict == nil)
    }

    @Test func conflictDiscardAcceptsRemoteOnlyAfterExplicitResolution() async throws {
        let temp = try TempStore()
        defer { temp.clean() }
        let authority = try MemoryAuthority(initial: seed)
        let client = try Outbox.open(store: temp.store, seed: seed)
        try await client.edit("Local draft")
        _ = try await authority.apply(Edit(baseRevision: 0, text: "Remote draft"))
        _ = try await client.sync(with: authority)
        try await client.resolve(keepLocal: false)
        #expect(await client.state().visibleText == "Remote draft")
        #expect(await client.state().pending == nil)
        #expect(try await client.sync(with: authority) == .idle)
        #expect(await authority.acceptedWrites == 1)
    }

    @Test func failedDiskWriteDoesNotPublishUncommittedEditAndCorruptionIsNotReset() async throws {
        let temp = try TempStore()
        defer { temp.clean() }
        let client = try Outbox.open(store: temp.store, seed: seed)
        // Only this test's private path: force an actual filesystem write error.
        try FileManager.default.removeItem(at: temp.store.url)
        try FileManager.default.createDirectory(at: temp.store.url, withIntermediateDirectories: false)
        await #expect(throws: (any Error).self) { try await client.edit("Must not publish") }
        #expect(await client.state().pending == nil)
        #expect(await client.state().visibleText == seed.text)
        try FileManager.default.removeItem(at: temp.store.url)
        let corrupt = Data("not JSON".utf8)
        try corrupt.write(to: temp.store.url)
        #expect(throws: (any Error).self) { try Outbox.open(store: temp.store, seed: seed) }
        #expect(try Data(contentsOf: temp.store.url) == corrupt)
    }

    @Test func acknowledgementSaveFailureLeavesPendingForIdempotentReplay() async throws {
        let temp = try TempStore()
        defer { temp.clean() }
        let backing = try MemoryAuthority(initial: seed)
        let gate = GatedAuthority(backing: backing)
        let client = try Outbox.open(store: temp.store, seed: seed)
        try await client.edit("Retain pending")
        let pending = try #require(await client.state().pending)
        let task = Task { try await client.sync(with: gate) }
        await gate.waitForRequest()
        // Preserve the real pending JSON at a test-owned backup path while
        // forcing the acknowledgement's atomic write to fail.
        let backup = temp.root.appendingPathComponent("pending-backup.json")
        do {
            try FileManager.default.moveItem(at: temp.store.url, to: backup)
            try FileManager.default.createDirectory(at: temp.store.url, withIntermediateDirectories: false)
        } catch {
            await gate.resume()
            _ = try? await task.value
            throw error
        }
        await gate.resume()
        await #expect(throws: (any Error).self) { try await task.value }
        #expect(await backing.acceptedWrites == 1)
        #expect(await client.state().pending == pending)
        try FileManager.default.removeItem(at: temp.store.url)
        try FileManager.default.moveItem(at: backup, to: temp.store.url)
        let reopened = try Outbox.open(store: temp.store, seed: seed)
        #expect(await reopened.state().pending == pending)
        #expect(try await reopened.sync(with: backing) == .accepted(Note(text: "Retain pending", revision: 1)))
        #expect(await backing.acceptedWrites == 1)
    }

    @Test func concurrentSyncAndEditsRejectedWhileRequestOwnsOutbox() async throws {
        let temp = try TempStore()
        defer { temp.clean() }
        let backing = try MemoryAuthority(initial: seed)
        let gate = GatedAuthority(backing: backing)
        let client = try Outbox.open(store: temp.store, seed: seed)
        try await client.edit("Owned operation")
        let task = Task { try await client.sync(with: gate) }
        await gate.waitForRequest()
        await #expect(throws: SyncError.inFlight) { try await client.sync(with: backing) }
        await #expect(throws: SyncError.inFlight) { try await client.edit("New text") }
        await gate.resume()
        #expect(try await task.value == .accepted(Note(text: "Owned operation", revision: 1)))
        #expect(await backing.acceptedWrites == 1)
    }

    @Test func cancelledAfterRemoteCommitRetainsOperationForReplay() async throws {
        let temp = try TempStore()
        defer { temp.clean() }
        let backing = try MemoryAuthority(initial: seed)
        let gate = GatedAuthority(backing: backing)
        let client = try Outbox.open(store: temp.store, seed: seed)
        try await client.edit("Cancelled delivery")
        let original = try #require(await client.state().pending)
        let task = Task { try await client.sync(with: gate) }
        await gate.waitForRequest()
        task.cancel()
        await gate.resume()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await backing.acceptedWrites == 1)
        #expect(try temp.store.load()?.pending == original)
        #expect(try await client.sync(with: backing) == .accepted(Note(text: "Cancelled delivery", revision: 1)))
        #expect(await backing.acceptedWrites == 1)
    }
}
