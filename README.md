# A B B O

Personal AI calendar assistant. Mac first; the iPhone version reuses the same code later. Native SwiftUI, offline-first, with its own database.

**Status: version 0.1 (foundation).** See [ROADMAP.md](ROADMAP.md) for what each version adds.

## Layout

| Path | What it is |
| --- | --- |
| `Core/` | `ABBOCore` Swift package: data model and Calendar Engine. No UI code, fully unit-tested. |
| `App/Sources/DesignSystem` | Colours, type, the ABBO wordmark and the animated sphere. |
| `App/Sources/Persistence` | SwiftData implementation of the engine's store. |
| `App/Sources/Features` | Screens. |
| `project.yml` | Xcode project definition (XcodeGen). The `.xcodeproj` is generated, not committed. |

## Build on your Mac

1. Install Xcode from the App Store and open it once.
2. Install XcodeGen: `brew install xcodegen` (Homebrew: https://brew.sh).
3. In this folder run `xcodegen generate`, then `open ABBO.xcodeproj`.
4. In Xcode select the ABBO target, Signing & Capabilities, and pick your Team (your Apple ID).
5. Choose "My Mac" as the destination and press Run.

A free Apple ID is enough for the Mac app. iCloud sync and the iPhone version (which would need reinstalling every 7 days on a free account) are postponed.

## Run the engine tests

```sh
cd Core && swift test
```

## Rules the code follows

- Only the Calendar Engine writes data. Chat and manual edits share the same operations and rules.
- Every operation returns an honest outcome: completed, already applied, conflicts, invalid, stale or failed. Nothing is reported as done unless it was saved and read back.
- Deletes are soft, every change is in the audit log with before and after, and undo refuses to overwrite later changes.
- Conflicts are checked against the whole calendar, whatever filters are on screen.
