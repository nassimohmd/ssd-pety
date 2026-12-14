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
