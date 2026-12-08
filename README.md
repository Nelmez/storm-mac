# Storm for Mac

Native SwiftUI app for Storm: tasks, calendar and drive, stored on this Mac first
and synced with your own PocketBase server. Works offline; changes go up the next
time the server is reachable.

**Status: first working slice, not yet built on a real Mac.** It was written
without access to Xcode, so expect a few compile fixes on the first build.

## What's in this slice

| Area | Works | Not yet |
|---|---|---|
| Sync | Local SQLite copy, outbox, cursor pull, realtime poke, 60 s timer, offline banner | Background sync while the app is closed |
| Tasks | Add (Return), complete, edit, due date, priority, project, Overdue/Today/Upcoming groups | Subtasks, due times |
| Calendar | Month grid, day list, create/edit/delete, daily/weekly/monthly repeat, reminders | Week view, editing one occurrence, RRULE |
| Drive | Folders, upload (button or drag and drop), open, save a copy, rename, move, delete, offline cache | Synced Finder folder, resumable uploads |
| Mac extras | Menu bar quick add, ⌘R to sync | Global hotkey, widgets |

## Requirements

* macOS 14 Sonoma or newer, Xcode 16 or newer (free from the App Store).
* No paid Apple developer account: the project signs with "Sign to Run Locally".
* PocketBase v0.23 or newer, with Hub's collections.

## 1. Set up the server on your Mac

1. Make a folder `~/StormServer` and put the `pocketbase` binary in it
   (if Hub already runs, reuse that folder and binary).
2. Copy `server/pb_migrations/` into it, so you have
   `~/StormServer/pb_migrations/1765150000_storm_sync.js`.
3. Back up `pb_data` first (Time Machine or a copy), then start PocketBase once:
   `cd ~/StormServer && ./pocketbase serve --http=127.0.0.1:8090`.
   The migration runs on start. It adds soft deletes, the sync index, a `folders`
   collection and an events `timezone` field, and turns off public sign-up.
4. If you have no user yet, open http://127.0.0.1:8090/_/ and create one in **users**.
5. Optional, to start it automatically: edit `server/launchd/app.storm.pocketbase.plist`
   (replace `YOU` with your user name), copy it to `~/Library/LaunchAgents/`, then run
   `launchctl load ~/Library/LaunchAgents/app.storm.pocketbase.plist`.

PocketBase listens on 127.0.0.1 only, so nobody on school Wi-Fi can reach it. To let
your phone in later over Tailscale, run `tailscale serve --bg 8090`; that gives an
`https://<your-mac>.<tailnet>.ts.net` address that only your own devices can open.

## 2. Build and run the app

1. Open `Storm.xcodeproj` in Xcode.
2. Pick the **Storm** scheme and **My Mac**, then press ⌘R.
3. Sign in with server `http://127.0.0.1:8090` and your PocketBase user.

If Xcode complains about signing: target **Storm** → Signing & Capabilities →
Team: None, Signing Certificate: Sign to Run Locally.

## Updates

Storm checks its GitHub releases a few seconds after launch and every 6 hours, downloads
a newer version in the background and shows "Restart to update" in the sidebar
(also in Settings → Updates and Storm → Check for Updates…).

* Needs a **read-only GitHub token** only if the repo is private: create a fine-grained token
  at <https://github.com/settings/personal-access-tokens/new> (only this repo, Contents:
  Read-only) and paste it in Settings → Updates.
* Install Storm in `~/Applications` or `/Applications` so it can replace itself. Otherwise
  the new app is put in Downloads for you to drag over the old one.
* To publish a release: Actions tab → **Release Mac app** → Run workflow → version `0.2.1`.
  It builds on a macOS runner and attaches `Storm-0.2.1.zip` and its `.sha256`.
  (`git tag v0.2.1 && git push origin v0.2.1` does the same where tag pushes work.)
* Details and the Android twin: `docs/UPDATES.md`.

## Layout

```
Storm/App        App entry, windows, menu bar extra
Storm/Model      Records (Project, Folder, TaskItem, CalendarEvent, FileItem)
Storm/Store      SQLite wrapper, local database + outbox, AppStore (UI state)
Storm/Sync       PocketBase REST client, sync engine, login token store
Storm/Update     GitHub-release updater
Storm/Calendar   Recurrence expansion (port of Hub's recurrence.ts), reminders
Storm/UI         SwiftUI views
Config           Info.plist (allows http to your server), entitlements (sandbox)
server           PocketBase migration and launchd service
docs/SYNC-SPEC.md  The sync rules Android will follow too
```

## Guesses to confirm

* Due dates are stored at local noon (date only, no time).
* Recurring monthly events keep the original day where possible (31 Jan → 28 Feb → 31 Mar).
* Deleting a recurring event deletes the whole series.
* Public sign-up is off; accounts are made in the PocketBase dashboard.
* No `owner` field: everything on the server belongs to you.
