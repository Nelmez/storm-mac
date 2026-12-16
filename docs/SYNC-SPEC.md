# Storm sync spec (v1)

The Mac app follows these rules today. The Android app must follow the same ones,
so both agree on what the data looks like after a sync.

## Server

One PocketBase (v0.23 or newer) on the Mac, bound to `127.0.0.1:8090`, reached
from other devices through Tailscale. Schema = Hub's collections plus
`server/pb_migrations/1765150000_storm_sync.js`.

Synced collections, in pull order: `projects`, `folders`, `subjects`, `lessons`, `tasks`, `events`, `files`.

`subjects` and `lessons` come from `server/pb_migrations/1765300000_storm_timetable.js`. Until the server has
them, apps skip pulling them and keep their changes queued (a 404 on push is not counted as a failed attempt).

## Timetable and subtasks

| Record | Fields |
|---|---|
| `subjects` | `name`, `color` (hex), `teacher`, `room` |
| `lessons` | `subject` (subject id), `weekday` (1 = Monday .. 7 = Sunday), `start` / `end` ("HH:mm" local time), `room` (overrides the subject's) |
| `tasks` | adds `subject` (homework for that subject id, or empty) and `subtasks`: JSON array of `{"id", "title", "done"}` |

Lessons repeat every week. Deleting a subject soft-deletes its lessons; its homework stays as ordinary tasks.
"Add homework" on a lesson sets the due date to the subject's next lesson day after today (noon, like every due date).


Every synced record has:

| Field | Meaning |
|---|---|
| `id` | 15 chars `[a-z0-9]`, generated **on the device** so records can be created offline |
| `updated` | Server autodate, the sync cursor |
| `deleted` | Date or empty. Set instead of deleting, so other devices learn about the delete |

## Local store (per device)

```
records(collection, id, json, server_known)   -- JSON exactly as PocketBase returns it
outbox(seq, collection, record_id, payload, file_path, attempts, last_error)
meta(key, value)                              -- cursor.<collection>.updated / .id
```

The UI reads only from `records` and hides rows where `deleted` is set.

## Local edit

1. Merge the changed fields into the record's JSON in `records`.
2. Append `{collection, record_id, payload = changed fields}` to `outbox`.
3. Ask for a sync about 1 s later (edits in quick succession share one round trip).

Delete = an edit with `deleted = now`. Exception: a record that never reached the
server (`server_known = 0`) is removed locally along with its outbox rows.

## Sync round (push, then pull)

**Push.** For each outbox row in `seq` order:

* `PATCH /api/collections/{c}/records/{id}` with the payload.
  On 404, `POST /api/collections/{c}/records` with the payload plus `id`.
* Files: same, as `multipart/form-data` with the bytes in field `file`.
* Success: delete the outbox row. If no later outbox row exists for this record,
  store the server's reply in `records` (`server_known = 1`).
* Network error: stop pushing, end the round as *offline*.
* 401/403: drop the token, ask to sign in. Local data and outbox stay.
* Other 4xx: count an attempt; after 5, drop the row and show the error.

**Pull.** For each collection:

```
GET /api/collections/{c}/records
    ?sort=updated,id&perPage=500&skipTotal=1
    &filter=(updated > 'U' || (updated = 'U' && id > 'I'))   -- omitted on first sync
```

For every item: if the record has rows in `outbox`, skip it (our unsent edit wins
locally and reaches the server next push); otherwise store it. Advance the cursor
`(U, I)` to the last item. Repeat while a page comes back full.

**Triggers.** App start, app becoming active, after local edits, every 60 s, and every
realtime (SSE) event on `{c}/*`. Realtime is only a "pull now" signal.

**Conflicts.** Last write to reach the server wins, per record. Fine for one person
on two devices; per-field merge can come later.

**Known gap.** Two writes inside the same millisecond that commit out of order can
be skipped by the cursor. Negligible for one user; "Download everything again"
in Settings resets the cursors.

## Files (drive)

* Metadata syncs like any record. Bytes download on demand to
  `Caches/Storm/files/<recordId>/<storedName>` and stay cached.
* New uploads are copied to `Application Support/Storm/pending-uploads/<recordId>/`
  first, so they survive restarts and offline periods; after upload the copy
  becomes the cached file.
* Folders are `folders` records (`path` like `/school/notes`) plus any path a file
  uses. A file's place is its `folderPath`. No unique index on `path`: a soft-deleted
  folder still holds its path, and a unique index would block making it again.

## Events and recurrence

* Stored as UTC instants plus the `timezone` the event was created in.
* `recurrence` keeps Hub's JSON: `{frequency: none|daily|weekly|monthly, interval, endDate}`.
* Expansion: occurrence *n* = `start + n × interval × unit`, computed **from the first
  start each time** in the device's calendar (so a 09:00 event stays at 09:00 across
  daylight-saving changes, and 31 Jan monthly → 28 Feb → 31 Mar).
  This differs slightly from Hub, which stepped cumulatively (31 Jan → 28 Feb → 28 Mar).
* All-day events run from local midnight to 23:59:59 on the last day.
* `exceptions`: JSON array of skipped occurrence dates (`yyyy-MM-dd`, local to the
  event). Occurrences on those days are not shown. Clients must keep the field when
  they save an event without touching it (send only changed fields).
* Reminders are minutes before start; each device schedules its own local notifications.

Planned for v2: RRULE strings, edited (moved) single occurrences, expanding in the
event's own `timezone`.

## Tasks

* `due` is a date stored at **local noon**, so it shows on the same day in any
  nearby time zone. This stays true with a due time: `due` is always the day.
* `dueTime` (optional, migration `1766100000_storm_task_time.js`): text `"HH:mm"`, local wall
  clock, empty = no time. The task is due at that time on the `due` day. Clients clear it when the
  due date is cleared. Older clients ignore it and still show the day.
* `reminders` (same migration): JSON array of minutes before `dueTime` (0 = at the time).
  Empty = remind at the time. Only used when `dueTime` is set. A task with a due time gets these
  notifications **instead of** the morning "due today" one. A repeating task's next copy keeps
  `dueTime` and `reminders`.
* `recurrence` (optional, migration `1766000000_storm_task_repeat.js`): same JSON as
  events. A repeating task is one ordinary record. **Ticking it off** (from any client:
  list, editor, widget, notification, watch) does two things: the done task is saved with
  `completed: true` and `recurrence: null` (it stays as history, and un-ticking it can't
  spawn a second copy), and a **new task** is created with the same title, notes,
  priority, project, subject, steps (all unticked) and rule.
  Next due day = old due day (today if none) + *n* × interval × unit, smallest *n* ≥ 1
  that is not before today (a daily task forgotten for a week comes back today, once).
  Counted from the old due day each time, so 31 Jan monthly → 28 Feb. No next task once
  past `endDate`. Code: Android `core/TaskRepeat.kt`, Mac `Storm/Calendar/TaskRepeat.swift`.
