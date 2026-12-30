import Foundation

public struct Note: Codable, Equatable, Sendable {
    public let text: String
    public let revision: Int

    public init(text: String, revision: Int) {
        self.text = text
        self.revision = revision
    }
}

public struct Edit: Codable, Equatable, Sendable {
    public let id: UUID
    public let baseRevision: Int
    public let text: String

    public init(id: UUID = UUID(), baseRevision: Int, text: String) {
        self.id = id
        self.baseRevision = baseRevision
        self.text = text
    }
}

public struct Snapshot: Codable, Equatable, Sendable {
    public var confirmed: Note
    public var pending: Edit?
    public var conflict: Note?

    public var visibleText: String { pending?.text ?? confirmed.text }

    init(confirmed: Note, pending: Edit? = nil, conflict: Note? = nil) {
        self.confirmed = confirmed
        self.pending = pending
        self.conflict = conflict
    }

    func validate() throws {
        guard confirmed.revision >= 0, validText(confirmed.text) else { throw SyncError.invalidSnapshot }
        if let pending {
            guard pending.baseRevision == confirmed.revision, validText(pending.text) else { throw SyncError.invalidSnapshot }
        }
        if let conflict {
            guard pending != nil, conflict.revision > confirmed.revision, validText(conflict.text) else { throw SyncError.invalidSnapshot }
        }
    }
}

func validText(_ text: String) -> Bool {
    !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.utf8.count <= 4_096
}

public enum SyncError: Error, Equatable, Sendable {
    case invalidText, invalidSnapshot, pendingEdit, inFlight, noConflict, keyReuse, responseLost, invalidReply, revisionExhausted
}

public enum Reply: Equatable, Sendable {
    case accepted(Note)
    case conflict(Note)
}

public enum SyncOutcome: Equatable, Sendable {
    case idle
    case accepted(Note)
    case conflict(Note)
    case awaitingRetry
}

public protocol Authority: Sendable {
    func apply(_ edit: Edit) async throws -> Reply
}
