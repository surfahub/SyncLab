# Verification

December 30, 2026. macOS 27.3 arm64, Apple Swift 6.4 (swiftlang-6.4.0.34.1), Xcode toolchain. Package declares macOS 14+ / Swift 6.2; older OS/toolchains are not runtime-tested.

Commands executed with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` and low-priority `nice -n 12`:

- `swift build --jobs 2` — success.
- `swift test --jobs 2` — **8 tests in 1 Swift Testing suite passed**. The XCTest compatibility summary contains zero XCTest cases.
- `swift run --skip-build SyncLab` — exit 0. Observed CLI output below (only the freshly generated operation UUID abbreviated).

```text
OFFLINE: Draft the fictional shot list
ACK LOST: pending edit retained; remote writes = 1
REPLAY: <operation UUID> revision 1 remote writes = 1
CONFLICT: local = Local revision | remote = Another editor's revision
RESOLVED: revision 3 | Local revision
```

| Test | Verified behavior |
|---|---|
| reopenRetainsExactEditAndLostResponseRetriesExactlyOnce | Real JSON reopen preserves exact edit; two simulated losses, pending retained; later replay acknowledges without a second write. |
| automaticReplayAndKeyReuseRejection | One lost response triggers automatic replay; duplicate identical request returns same receipt; changed text on same key rejected. |
| conflictPersistsAndExplicitRebaseUsesNewOperation | Conflict is saved/reopened; no silent overwrite; explicit keep-local issues new UUID and current revision. |
| conflictDiscardAcceptsRemoteOnlyAfterExplicitResolution | Explicit discard accepts remote without another server write. |
| failedDiskWriteDoesNotPublishUncommittedEditAndCorruptionIsNotReset | Real filesystem write error leaves prior memory unchanged; corrupt on-disk JSON is not overwritten. |
| acknowledgementSaveFailureLeavesPendingForIdempotentReplay | Test-owned filesystem failure after real in-process authority commit; pending stays in memory, preserved JSON restored and reopened, replay writes exactly once. |
| concurrentSyncAndEditsRejectedWhileRequestOwnsOutbox | Controlled continuation holds one sync in flight; concurrent sync/edit rejected; one write. |
| cancelledAfterRemoteCommitRetainsOperationForReplay | Controlled non-cooperative authority commits after cancellation; pending remains persisted, replay does not duplicate write. |

All tests use unique temporary paths and clean up their own directories. No network, live server, credentials, real device sync, user-file access, process-restart durability, filesystem crash tests or performance benchmarks were exercised.
