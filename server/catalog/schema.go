package catalog

import (
	"github.com/pocketbase/dbx"
	"github.com/pocketbase/pocketbase/core"
)

// DevicesCollection is a regular PocketBase collection so an admin can see
// registered Macs and revoke one from the PocketBase dashboard.
const DevicesCollection = "devices"

// EnsureSchema creates the devices collection and the catalog tables if they
// are missing. It is safe to run on every start.
func EnsureSchema(app core.App) error {
	if _, err := app.FindCollectionByNameOrId(DevicesCollection); err != nil {
		c := core.NewBaseCollection(DevicesCollection)
		// No API rules: only superusers (the admin UI) can read or edit
		// devices through PocketBase's generic record API.
		c.Fields.Add(
			&core.TextField{Name: "name", Required: true},
			&core.TextField{Name: "user_name"},
			&core.TextField{Name: "machine_id"},
			&core.TextField{Name: "token_hash", Hidden: true},
			&core.BoolField{Name: "revoked"},
			&core.TextField{Name: "state"},
			&core.NumberField{Name: "last_seen", OnlyInt: true},
		)
		c.AddIndex("idx_devices_token", true, "token_hash", "token_hash != ''")
		if err := app.Save(c); err != nil {
			return err
		}
	}

	stmts := []string{
		`CREATE TABLE IF NOT EXISTS catalog_meta (
			key   TEXT PRIMARY KEY,
			value INTEGER NOT NULL DEFAULT 0
		)`,
		`CREATE TABLE IF NOT EXISTS catalog_drives (
			id           TEXT PRIMARY KEY,
			name         TEXT NOT NULL DEFAULT '',
			volume_uuid  TEXT NOT NULL DEFAULT '',
			hw_serial    TEXT NOT NULL DEFAULT '',
			fs_type      TEXT NOT NULL DEFAULT '',
			capacity     INTEGER NOT NULL DEFAULT 0,
			used         INTEGER NOT NULL DEFAULT 0,
			state        TEXT NOT NULL DEFAULT 'unplugged',
			device_id    TEXT NOT NULL DEFAULT '',
			device_name  TEXT NOT NULL DEFAULT '',
			plugged_at   INTEGER NOT NULL DEFAULT 0,
			last_seen_at INTEGER NOT NULL DEFAULT 0,
			indexed_at   INTEGER NOT NULL DEFAULT 0,
			revision     INTEGER NOT NULL DEFAULT 0,
			folder_count INTEGER NOT NULL DEFAULT 0,
			ignored      INTEGER NOT NULL DEFAULT 0,
			seq          INTEGER NOT NULL DEFAULT 0
		)`,
		`CREATE INDEX IF NOT EXISTS idx_catalog_drives_seq ON catalog_drives (seq)`,
		`CREATE TABLE IF NOT EXISTS catalog_folders (
			drive_id TEXT PRIMARY KEY,
			revision INTEGER NOT NULL DEFAULT 0,
			data     BLOB NOT NULL
		)`,
		`CREATE TABLE IF NOT EXISTS catalog_marks (
			drive_id  TEXT NOT NULL,
			path      TEXT NOT NULL,
			action    TEXT NOT NULL,
			size      INTEGER NOT NULL DEFAULT 0,
			by_device TEXT NOT NULL DEFAULT '',
			by_name   TEXT NOT NULL DEFAULT '',
			at        INTEGER NOT NULL DEFAULT 0,
			seq       INTEGER NOT NULL DEFAULT 0,
			PRIMARY KEY (drive_id, path)
		)`,
		`CREATE INDEX IF NOT EXISTS idx_catalog_marks_seq ON catalog_marks (seq)`,
		`CREATE TABLE IF NOT EXISTS catalog_events (
			id          INTEGER PRIMARY KEY AUTOINCREMENT,
			drive_id    TEXT NOT NULL,
			device_id   TEXT NOT NULL DEFAULT '',
			device_name TEXT NOT NULL DEFAULT '',
			kind        TEXT NOT NULL,
			at          INTEGER NOT NULL
		)`,
		`CREATE INDEX IF NOT EXISTS idx_catalog_events_drive ON catalog_events (drive_id, at)`,
	}
	for _, s := range stmts {
		if _, err := app.DB().NewQuery(s).Execute(); err != nil {
			return err
		}
	}
	_, err := app.DB().NewQuery(`INSERT OR IGNORE INTO catalog_meta (key, value) VALUES ('seq', 0)`).Execute()
	return err
}

// nextSeq increments and returns the global change counter. Call it inside a
// transaction together with the write it versions.
func nextSeq(db dbx.Builder) (int64, error) {
	if _, err := db.NewQuery(`UPDATE catalog_meta SET value = value + 1 WHERE key = 'seq'`).Execute(); err != nil {
		return 0, err
	}
	var v int64
	err := db.NewQuery(`SELECT value FROM catalog_meta WHERE key = 'seq'`).Row(&v)
	return v, err
}

func currentSeq(db dbx.Builder) (int64, error) {
	var v int64
	err := db.NewQuery(`SELECT value FROM catalog_meta WHERE key = 'seq'`).Row(&v)
	return v, err
}
