# Roadmap

Follows spec §74. Each version is installable and keeps everything before it working.

| Version | Scope | Status |
| --- | --- | --- |
| 0.1 | Architecture, database, design system, Calendar Engine core | Done |
| 0.2 | Interface, navigation (sidebar, top bar), onboarding, settings structure | Next |
| 0.3 | Day, week, month and year views; manual create, edit, drag, resize, duplicate | |
| 0.4 | Tasks, overdue section, recurrence editing UI, conflict prompts | |
| 0.5 | AI relay and Claude tool calls, operation cards with Edit / Undo / View | |
| 0.6 | Notifications, notification centre, AlarmKit alarms | |
| 0.7 | Memory, voice dictation and conversation, multilingual handling | |
| 0.8 | CloudKit sync, Canvas import and reconciliation, pending decisions | |
| 0.9 | Attachments with preview, statistics and goals, widgets | |
| 1.0 | Full §72 test pass, accessibility, performance, security review, private install | |

## What 0.1 contains

- Data model for all spec §70 entities (`Core/Sources/ABBOCore/Models`).
- Calendar Engine: create, update, move, delete (soft), duplicate, complete, cancel or reschedule one occurrence, batches checked together, undo with stale detection, category deletion that keeps activities, preferences.
- Recurrence: daily, weekly on chosen days, monthly, yearly, intervals, end dates, counts, pauses, exceptions; wall-clock preserved across DST.
- Time zones: fixed-zone vs floating items (spec §64).
- Conflict checking, free-slot search, overdue classification, notification planning with the activity > category > general hierarchy and the iOS 64-notification cap.
- 37 tests, including engine-level versions of the §72 scenarios.
- App shell: design tokens, wordmark, animated sphere with Reduce Motion support, SwiftData store, empty chat screen, a 0.1 check screen (gear icon).

## Known limits in 0.1

- Chat is not connected; sending a message says so.
- Store reads decode all rows; indexed queries come with the calendar views in 0.3.
- Sync is off (local database only).
