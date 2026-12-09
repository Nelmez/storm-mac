# Drive extras: photo backup, folder backup, keep offline

Shared rules for the Mac app and the Android app (`DrivePlans.kt` there).

## Server

`server/pb_migrations/1765300000_storm_drive_extras.js` adds to `files`:

| Field | Meaning |
|---|---|
| `size` | bytes |
| `sha256` | hex hash of the bytes; backup skips anything whose hash is already in Drive |
| `takenAt` | when the photo/video was taken (or a backed-up Mac file last changed) |
| `source` | device that backed it up ("Galaxy S25", Mac name); empty for normal uploads |

and gives `file` a `320x320` thumbnail size and a 2 GB limit. Copy it into PocketBase's
`pb_migrations` and restart PocketBase. Apps work without it (no sizes, full images
instead of thumbnails, dedupe by name only).

## Phone photo backup (Android)

* Camera photos (DCIM, not screenshots) and optionally videos and screenshots.
* Stored in Drive at `/Photos/<year>/<month>/<original name>` (month in the phone's time zone).
* WorkManager: hourly and ~1 min after a new photo; Wi-Fi only (default) and charging only options.
* Streams from the gallery with `setRequireOriginal` so the GPS position stays in the photo.
* Dedupe: local ledger (gallery id -> record), then sha256 in Drive, then same name in the same folder.
* Never deletes from the phone; deleting from the phone keeps the backup.

## Mac folder backup

* Folders picked in Photos -> Back up folders (security-scoped bookmarks).
* Copied to `/Mac backup/<folder name>/<relative path>` every 15 minutes and 20 s after launch.
* Ledger `Application Support/Storm/folder-backup.json`: path -> size, mtime, record id, sha256.
  A changed file is re-uploaded into the same record; deleted local files stay in Drive.
* Uploads go straight from the source file, never through the outbox (the outbox moves uploaded
  files into the cache, which must never happen to the user's own files).

## Photos view (both)

Every image/video under `/Photos`, newest first (`takenAt`, else `created`), grouped by month.
Thumbnails: local copy first (gallery thumbnail on the phone, Quick Look on the Mac), else the
server's `?thumb=320x320` for jpg/png/gif/webp.

## Keep offline (both)

* Pin a file, or a folder (covers subfolders). Pins are per device, not synced.
* Pinned bytes: Android `filesDir/offline/<id>/<storedName>`, Mac
  `Application Support/Storm/offline/<id>/<storedName>`. Not purged by the OS cache cleaner.
* After each sync/reload: download missing pinned files (copy from cache if present), delete
  copies that are unpinned or replaced by a newer upload. An unreachable server stops the pass;
  the next sync retries.
