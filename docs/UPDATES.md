# Storm auto-update contract (Mac and Android)

Both apps update themselves from **GitHub Releases** of their own repository (public, so no token is needed).

| | Mac | Android |
|---|---|---|
| Repository | `Nelmez/storm-mac` | `Nelmez/storm-android` |
| Tag | `vX.Y.Z` (X.Y.Z numeric) | `v0.1.<run number>` |
| Asset | `Storm-X.Y.Z.zip` (contains `Storm.app`) + `Storm-X.Y.Z.zip.sha256` | `storm-debug.apk` |
| Built by | `.github/workflows/release.yml` (macOS runner), on a `v*` tag or a manual run | the Android thread's workflow |
| "Newer" test | numeric compare of the tag against the app's `CFBundleShortVersionString` | run number vs `versionCode` |

## Private repository access (optional)

Only needed if the repo is made private; public repos need no token. Each app has one Settings field for it:

* Create a **fine-grained personal access token** at
  <https://github.com/settings/personal-access-tokens/new>.
  Repository access: only `storm-mac` and `storm-android`.
  Permissions: **Contents: Read-only** (nothing else). Expiry: up to 1 year; the apps show a
  clear message when GitHub answers 401, then you make a new one.
* Paste it into Settings → Updates on the Mac and into the Android app. One token can cover both repos.
* The Mac app keeps it in a 0600 file in its own sandbox folder (not the Keychain, which
  prompted for the Mac password on every unsigned rebuild). Android should use encrypted
  storage (Keystore-backed).

Calls (the same on both platforms):

1. `GET https://api.github.com/repos/{repo}/releases/latest` with
   `Authorization: Bearer <token>`, `Accept: application/vnd.github+json`,
   `X-GitHub-Api-Version: 2022-11-28`. Drafts and pre-releases are never returned.
   A **404** with no token means "private repo, add a token".
2. Download an asset with `GET /repos/{repo}/releases/assets/{id}` and
   `Accept: application/octet-stream`. GitHub answers with a redirect to a signed
   storage URL. **Drop the `Authorization` header on that redirect** (the storage host
   refuses requests that carry two kinds of credentials).
3. Verify `SHA-256` against `Storm-X.Y.Z.zip.sha256` when present.

## Mac install step

Storm stays in the App Sandbox. The catch: macOS quarantines everything a sandboxed app
writes, and an app signed without an Apple Developer ID is then refused at launch
("Security policy would not allow process"). So the install is done by a small helper app,
`StormUpdater.app`, embedded in `Storm.app/Contents/Library/Helpers/`:

1. The updater unzips the new app into a hidden folder next to the installed one
   (`~/Applications/.StormUpdate-<id>/Storm.app`; sandbox exception in `Storm.entitlements`).
2. "Restart to update" launches the helper through LaunchServices (so it is **not** sandboxed)
   with the installed path, the new app's path and Storm's process id, then Storm quits.
3. The helper waits for Storm to exit, runs `xattr -dr com.apple.quarantine` on the new app,
   renames the old app aside, moves the new one in, reopens Storm and deletes the old copy.
   On any failure it puts the old app back, reopens it and shows a notification.
   Its log is `~/Library/Logs/StormUpdater.log`.

Works when Storm is installed in `/Applications` or `~/Applications`. Anywhere else, the new
app is put in Downloads with instructions. Moving from 0.2.x (no helper) to 0.3.0 is a
one-time manual install (build locally, or `xattr -dr com.apple.quarantine` a downloaded copy).

Because the app is signed ad hoc (no paid Apple account), a zip downloaded through a browser
gets quarantined too: use the same `xattr` command once on the first install.

## Releasing

* Mac: Actions tab → **Release Mac app** → Run workflow → type `0.2.1`; or
  `git tag v0.2.1 && git push origin v0.2.1`.
* Cost: public repos are free and unlimited. If private: 2,000 free minutes a month, macOS counts 10x, so about 4 releases
  of ~5 minutes each use 200 of the macOS-equivalent minutes. Still 0 PLN.
