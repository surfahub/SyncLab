# SyncLab

A focused Swift 6 offline-first synchronization exercise. Edit one fictional editorial note, persist its pending operation, then synchronize to an in-process authority that can lose responses after committing. There is no HTTP server, network traffic, account, credential, or real device synchronization.

## How to run

macOS 14+, Swift 6.2+ (verified using Apple Swift 6.4 / macOS 27.3 arm64).

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
swift build --jobs 2
swift test --jobs 2
swift run --skip-build SyncLab
```

The executable creates a new private temporary directory, writes only its own JSON file, demonstrates a reopened outbox and a simulated lost acknowledgment, resolves a conflict, then removes its temporary directory. The CLI uses fixed fictional examples; no input or existing user files are required.

## Architecture and invariants

```text
edit -> atomic local JSON (confirmed revision + immutable pending edit)
     -> sync -> in-process authority (revision check + receipt)
     <- acknowledged note / conflict / lost response
```

- **Single-slot outbox:** the local draft is visible before synchronization. A second edit is rejected until the existing operation has been acknowledged or resolved. This deliberately simplifies immutable operation ownership rather than implementing a general multi-record queue.
- **Atomic local state:** save the candidate snapshot before exposing it in memory. Reopen retains the exact UUID, base revision, and payload. Existing corrupt data raises an error; it is not silently reseeded.
- **Idempotency:** the authority actor records an exact operation and reply in the same non-suspending transaction as the revision check/update. A replay of the same UUID and payload returns the stored reply; a changed payload with the same UUID is rejected. The simulated loss happens after that transaction. A successful write increments revision once within the life of that authority.
- **Bounded retry:** a sync call makes at most two attempts, retrying only the explicit simulated lost-response error. A second lost response leaves the operation pending for a later explicit sync. Concurrent sync or local edit on the same outbox actor is rejected while a request owns it.
- **Conflict:** both the draft and the remote snapshot are kept. The caller must explicitly discard the draft or keep it and create a fresh operation with the remote revision. Keeping the draft is an explicit replacement, not an automatic merge.
- **Cancellation and disk errors:** a server commit may already have happened. Cancellation or inability to save an acknowledgment leaves the pending operation unchanged, allowing safe replay with the same key.

`SyncCore` contains the models, local JSON outbox and simulated authority. `SyncLab` is the CLI executable; `SyncCoreTests` exercises the core and real temporary filesystem.

## Scope and limitations

This is a single-note, single-outbox-owner lab. Concurrent access to the same file by independently opened outbox instances is not supported; the reopen example stops using the previous instance. Atomic replacement is not a promise of crash-durable fsync semantics. Authority state and idempotency receipts live only in memory; restarting the authority loses both. Receipt retention is unbounded for this tiny scenario. No durable server database, transport timeout, background scheduling, multiple devices, authentication, conflict merge, or production sync backend is implemented. Cancellation is cooperative and checked around requests, not preemptive.

See [Verification.md](Verification.md) for the actual build, CLI execution and eight Swift Testing cases.

Vladislav Tugolukov — AI-assisted portfolio lab, locally built and verified. Not a production synchronization system.
