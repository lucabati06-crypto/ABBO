import Foundation

/// The structured operations the model may call (spec §69). The model never touches the database:
/// every call goes through the Calendar Engine, which validates, checks conflicts and verifies the save.
public enum AssistantTools {
    static let alertSchema: JSONValue = [
        "type": "array",
        "description": "Alerts for this item. Omit to inherit from category and general settings. Empty array = no alerts.",
        "items": [
            "type": "object",
            "properties": [
                "minutes_before": ["type": "integer"],
                "at": ["type": "string", "description": "Absolute local time YYYY-MM-DDTHH:MM"],
                "mode": ["type": "string", "enum": ["persistent_alarm", "sound", "vibration", "silent", "disabled"]]
            ]
        ]
    ]

    static let recurrenceSchema: JSONValue = [
        "type": "object",
        "properties": [
            "frequency": ["type": "string", "enum": ["daily", "weekly", "monthly", "yearly"]],
            "interval": ["type": "integer"],
            "weekdays": ["type": "array", "items": ["type": "string", "enum": ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]]],
            "until": ["type": "string", "description": "Local YYYY-MM-DDTHH:MM, inclusive"],
            "count": ["type": "integer"],
            "pauses": ["type": "array", "items": ["type": "object", "properties": [
                "name": ["type": "string"], "from": ["type": "string"], "to": ["type": "string"]
            ]]]
        ],
        "required": ["frequency"]
    ]

    static var activityFields: [String: JSONValue] {
        [
            "title": ["type": "string", "description": "Keep the user's wording. Never translate titles."],
            "kind": ["type": "string", "enum": ["event", "task", "deadline", "reminder", "alarm", "all_day"]],
            "start": ["type": "string", "description": "Local start YYYY-MM-DDTHH:MM in the user's time zone unless time_zone is given"],
            "end": ["type": "string", "description": "Local end. Omit if the user gave no duration and does not want to be asked; never invent one."],
            "day": ["type": "string", "description": "YYYY-MM-DD for untimed tasks and all-day events"],
            "end_day": ["type": "string", "description": "Last day (inclusive) of a multi-day all-day event"],
            "due": ["type": "string", "description": "Due moment for tasks/deadlines. Separate from start, which is when work is planned."],
            "time_zone": ["type": "string", "description": "IANA zone if the event is bound to another place's time"],
            "floating": ["type": "boolean", "description": "True for personal times that follow the user's local clock when travelling, like wake-ups"],
            "category": ["type": "string", "description": "Category id or exact name. Omit for no category."],
            "location": ["type": "string"],
            "notes": ["type": "string"],
            "recurrence": recurrenceSchema,
            "alerts": alertSchema,
            "linked_activity_id": ["type": "string", "description": "For an alarm or reminder tied to an event"]
        ]
    }

    static func object(_ properties: [String: JSONValue], required: [String] = []) -> JSONValue {
        .object(["type": "object", "properties": .object(properties), "required": .array(required.map(JSONValue.string))])
    }

    public static let all: [ToolDefinition] = [
        ToolDefinition(name: "search_calendar", description: "List occurrences (events, tasks, deadlines, reminders) between two local times. Use before acting on an existing item to find its id. Hidden categories are included.", inputSchema: object([
            "from": ["type": "string"], "to": ["type": "string"],
            "query": ["type": "string", "description": "Optional text filter on title, notes, location, category"],
            "category": ["type": "string"]
        ], required: ["from", "to"])),
        ToolDefinition(name: "create_activity", description: "Create an event, task, deadline, reminder, alarm or all-day event, optionally recurring. Fails with status conflict if it overlaps; then ask the user and only retry with allow_overlap if they agree.", inputSchema: object(activityFields.merging([
            "allow_overlap": ["type": "boolean"]
        ]) { a, _ in a }, required: ["title", "kind"])),
        ToolDefinition(name: "update_activity", description: "Change fields of an existing activity in place (same id). Only pass fields that change. For a whole recurring series.", inputSchema: object(activityFields.merging([
            "id": ["type": "string"], "clear_end": ["type": "boolean"], "allow_overlap": ["type": "boolean"]
        ]) { a, _ in a }, required: ["id"])),
        ToolDefinition(name: "move_activity", description: "Move a non-recurring activity to a new start, keeping its duration unless new_end is given.", inputSchema: object([
            "id": ["type": "string"], "new_start": ["type": "string"], "new_end": ["type": "string"], "allow_overlap": ["type": "boolean"]
        ], required: ["id", "new_start"])),
        ToolDefinition(name: "delete_activity", description: "Delete an activity (a whole series if recurring). Use cancel_occurrence for a single occurrence.", inputSchema: object([
            "id": ["type": "string"]
        ], required: ["id"])),
        ToolDefinition(name: "duplicate_activity", description: "Copy an activity, optionally to a new start.", inputSchema: object([
            "id": ["type": "string"], "new_start": ["type": "string"], "allow_overlap": ["type": "boolean"]
        ], required: ["id"])),
        ToolDefinition(name: "set_task_completed", description: "Mark a task or deadline completed or open.", inputSchema: object([
            "id": ["type": "string"], "completed": ["type": "boolean"]
        ], required: ["id", "completed"])),
        ToolDefinition(name: "cancel_occurrence", description: "Remove one occurrence of a recurring series, keeping the rest.", inputSchema: object([
            "series_id": ["type": "string"], "original_start": ["type": "string"], "reason": ["type": "string"]
        ], required: ["series_id", "original_start"])),
        ToolDefinition(name: "reschedule_occurrence", description: "Move one occurrence of a recurring series.", inputSchema: object([
            "series_id": ["type": "string"], "original_start": ["type": "string"], "new_start": ["type": "string"],
            "new_end": ["type": "string"], "allow_overlap": ["type": "boolean"]
        ], required: ["series_id", "original_start", "new_start"])),
        ToolDefinition(name: "apply_changes", description: "Apply several dependent changes together, checked jointly and saved all-or-nothing (e.g. add a haircut and move the gym).", inputSchema: object([
            "create": ["type": "array", "items": object(activityFields)],
            "update": ["type": "array", "items": object(activityFields.merging(["id": ["type": "string"]]) { a, _ in a })],
            "allow_overlap": ["type": "boolean"]
        ])),
        ToolDefinition(name: "check_conflicts", description: "Check whether a time range overlaps anything, without changing anything.", inputSchema: object([
            "start": ["type": "string"], "end": ["type": "string"], "exclude_id": ["type": "string"]
        ], required: ["start"])),
        ToolDefinition(name: "find_free_slots", description: "Find free gaps of at least duration_minutes. Never books anything.", inputSchema: object([
            "from": ["type": "string"], "to": ["type": "string"], "duration_minutes": ["type": "integer"],
            "allowed_spans": ["type": "array", "items": object(["from": ["type": "string"], "to": ["type": "string"]])]
        ], required: ["from", "to", "duration_minutes"])),
        ToolDefinition(name: "undo", description: "Undo a previous operation by its batch_id. Refuses if the item changed since.", inputSchema: object([
            "batch_id": ["type": "string"], "allow_overlap": ["type": "boolean"]
        ], required: ["batch_id"])),
        ToolDefinition(name: "get_history", description: "Recent changes (audit log), optionally filtered by title text.", inputSchema: object([
            "query": ["type": "string"], "limit": ["type": "integer"]
        ])),
        ToolDefinition(name: "update_preferences", description: "Change persistent settings. Only for permanent instructions, not one-off requests.", inputSchema: object([
            "ask_for_event_duration": ["type": "boolean"],
            "default_alert_minutes": ["type": "integer"],
            "default_alert_mode": ["type": "string", "enum": ["sound", "vibration", "silent", "disabled"]],
            "notification_language": ["type": "string"], "interface_language": ["type": "string"],
            "time_zone": ["type": "string"], "uses_24_hour_clock": ["type": "boolean"],
            "first_weekday": ["type": "string", "enum": ["mon", "sun"]],
            "appearance": ["type": "string", "enum": ["light", "dark", "automatic"]],
            "personality": ["type": "string", "enum": ["adaptive", "concise", "friendly"]],
            "display_name": ["type": "string"], "speak_replies": ["type": "boolean"],
            "learn_preferences": ["type": "boolean"]
        ])),
        ToolDefinition(name: "manage_category", description: "Create, rename, recolour, delete a category, or set its alerts. Deleting keeps its activities.", inputSchema: object([
            "action": ["type": "string", "enum": ["create", "rename", "recolor", "delete", "set_alerts"]],
            "category": ["type": "string", "description": "Id or name of an existing category"],
            "name": ["type": "string"], "color": ["type": "string", "description": "Hex like #FF9500 or a colour name"],
            "alerts": alertSchema
        ], required: ["action"])),
        ToolDefinition(name: "remember", description: "Store a fact (personal) or a behaviour rule the user gave (operational). Only when the user asks or confirms.", inputSchema: object([
            "kind": ["type": "string", "enum": ["personal", "operational"]], "text": ["type": "string"],
            "replaces_id": ["type": "string", "description": "Memory id this updates, if any"]
        ], required: ["kind", "text"])),
        ToolDefinition(name: "forget", description: "Delete a stored memory by id.", inputSchema: object([
            "memory_id": ["type": "string"]
        ], required: ["memory_id"])),
        ToolDefinition(name: "ask_decision", description: "Record a question that must stay open until the user answers (shown in the notification centre).", inputSchema: object([
            "question": ["type": "string"], "activity_id": ["type": "string"], "occurrence_start": ["type": "string"]
        ], required: ["question"])),
        ToolDefinition(name: "resolve_decision", description: "Mark a pending decision answered. Re-checks whether the activity changed since the question.", inputSchema: object([
            "decision_id": ["type": "string"], "resolution": ["type": "string"]
        ], required: ["decision_id", "resolution"])),
        ToolDefinition(name: "create_goal", description: "Create a personal goal. Tracks progress only; never changes the calendar.", inputSchema: object([
            "title": ["type": "string"], "categories": ["type": "array", "items": ["type": "string"]],
            "measure": ["type": "string", "enum": ["scheduled", "completed"]],
            "period": ["type": "string", "enum": ["week", "month", "year"]],
            "unit": ["type": "string", "enum": ["hours", "sessions"]], "target": ["type": "number"]
        ], required: ["title", "measure", "period", "unit", "target"])),
        ToolDefinition(name: "get_statistics", description: "Statistics for the week, month or year containing a date. Scheduled time is not time actually spent.", inputSchema: object([
            "period": ["type": "string", "enum": ["week", "month", "year"]], "date": ["type": "string"]
        ], required: ["period"])),
        ToolDefinition(name: "propose_import", description: "For several items found in an attachment (timetable, syllabus, ICS), show the user an editable preview. Nothing is saved until they confirm in the preview.", inputSchema: object([
            "items": ["type": "array", "items": object(activityFields.merging([
                "uncertain": ["type": "boolean", "description": "True when the date or time is a guess"],
                "note": ["type": "string", "description": "Why it is uncertain, or what is missing"]
            ]) { a, _ in a })],
            "unrecognized": ["type": "array", "items": ["type": "string"], "description": "Parts of the document you could not interpret"]
        ], required: ["items"])),
        ToolDefinition(name: "sync_canvas", description: "Check Canvas for new or changed assignments. Reports honestly if Canvas is not connected.", inputSchema: object([:]))
    ]
}
