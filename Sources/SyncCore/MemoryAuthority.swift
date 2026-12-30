import Foundation

/// A fictional in-process authority, not an HTTP server or cloud service.
/// The actor records receipts before it can simulate a lost response.
public actor MemoryAuthority: Authority {
    private struct Receipt: Sendable {
        let edit: Edit
        let reply: Reply
    }
    private var note: Note
    private var receipts: [UUID: Receipt] = [:]
    private var responsesToLose = 0
    private(set) public var acceptedWrites = 0

    public init(initial: Note) throws {
        guard initial.revision >= 0, validText(initial.text) else { throw SyncError.invalidSnapshot }
        self.note = initial
    }

    public func loseNextResponses(_ count: Int) {
        responsesToLose = max(0, count)
    }

    public func current() -> Note { note }

    public func apply(_ edit: Edit) throws -> Reply {
        guard validText(edit.text), edit.baseRevision >= 0 else { throw SyncError.invalidText }
        let reply: Reply
        if let receipt = receipts[edit.id] {
            guard receipt.edit == edit else { throw SyncError.keyReuse }
            reply = receipt.reply
        } else {
            if edit.baseRevision != note.revision {
                reply = .conflict(note)
            } else {
                guard note.revision < Int.max else { throw SyncError.revisionExhausted }
                note = Note(text: edit.text, revision: note.revision + 1)
                acceptedWrites += 1
                reply = .accepted(note)
            }
            receipts[edit.id] = Receipt(edit: edit, reply: reply)
        }
        if responsesToLose > 0 {
            responsesToLose -= 1
            throw SyncError.responseLost
        }
        return reply
    }
}
