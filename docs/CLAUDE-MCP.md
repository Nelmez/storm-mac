# Storm for Claude (MCP)

Claude can read and change Storm tasks and events through an MCP endpoint that
runs **inside PocketBase** as a JS hook, so there is nothing extra to install or keep running.
Edits it makes are ordinary record saves: they bump `updated`, fire realtime events,
and sync to the phone, watch and Mac like any other edit.

## Files

| On the Mac | What |
|---|---|
| `~/StormServer/pb_hooks/storm_mcp.pb.js` | Registers `POST /mcp` |
| `~/StormServer/pb_hooks/storm_mcp_lib.js` | The tools (copy of `server/pb_hooks/`) |
| `~/StormServer/storm_mcp.json` | `{"token": "...", "timezone": "Europe/Warsaw"}`. No file = endpoint off (404) |
| `~/StormServer/storm_mcp_token.txt` | Same token, to copy into Claude |

Make a token: `openssl rand -hex 32`. Restart PocketBase once after creating `pb_hooks/`
(`launchctl kickstart -k gui/$(id -u)/app.storm.pocketbase`); later edits reload by themselves.

## Protocol

MCP Streamable HTTP, stateless: every `POST /mcp` gets a JSON reply (no SSE, no session id).
Auth is a static header, `Authorization: Bearer <token>`, compared in constant time.
Wrong or missing token: `401`.

Claude apps that can't add a header (the Android app's connector form) can use
`POST /mcp/<token>` instead: the token is the last part of the URL. A wrong token there
answers `404`, so the client doesn't try an OAuth sign-in.

## Tools

`list_tasks`, `create_task`, `update_task` (fields, done/undone, subtasks), `delete_task`,
`list_events` (repeating events expanded per occurrence), `get_event`, `create_event`,
`update_event` (incl. `skip_dates` = `exceptions`), `delete_event`, `list_projects`,
`create_project`, `get_timetable`.

Dates in and out are local to the Mac (`yyyy-MM-dd`, `yyyy-MM-ddTHH:mm`). Storage follows
`SYNC-SPEC.md`: task `due` at local noon, all-day events 00:00 to 23:59:59, soft deletes,
recurrence expanded from the first start (same as both apps).

## Reaching it from claude.ai

Claude's connectors call from Anthropic's cloud, so the endpoint needs a public HTTPS URL.
Tailscale Funnel exposes **only** `/mcp`, on its own port, leaving the rest of PocketBase
private to the tailnet:

```
tailscale funnel --bg --https=8443 --set-path=/mcp http://127.0.0.1:8090/mcp
```

Connector URL: `https://storm-mac.tail04c4a3.ts.net:8443/mcp`, with a request header
`Authorization` = `Bearer <token>`; or, with no header, `https://storm-mac.tail04c4a3.ts.net:8443/mcp/<token>`. It only works while the Mac is awake and online.

Turn it off: `tailscale funnel --https=8443 --set-path=/mcp off` (or `tailscale funnel reset`
to drop every Funnel). New token: edit `storm_mcp.json` and update the connector.
