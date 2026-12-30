import Foundation

public protocol SnapshotStore: Sendable {
    func load() throws -> Snapshot?
    func save(_ snapshot: Snapshot) throws
}

/// Caller supplies an app-owned path; directory creation is deliberate and external.
public struct JSONStore: SnapshotStore, Sendable {
    public let url: URL
    public init(url: URL) { self.url = url }

    public func load() throws -> Snapshot? {
        do {
            let bytes = try Data(contentsOf: url)
            let snapshot = try JSONDecoder().decode(Snapshot.self, from: bytes)
            try snapshot.validate()
            return snapshot
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    public func save(_ snapshot: Snapshot) throws {
        try snapshot.validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try encoder.encode(snapshot).write(to: url, options: .atomic)
    }
}

public actor Outbox {
    private var snapshot: Snapshot
    private let store: any SnapshotStore
    private var syncing = false

    private init(snapshot: Snapshot, store: any SnapshotStore) {
        self.snapshot = snapshot
        self.store = store
    }

    public static func open(store: any SnapshotStore, seed: Note) throws -> Outbox {
        if let loaded = try store.load() {
            try loaded.validate()
            return Outbox(snapshot: loaded, store: store)
        }
        let initial = Snapshot(confirmed: seed)
        try initial.validate()
        try store.save(initial)
        return Outbox(snapshot: initial, store: store)
    }

    public func state() -> Snapshot { snapshot }

    public func edit(_ text: String) throws {
        guard !syncing else { throw SyncError.inFlight }
        guard snapshot.pending == nil else { throw SyncError.pendingEdit }
        guard validText(text) else { throw SyncError.invalidText }
        var candidate = snapshot
        candidate.pending = Edit(baseRevision: snapshot.confirmed.revision, text: text)
        try commit(candidate)
    }

    /// One explicit sync call performs at most two attempts. The second reuses the
    /// precise immutable persisted edit; subsequent retry requires another call.
    public func sync(with authority: any Authority) async throws -> SyncOutcome {
        guard !syncing else { throw SyncError.inFlight }
        if let conflict = snapshot.conflict { return .conflict(conflict) }
        guard let pending = snapshot.pending else { return .idle }
        syncing = true
        defer { syncing = false }

        for attempt in 0..<2 {
            try Task.checkCancellation()
            let reply: Reply
            do {
                reply = try await authority.apply(pending)
            } catch SyncError.responseLost {
                try Task.checkCancellation()
                if attempt == 1 { return .awaitingRetry }
                continue
            }
            // A server-side commit may already have happened; leave the outbox
            // intact when cancelled or a local acknowledgement cannot be saved.
            try Task.checkCancellation()
            var candidate = snapshot
            switch reply {
            case .accepted(let note):
                guard pending.baseRevision < Int.max,
                      note.revision == pending.baseRevision + 1,
                      note.text == pending.text else { throw SyncError.invalidReply }
                candidate = Snapshot(confirmed: note)
                try commit(candidate)
                return .accepted(note)
            case .conflict(let remote):
                guard remote.revision > pending.baseRevision, validText(remote.text) else { throw SyncError.invalidReply }
                candidate.conflict = remote
                try commit(candidate)
                return .conflict(remote)
            }
        }
        return .awaitingRetry
    }

    /// Resolution is explicit. Keeping the local edit rebases it with a NEW key;
    /// the old key is never reused with a different revision or payload.
    public func resolve(keepLocal: Bool) throws {
        guard !syncing else { throw SyncError.inFlight }
        guard let remote = snapshot.conflict, let pending = snapshot.pending else { throw SyncError.noConflict }
        var candidate = Snapshot(confirmed: remote)
        if keepLocal {
            candidate.pending = Edit(baseRevision: remote.revision, text: pending.text)
        }
        try commit(candidate)
    }

    private func commit(_ candidate: Snapshot) throws {
        try candidate.validate()
        try store.save(candidate)
        snapshot = candidate
    }
}
