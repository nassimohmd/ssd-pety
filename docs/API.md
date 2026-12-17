# Sync server API

Base URL: `http://<server>:8090/api/catalog`. Every endpoint except `/health` and `/register` needs `Authorization: Bearer <device token>`. Times are Unix seconds. Sizes are bytes.

This API is also the intended way to connect other tools later (for example an MCP server that answers questions about the catalog). Read-only tools only need `GET /changes` and `GET /drives/{id}/folders`.

## Devices

`POST /register` – `{ "teamKey", "name", "userName", "machineId" }` returns `{ "deviceId", "token" }`. Registering the same `machineId` again reuses its device. Revoke a device in the PocketBase admin (`/_/`, collection **devices**, switch **revoked** on).

`POST /heartbeat` – `{ "state": "awake" | "asleep" }`. Any authenticated request marks the device awake.

## Drives

`POST /drives/{id}/mount` – `{ name, volumeUUID, hwSerial, fsType, capacity, used, at }`. Marks the drive plugged into the calling device.

`POST /drives/{id}/unmount` – `{ used, at }`. Ignored if another device plugged the drive in later.

`PUT /drives/{id}/snapshot` – the drive's full folder list:

```json
{ "drive": { "name": "SSD 14", ... }, "scannedAt": 1765700000, "folders": [ FolderRecord, ... ] }
```

The body may be sent with `Content-Encoding: gzip` or `deflate`. Returns the drive with its new `revision`.

`GET /drives/{id}/folders` – the latest folder list (a JSON array, served gzip-compressed), with an `X-Revision` header.

`POST /drives/{id}/ignore` – `{ "ignored": true | false }`.

A drive record:

```json
{ "id": "…", "name": "SSD 14", "volumeUUID": "…", "hwSerial": "…", "fsType": "apfs",
  "capacity": 2000000000000, "used": 1870000000000, "state": "plugged",
  "deviceId": "…", "deviceName": "Edit Bay MacBook Pro", "pluggedAt": 0, "lastSeenAt": 0,
  "indexedAt": 0, "revision": 3, "folderCount": 4120, "ignored": false, "seq": 812 }
```

A folder record uses short keys to keep lists small:

| key | meaning |
| --- | --- |
| `p` | path from the drive's root, `/`-separated |
| `s` | size in bytes, including everything below |
| `f` | number of folders below |
| `c`, `ph`, `o` | video clips, photos, other files below |
| `d` | files directly inside |
| `cr`, `ch` | created and changed dates of the folder on the drive (the Mac's clock, not the camera's) |
| `lc` | newest change anywhere below |
| `r` | largest numbered file run inside, e.g. `C0001–C0212` (optional) |

## Review marks

`PUT /marks` – `{ driveId, path, action: "delete" | "keep" | "none", size }`. The server records who marked it and when.

## Changes

`GET /changes?since=<seq>&wait=<seconds>` – everything that changed after `seq`: `{ seq, serverTime, drives: [...], marks: [...], devices: [...] }`. With `wait` (up to 55), the request is held open until something changes, so clients see updates within a second without polling. Start with `since=0` to get everything.

## Updates

`POST /releases?version=1.1.0&build=2&sha256=<hex>` – upload a new version of the Mac app. Needs the team key in `X-Team-Key` (not a device token). The body is the zipped `SSD Pety.app`; the notes go in `X-Release-Notes`, base64-encoded, one change per line. The build must be higher than the current one, and the body must match `sha256`. Used by `mac/scripts/release.sh`.

`GET /releases/latest` – `{ version, build, notes, size, sha256, publishedAt }`, or 404 if nothing was uploaded yet.

`GET /releases/<build>/download` – the zip. The app checks its sha256, its bundle ID and that its build is newer before installing it.

## Phone page

A separate read-only server on port 8091 (`PHONE_ADDR`), only started when `PHONE_PIN` is set (or `PHONE_OPEN=true` for no PIN). It serves the page at `/` and these JSON endpoints. Everything but `/api/status` and `/api/unlock` needs the `pety` cookie, otherwise 401.

`GET /api/status` – `{ pin, unlocked }`: whether a PIN is needed and whether this browser has it.

`POST /api/unlock` – `{ pin }`. Sets the `pety` cookie (HttpOnly, 180 days). Wrong PIN: 401. After 10 wrong PINs in 15 minutes, every try gets 429 until the window passes.

`GET /api/drives` – `{ drives: [{ id, name, state, mac, asleep, pluggedAt, lastSeenAt, indexedAt, capacity, used, folderCount, fsType }], serverTime }`, newest seen first. `mac` is the name of the Mac it is or was last plugged into.

`GET /api/search?q=` – `{ query, total, hits: [{ drive, path, size, changed }], serverTime }`. Same matching as the Mac app (every word must match; small typos allowed), best 60 hits.

`GET /api/folders?drive=<id>&path=<path>` – `{ drive, path, folders: [{ name, path, size, inside, changed }], serverTime }`, the folders directly inside `path` (empty for the top). `inside` is the number of folders directly below.

## Agent connector (MCP)

A read-only [MCP](https://modelcontextprotocol.io) server on the phone page's port, at `/mcp`, only started when `AGENT_KEY` is set (24 characters or more). It speaks Streamable HTTP, statelessly: every request is a `POST` of a JSON-RPC message, answered with JSON. The key goes in `Authorization: Bearer <key>` or in the path, `/mcp/<key>`. A missing or wrong key: 401.

Tools (all read-only):

- `search_folders` – `{ query, limit? }` (default 30, at most 100). The same search as the Mac app. Returns `{ query, total_matches, shown, results: [{ drive, drive_id, path, size, size_bytes, changed, drive_where }] }`.
- `list_drives` – `{ plugged_in_only?, min_free_gb?, not_seen_for_days?, name_contains? }`. Plugged-in drives first, then newest seen. Returns `{ checked_at, count, drives: [{ name, id, plugged_in, where, mac, mac_asleep, plugged_in_at, last_seen, last_indexed, capacity, free, free_bytes, capacity_bytes, percent_used, folders, format }] }`.
- `browse_folder` – `{ drive, path? }`. `drive` is a name (case and spaces ignored, a unique part is enough) or an id. Returns the drive's details and the folders directly inside `path`, largest first (at most 200).

Sizes are decimal, as macOS shows them; times are UTC (RFC 3339).
