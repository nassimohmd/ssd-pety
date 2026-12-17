package catalog

import (
	"crypto/sha256"
	"encoding/hex"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/pocketbase/pocketbase/tests"
)

func TestReleases(t *testing.T) {
	app, err := tests.NewTestApp()
	if err != nil {
		t.Fatal(err)
	}
	defer app.Cleanup()

	if _, err := LatestRelease(app); err == nil {
		t.Fatal("expected no release yet")
	}
	body := "zip bytes v2"
	sum := sha256.Sum256([]byte(body))
	r, err := SaveRelease(app, Release{Version: "1.1.0", Build: 2, Notes: "New icon", SHA256: hex.EncodeToString(sum[:])}, strings.NewReader(body))
	if err != nil {
		t.Fatal(err)
	}
	if r.Size != int64(len(body)) || r.PublishedAt == 0 {
		t.Fatalf("bad release %+v", r)
	}
	got, err := LatestRelease(app)
	if err != nil || got.Build != 2 || got.Notes != "New icon" {
		t.Fatalf("latest = %+v, %v", got, err)
	}
	// Same or older build is refused, and so is a damaged upload.
	if _, err := SaveRelease(app, Release{Version: "1.0.9", Build: 2}, strings.NewReader("x")); err == nil {
		t.Fatal("expected refusal for same build")
	}
	if _, err := SaveRelease(app, Release{Version: "1.2.0", Build: 3, SHA256: "00"}, strings.NewReader("x")); err == nil {
		t.Fatal("expected checksum refusal")
	}
	// Only the newest three zips are kept.
	for b := 3; b <= 6; b++ {
		if _, err := SaveRelease(app, Release{Version: "1.x", Build: b}, strings.NewReader("zip")); err != nil {
			t.Fatal(err)
		}
	}
	entries, _ := os.ReadDir(releaseDir(app))
	zips := 0
	for _, e := range entries {
		if filepath.Ext(e.Name()) == ".zip" {
			zips++
		}
	}
	if zips != 3 {
		t.Fatalf("kept %d zips, want 3", zips)
	}
}
