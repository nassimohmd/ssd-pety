package catalog

import (
	"encoding/json"
	"testing"

	"github.com/pocketbase/pocketbase/tests"
)

func TestDriveLifecycle(t *testing.T) {
	app, err := tests.NewTestApp()
	if err != nil {
		t.Fatal(err)
	}
	defer app.Cleanup()
	if err := EnsureSchema(app); err != nil {
		t.Fatal(err)
	}
	// Running it twice must be harmless.
	if err := EnsureSchema(app); err != nil {
		t.Fatal(err)
	}

	mac := &Device{ID: "mac1", Name: "Studio Mac mini"}
	other := &Device{ID: "mac2", Name: "Field MacBook Air"}
	info := DriveInfo{Name: "SSD 14", VolumeUUID: "UUID-1", HWSerial: "SER-1", FSType: "apfs", Capacity: 2_000_000_000_000, Used: 1_570_000_000_000}

	d, err := MountDrive(app, "drive-14", info, mac, 100)
	if err != nil {
		t.Fatal(err)
	}
	if d.State != "plugged" || d.DeviceName != "Studio Mac mini" || d.PluggedAt != 100 {
		t.Fatalf("unexpected drive after mount: %+v", d)
	}

	folders := []json.RawMessage{json.RawMessage(`{"p":"Clients","s":10}`), json.RawMessage(`{"p":"Clients/Dubai","s":5}`)}
	d, err = PutSnapshot(app, "drive-14", Snapshot{Drive: info, ScannedAt: 110, Folders: folders}, mac)
	if err != nil {
		t.Fatal(err)
	}
	if d.Revision != 1 || d.FolderCount != 2 || d.IndexedAt != 110 {
		t.Fatalf("unexpected drive after snapshot: %+v", d)
	}
	rev, gz, err := FolderBlob(app, "drive-14")
	if err != nil || rev != 1 {
		t.Fatalf("blob: rev=%d err=%v", rev, err)
	}
	got, err := DecodeFolders(gz)
	if err != nil || len(got) != 2 || got[1]["p"] != "Clients/Dubai" {
		t.Fatalf("decoded folders: %v %v", got, err)
	}

	// A later plug-in on another Mac wins over a stale unplug from the first.
	if _, err := MountDrive(app, "drive-14", info, other, 200); err != nil {
		t.Fatal(err)
	}
	d, err = UnmountDrive(app, "drive-14", 0, mac, 150)
	if err != nil {
		t.Fatal(err)
	}
	if d.State != "plugged" || d.DeviceID != "mac2" {
		t.Fatalf("stale unplug should be ignored: %+v", d)
	}
	d, err = UnmountDrive(app, "drive-14", 0, other, 300)
	if err != nil || d.State != "unplugged" || d.LastSeenAt != 300 {
		t.Fatalf("unplug: %+v %v", d, err)
	}

	c0, err := ChangesSince(app, 0)
	if err != nil {
		t.Fatal(err)
	}
	if len(c0.Drives) != 1 {
		t.Fatalf("want 1 drive, got %d", len(c0.Drives))
	}

	m, err := PutMark(app, Mark{DriveID: "drive-14", Path: "Clients/Dubai", Action: "delete", Size: 5}, mac)
	if err != nil || m.ByName != "Studio Mac mini" {
		t.Fatalf("mark: %+v %v", m, err)
	}
	if _, err := PutMark(app, Mark{DriveID: "drive-14", Path: "x", Action: "explode"}, mac); err == nil {
		t.Fatal("bad action accepted")
	}
	c1, err := ChangesSince(app, c0.Seq)
	if err != nil {
		t.Fatal(err)
	}
	if len(c1.Drives) != 0 || len(c1.Marks) != 1 || c1.Marks[0].Action != "delete" {
		t.Fatalf("changes after mark: %+v", c1)
	}

	d, err = SetIgnored(app, "usb-stick", true)
	if err != nil || !d.Ignored {
		t.Fatalf("ignore: %+v %v", d, err)
	}
}
