# SSD Pety

A small macOS menu bar app that logs every external drive your team plugs in: its name, all its folders (with sizes and dates), and when and on which Mac it was last plugged in. Everyone's Macs sync through a free server you host yourself, so you can browse and search every drive's folders even when the drive is in a drawer.

- **mac/** – the app (Swift, SwiftUI, macOS 26 or later)
- **server/** – the sync server (Go and PocketBase, runs in Docker)
- **docs/API.md** – the server API, for scripts or an AI tool connected later

## How it works

- When a drive is plugged in, the app lists its folders (folders only, every level, with totals of what's inside) in the background, at low priority.
- While the drive stays plugged in, macOS tells the app when folders change (FSEvents). The app updates within about 15 seconds (up to a minute on battery). Nothing polls.
- Each plug-in runs a quick catch-up scan. Folders whose modified date hasn't changed are reused from last time. A full rescan runs once a week, on power only.
- Everything is saved on the Mac first and sent to the server when it can be reached, so working offline is fine.
- A drive stays "plugged in" while its Mac sleeps. It only counts as unplugged when it's ejected or pulled out.
- Never tracked: SD and camera cards, Time Machine disks, disk images, network and internal disks, and any drive you mark "Never Track".

## 1. Run the server (Windows PC with Docker Desktop now, UGREEN NAS later)

1. Install [Docker Desktop](https://www.docker.com/products/docker-desktop/).
2. Copy the `server` folder to the PC.
3. In that folder, copy `.env.example` to `.env` and set `TEAM_KEY` to a long random phrase. Everyone on the team uses this key once, to connect their Mac.
4. In a terminal in that folder, run:

   ```
   docker compose up -d --build
   ```

5. Check it works: open `http://localhost:8090/api/catalog/health` on the PC.

The data lives in `server/pb_data`. To back it up, copy that folder (or use the PocketBase admin's backups).

**Admin screen:** open `http://<pc>:8090/_/` and create the admin account the first time. Under **devices** you can see every Mac and switch **revoked** on to cut one off.

### Reaching the server from outside the studio

Install [Tailscale](https://tailscale.com) (free for small teams) on the server PC and on each Mac. Then use the PC's Tailscale name or address as the server address, e.g. `studio-pc:8090`. Tailscale encrypts the traffic, and nothing is opened to the internet.

### Checking from a phone (no Tailscale on the phone)

The server has a small read-only page for phones: what's plugged in where, every drive's space, and the same search as the Mac app. It shows folders only, never file names, and nothing can be changed from it.

1. In the server's `.env`, set `PHONE_PIN` to 6 or more digits, then run `docker compose up -d --build`. The page is now on port 8091 (try `http://localhost:8091` on the PC).
2. In the [Tailscale admin](https://login.tailscale.com/admin/dns), turn on **HTTPS certificates**, and allow **Funnel** for the PC (Access controls; the first `tailscale funnel` run offers a link that does it for you).
3. On the PC, in a terminal, run:

   ```
   tailscale funnel --bg 8091
   ```

   It prints the public address, e.g. `https://homeserver.tail8ea2d2.ts.net/`. Only the phone page is published: sync (8090) and the admin screen stay private to the tailnet. `tailscale funnel status` shows it; `tailscale funnel --https=443 off` turns it off.

Each phone opens that link and enters the PIN once; it's remembered for 6 months. Changing the PIN signs every phone out. After 10 wrong PINs in 15 minutes the page refuses all PINs for a while.

**A shorter link (all free):**

- Rename the PC to `pety` in the Tailscale admin (Machines › ⋯ › Edit machine name), and on the DNS page pick a **tailnet name** you can remember (a "fun name" like `cat-crocodile.ts.net`). The link becomes `https://pety.cat-crocodile.ts.net`.
- Or make a short link to it at [is.gd](https://is.gd), e.g. `is.gd/ourpety`.
- On the phone, open the page and choose **Add to Home Screen**. It then opens like an app. (On iPhone a home-screen app keeps its own sign-in, so enter the PIN once more there.)

### Moving to the UGREEN NAS later

1. On the NAS, install Docker (UGREEN's Docker app) and Tailscale.
2. Stop the server on the PC (`docker compose down`) and copy the whole `server` folder, including `pb_data` and `.env`, to the NAS.
3. Run `docker compose up -d --build` on the NAS (or import `docker-compose.yml` as a project in UGREEN's Docker app).
4. On each Mac, open Settings › Server and connect to the NAS address with the same team key.

## 2. Build the Mac app

You need Xcode 26 or later, on a Mac with Apple silicon.

```
cd mac
./scripts/build-app.sh --install
```

This builds `mac/build/SSD Pety.app` and copies it to Applications. Run the tests with `swift test`.

### Giving the app to the team

There's no Apple Developer account, so the app is signed "ad hoc". Zip `SSD Pety.app` and send it. On each Mac:

1. Drag it into Applications.
2. Run this once in Terminal, so macOS doesn't block it:

   ```
   xattr -dr com.apple.quarantine "/Applications/SSD Pety.app"
   ```

3. Open it. Enter the server address and team key. The first time a drive is plugged in, macOS asks whether SSD Pety may access removable volumes: click **Allow**.

### Sending out a new version

After the team has the app once, new versions go through your own server.

```
cd mac
SERVER=studio-pc:8090 ./scripts/release.sh 1.1.0 "Eject from the menu bar
New app icon"
```

The script asks for the team key (or reads `TEAM_KEY`), sets the version and the next build number in `Resources/Info.plist`, builds the app, and uploads it with the notes, one change per line. If `SERVER` is left out, it uses the server this Mac is connected to. Commit `Info.plist` afterwards. The server keeps the three newest versions in `pb_data/releases`.

Each Mac checks at launch and every four hours (or with **Settings › About › Check now**). The menu bar then shows **SSD Pety 1.1 is ready** with **Update** and **What’s new**. One click downloads it, checks it, replaces the app in Applications and reopens it in about ten seconds. There's no password and no `xattr` step. If a drive is being indexed or ejected, the update waits until that's done. Because the app is signed ad hoc, macOS may ask again for access to removable volumes after an update: click **Allow**.

## Using it

- **Menu bar:** search, what's plugged in now, and recent drives.
- **Dashboard:** Overview, All Drives, Clean Up, and the six most recent drives. ⌘K searches every folder on every drive. ⌘[ and ⌘] go back and forward.
- **Search** ignores word order, forgives typos and understands messy names (`ClientX_FinalCut-v3_240312`). Filters: `ssd:14`, `size:>100gb`, `added:2024-03`, `plugged`.
- **Overview:** totals, up to five drives plugged in now and five recently plugged in, and **Find space**: pick how much you need (150 GB by default) to see the three best drives with room, or all of them. Click **Could be freed** for what makes up that total.
- **Settings › About:** version, updates (check now, or turn automatic checks off), this Mac's name, the server, and where the catalog is.
- **Clean Up:** a summary of what could be freed (deletion list, duplicates, cache and proxies, by drive), then old folders, duplicates across drives, cache and proxies, finished projects, largest and empty folders. Anyone can mark folders Keep or Delete. Folders marked Delete are moved to the drive's Trash only on a Mac the drive is plugged into, after you confirm.

## Where the data is on each Mac

`~/Library/Application Support/SSD Catalog/` (the app's old name, kept so no data had to move) holds the settings (`config.json`), the catalog, each drive's folder list, and the queue of changes waiting to sync.
