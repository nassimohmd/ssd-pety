package catalog

import (
	"bytes"
	"compress/gzip"
	"encoding/json"
	"errors"
	"io"
	"time"

	"github.com/pocketbase/dbx"
	"github.com/pocketbase/pocketbase/core"
)

// Drive is one tracked volume, as the Mac app sees it.
type Drive struct {
	ID          string `db:"id" json:"id"`
	Name        string `db:"name" json:"name"`
	VolumeUUID  string `db:"volume_uuid" json:"volumeUUID"`
	HWSerial    string `db:"hw_serial" json:"hwSerial"`
	FSType      string `db:"fs_type" json:"fsType"`
	Capacity    int64  `db:"capacity" json:"capacity"`
	Used        int64  `db:"used" json:"used"`
	State       string `db:"state" json:"state"` // "plugged" | "unplugged"
	DeviceID    string `db:"device_id" json:"deviceId"`
	DeviceName  string `db:"device_name" json:"deviceName"`
	PluggedAt   int64  `db:"plugged_at" json:"pluggedAt"`
	LastSeenAt  int64  `db:"last_seen_at" json:"lastSeenAt"`
	IndexedAt   int64  `db:"indexed_at" json:"indexedAt"`
	Revision    int64  `db:"revision" json:"revision"`
	FolderCount int64  `db:"folder_count" json:"folderCount"`
	Ignored     bool   `db:"ignored" json:"ignored"`
	Seq         int64  `db:"seq" json:"seq"`
}

// DriveInfo is what a Mac reports about a mounted volume.
type DriveInfo struct {
	Name       string `json:"name"`
	VolumeUUID string `json:"volumeUUID"`
	HWSerial   string `json:"hwSerial"`
	FSType     string `json:"fsType"`
	Capacity   int64  `json:"capacity"`
	Used       int64  `json:"used"`
}

// Mark is a review decision on a folder: "delete" (on the deletion list),
// "keep" (hide from clean-up suggestions) or "none" (decision removed).
type Mark struct {
	DriveID  string `db:"drive_id" json:"driveId"`
	Path     string `db:"path" json:"path"`
	Action   string `db:"action" json:"action"`
	Size     int64  `db:"size" json:"size"`
	ByDevice string `db:"by_device" json:"byDevice"`
	ByName   string `db:"by_name" json:"byName"`
	At       int64  `db:"at" json:"at"`
	Seq      int64  `db:"seq" json:"seq"`
}

// Device is a registered Mac, without its secret.
type Device struct {
	ID         string `json:"id"`
	Name       string `json:"name"`
	UserName   string `json:"userName"`
	State      string `json:"state"` // "awake" | "asleep"
	LastSeenAt int64  `json:"lastSeenAt"`
	Revoked    bool   `json:"revoked"`
}

// Changes is the answer to a sync pull.
type Changes struct {
	Seq        int64    `json:"seq"`
	ServerTime int64    `json:"serverTime"`
	Drives     []Drive  `json:"drives"`
	Marks      []Mark   `json:"marks"`
	Devices    []Device `json:"devices"`
}

var errNotFound = errors.New("not found")

func now() int64 { return time.Now().Unix() }

func getDrive(db dbx.Builder, id string) (*Drive, error) {
	d := &Drive{}
	err := db.NewQuery(`SELECT * FROM catalog_drives WHERE id = {:id}`).Bind(dbx.Params{"id": id}).One(d)
	if err != nil {
		return nil, errNotFound
	}
	return d, nil
}

func addEvent(db dbx.Builder, driveID string, dev *Device, kind string, at int64) error {
	_, err := db.NewQuery(`INSERT INTO catalog_events (drive_id, device_id, device_name, kind, at) VALUES ({:d}, {:dev}, {:name}, {:k}, {:at})`).
		Bind(dbx.Params{"d": driveID, "dev": dev.ID, "name": dev.Name, "k": kind, "at": at}).Execute()
	return err
}

// upsertDriveInfo writes the reported volume details, creating the drive if new.
func upsertDriveInfo(db dbx.Builder, id string, info DriveInfo, seq int64) error {
	_, err := db.NewQuery(`INSERT INTO catalog_drives (id, name, volume_uuid, hw_serial, fs_type, capacity, used, seq)
		VALUES ({:id}, {:name}, {:uuid}, {:serial}, {:fs}, {:cap}, {:used}, {:seq})
		ON CONFLICT(id) DO UPDATE SET name = excluded.name, volume_uuid = excluded.volume_uuid,
			hw_serial = CASE WHEN excluded.hw_serial != '' THEN excluded.hw_serial ELSE catalog_drives.hw_serial END,
			fs_type = excluded.fs_type, capacity = excluded.capacity, used = excluded.used, seq = excluded.seq`).
		Bind(dbx.Params{"id": id, "name": info.Name, "uuid": info.VolumeUUID, "serial": info.HWSerial, "fs": info.FSType,
			"cap": info.Capacity, "used": info.Used, "seq": seq}).Execute()
	return err
}

// MountDrive records that a drive was plugged into a Mac.
func MountDrive(app core.App, id string, info DriveInfo, dev *Device, at int64) (*Drive, error) {
	if at <= 0 {
		at = now()
	}
	var out *Drive
	err := app.RunInTransaction(func(tx core.App) error {
		seq, err := nextSeq(tx.DB())
		if err != nil {
			return err
		}
		if err := upsertDriveInfo(tx.DB(), id, info, seq); err != nil {
			return err
		}
		if _, err := tx.DB().NewQuery(`UPDATE catalog_drives SET state = 'plugged', device_id = {:dev}, device_name = {:name},
			plugged_at = {:at}, last_seen_at = {:at} WHERE id = {:id}`).
			Bind(dbx.Params{"id": id, "dev": dev.ID, "name": dev.Name, "at": at}).Execute(); err != nil {
			return err
		}
		if err := addEvent(tx.DB(), id, dev, "plugged", at); err != nil {
			return err
		}
		out, err = getDrive(tx.DB(), id)
		return err
	})
	return out, err
}

// UnmountDrive records that a drive was ejected or unplugged. A drive only
// counts as unplugged when its own Mac says so, so a sleeping Mac keeps its
// drives "plugged".
func UnmountDrive(app core.App, id string, used int64, dev *Device, at int64) (*Drive, error) {
	if at <= 0 {
		at = now()
	}
	var out *Drive
	err := app.RunInTransaction(func(tx core.App) error {
		d, err := getDrive(tx.DB(), id)
		if err != nil {
			return err
		}
		// Ignore a stale unplug if another Mac has plugged the drive in since.
		if d.State == "plugged" && d.DeviceID != dev.ID && d.PluggedAt > at {
			out = d
			return nil
		}
		seq, err := nextSeq(tx.DB())
		if err != nil {
			return err
		}
		if used <= 0 {
			used = d.Used
		}
		if _, err := tx.DB().NewQuery(`UPDATE catalog_drives SET state = 'unplugged', last_seen_at = {:at}, used = {:used}, seq = {:seq} WHERE id = {:id}`).
			Bind(dbx.Params{"id": id, "at": at, "used": used, "seq": seq}).Execute(); err != nil {
			return err
		}
		if err := addEvent(tx.DB(), id, dev, "unplugged", at); err != nil {
			return err
		}
		out, err = getDrive(tx.DB(), id)
		return err
	})
	return out, err
}

// Snapshot is a full folder list for one drive, as produced by a scan. Folders
// are kept opaque (raw JSON) so the server never has to change when the Mac
// app adds a folder field.
type Snapshot struct {
	Drive     DriveInfo         `json:"drive"`
	ScannedAt int64             `json:"scannedAt"`
	Folders   []json.RawMessage `json:"folders"`
}

// PutSnapshot replaces a drive's folder list and bumps its revision.
func PutSnapshot(app core.App, id string, snap Snapshot, dev *Device) (*Drive, error) {
	folders := snap.Folders
	if folders == nil {
		folders = []json.RawMessage{}
	}
	var buf bytes.Buffer
	zw := gzip.NewWriter(&buf)
	if err := json.NewEncoder(zw).Encode(folders); err != nil {
		return nil, err
	}
	if err := zw.Close(); err != nil {
		return nil, err
	}
	at := snap.ScannedAt
	if at <= 0 {
		at = now()
	}
	var out *Drive
	err := app.RunInTransaction(func(tx core.App) error {
		seq, err := nextSeq(tx.DB())
		if err != nil {
			return err
		}
		if err := upsertDriveInfo(tx.DB(), id, snap.Drive, seq); err != nil {
			return err
		}
		if _, err := tx.DB().NewQuery(`UPDATE catalog_drives SET revision = revision + 1, indexed_at = {:at},
			folder_count = {:n}, last_seen_at = MAX(last_seen_at, {:at}) WHERE id = {:id}`).
			Bind(dbx.Params{"id": id, "at": at, "n": len(folders)}).Execute(); err != nil {
			return err
		}
		d, err := getDrive(tx.DB(), id)
		if err != nil {
			return err
		}
		if _, err := tx.DB().NewQuery(`INSERT INTO catalog_folders (drive_id, revision, data) VALUES ({:id}, {:rev}, {:data})
			ON CONFLICT(drive_id) DO UPDATE SET revision = excluded.revision, data = excluded.data`).
			Bind(dbx.Params{"id": id, "rev": d.Revision, "data": buf.Bytes()}).Execute(); err != nil {
			return err
		}
		if err := addEvent(tx.DB(), id, dev, "indexed", at); err != nil {
			return err
		}
		out = d
		return nil
	})
	return out, err
}

// FolderBlob returns the gzip-compressed JSON array of a drive's folders.
func FolderBlob(app core.App, id string) (revision int64, gz []byte, err error) {
	row := struct {
		Revision int64  `db:"revision"`
		Data     []byte `db:"data"`
	}{}
	if err := app.DB().NewQuery(`SELECT revision, data FROM catalog_folders WHERE drive_id = {:id}`).Bind(dbx.Params{"id": id}).One(&row); err != nil {
		return 0, nil, errNotFound
	}
	return row.Revision, row.Data, nil
}

// DecodeFoldersRaw unpacks a folder blob into its JSON array.
func DecodeFoldersRaw(gz []byte) ([]byte, error) {
	zr, err := gzip.NewReader(bytes.NewReader(gz))
	if err != nil {
		return nil, err
	}
	return io.ReadAll(zr)
}

// DecodeFolders unpacks a folder blob (used by tests and future tools).
func DecodeFolders(gz []byte) ([]map[string]any, error) {
	raw, err := DecodeFoldersRaw(gz)
	if err != nil {
		return nil, err
	}
	var out []map[string]any
	return out, json.Unmarshal(raw, &out)
}

// PutMark records a review decision on a folder.
func PutMark(app core.App, m Mark, dev *Device) (*Mark, error) {
	switch m.Action {
	case "delete", "keep", "none":
	default:
		return nil, errors.New("action must be delete, keep or none")
	}
	if m.DriveID == "" || m.Path == "" {
		return nil, errors.New("driveId and path are required")
	}
	m.ByDevice, m.ByName, m.At = dev.ID, dev.Name, now()
	err := app.RunInTransaction(func(tx core.App) error {
		seq, err := nextSeq(tx.DB())
		if err != nil {
			return err
		}
		m.Seq = seq
		_, err = tx.DB().NewQuery(`INSERT INTO catalog_marks (drive_id, path, action, size, by_device, by_name, at, seq)
			VALUES ({:d}, {:p}, {:a}, {:s}, {:bd}, {:bn}, {:at}, {:seq})
			ON CONFLICT(drive_id, path) DO UPDATE SET action = excluded.action, size = excluded.size,
				by_device = excluded.by_device, by_name = excluded.by_name, at = excluded.at, seq = excluded.seq`).
			Bind(dbx.Params{"d": m.DriveID, "p": m.Path, "a": m.Action, "s": m.Size, "bd": m.ByDevice, "bn": m.ByName, "at": m.At, "seq": seq}).Execute()
		return err
	})
	return &m, err
}

// SetIgnored marks a drive as "never track" for every Mac.
func SetIgnored(app core.App, id string, ignored bool) (*Drive, error) {
	var out *Drive
	err := app.RunInTransaction(func(tx core.App) error {
		if _, err := getDrive(tx.DB(), id); err != nil {
			if _, err := tx.DB().NewQuery(`INSERT INTO catalog_drives (id) VALUES ({:id})`).Bind(dbx.Params{"id": id}).Execute(); err != nil {
				return err
			}
		}
		seq, err := nextSeq(tx.DB())
		if err != nil {
			return err
		}
		if _, err := tx.DB().NewQuery(`UPDATE catalog_drives SET ignored = {:ig}, seq = {:seq} WHERE id = {:id}`).
			Bind(dbx.Params{"id": id, "ig": ignored, "seq": seq}).Execute(); err != nil {
			return err
		}
		out, err = getDrive(tx.DB(), id)
		return err
	})
	return out, err
}

// ChangesSince returns everything that changed after seq, plus all devices.
func ChangesSince(app core.App, since int64) (*Changes, error) {
	c := &Changes{Drives: []Drive{}, Marks: []Mark{}, Devices: []Device{}, ServerTime: now()}
	seq, err := currentSeq(app.DB())
	if err != nil {
		return nil, err
	}
	c.Seq = seq
	if err := app.DB().NewQuery(`SELECT * FROM catalog_drives WHERE seq > {:s} ORDER BY seq`).Bind(dbx.Params{"s": since}).All(&c.Drives); err != nil {
		return nil, err
	}
	if err := app.DB().NewQuery(`SELECT * FROM catalog_marks WHERE seq > {:s} ORDER BY seq`).Bind(dbx.Params{"s": since}).All(&c.Marks); err != nil {
		return nil, err
	}
	recs, err := app.FindAllRecords(DevicesCollection)
	if err != nil {
		return nil, err
	}
	for _, r := range recs {
		c.Devices = append(c.Devices, deviceFromRecord(r))
	}
	return c, nil
}

func deviceFromRecord(r *core.Record) Device {
	return Device{
		ID:         r.Id,
		Name:       r.GetString("name"),
		UserName:   r.GetString("user_name"),
		State:      r.GetString("state"),
		LastSeenAt: int64(r.GetInt("last_seen")),
		Revoked:    r.GetBool("revoked"),
	}
}
