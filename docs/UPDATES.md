# Storm auto-update contract (Mac and Android)

Both apps update themselves from **GitHub Releases** of their own private repository.

| | Mac | Android |
|---|---|---|
| Repository | `Nelmez/storm-mac` | `Nelmez/storm-android` |
| Tag | `vX.Y.Z` (X.Y.Z numeric) | `v0.1.<run number>` |
| Asset | `Storm-X.Y.Z.zip` (contains `Storm.app`) + `Storm-X.Y.Z.zip.sha256` | `storm-debug.apk` |
| Built by | `.github/workflows/release.yml` (macOS runner), on a `v*` tag or a manual run | the Android thread's workflow |
| "Newer" test | numeric compare of the tag against the app's `CFBundleShortVersionString` | run number vs `versionCode` |

## Private repository access

A private repo's releases need a token. Each app has one Settings field for it:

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

The app unzips to a temp folder, checks the bundle id and that the version is newer, then
the "Restart to update" button replaces the running `Storm.app` and reopens it. This works
when Storm is installed in `/Applications` or `~/Applications` (sandbox exception in
`Storm.entitlements`). If macOS refuses (App Management privacy setting) or the app sits
somewhere read-only, the new app is put in Downloads and revealed in Finder instead.

Because the app is signed ad hoc (no paid Apple account), a zip downloaded through a
browser gets macOS's quarantine flag and needs right-click → Open the first time. The
in-app updater downloads without that flag, so updates after the first install are seamless.

## Releasing

* Mac: Actions tab → **Release Mac app** → Run workflow → type `0.2.1`; or
  `git tag v0.2.1 && git push origin v0.2.1`.
* Cost: private repos get 2,000 free minutes a month, macOS counts 10x, so about 4 releases
  of ~5 minutes each use 200 of the macOS-equivalent minutes. Still 0 PLN.
