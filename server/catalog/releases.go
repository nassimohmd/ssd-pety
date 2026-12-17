package catalog

import (
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"

	"github.com/pocketbase/pocketbase/apis"
	"github.com/pocketbase/pocketbase/core"
	"github.com/pocketbase/pocketbase/tools/router"
)

// Release is one version of the Mac app, uploaded with scripts/release.sh.
// Files live in pb_data/releases: <build>.zip plus latest.json.
type Release struct {
	Version     string `json:"version"` // "1.1.0", shown to people
	Build       int    `json:"build"`   // 2, always goes up; what Macs compare
	Notes       string `json:"notes"`   // one change per line
	Size        int64  `json:"size"`
	SHA256      string `json:"sha256"`
	PublishedAt int64  `json:"publishedAt"`
}

const (
	maxReleaseBytes = 200 << 20
	keepReleases    = 3
)

var releaseMu sync.Mutex

func releaseDir(app core.App) string { return filepath.Join(app.DataDir(), "releases") }

// LatestRelease reads latest.json; os.ErrNotExist when nothing was uploaded yet.
func LatestRelease(app core.App) (*Release, error) {
	b, err := os.ReadFile(filepath.Join(releaseDir(app), "latest.json"))
	if err != nil {
		return nil, err
	}
	var r Release
	if err := json.Unmarshal(b, &r); err != nil {
		return nil, err
	}
	return &r, nil
}

// SaveRelease stores the zip from r, checks the hash the uploader sent and
// makes it the latest release. Older zips beyond keepReleases are removed.
func SaveRelease(app core.App, meta Release, r io.Reader) (*Release, error) {
	if meta.Build <= 0 || strings.TrimSpace(meta.Version) == "" {
		return nil, errors.New("version and build are required")
	}
	releaseMu.Lock()
	defer releaseMu.Unlock()

	dir := releaseDir(app)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return nil, err
	}
	if cur, err := LatestRelease(app); err == nil && meta.Build <= cur.Build {
		return nil, errors.New("build " + strconv.Itoa(meta.Build) + " is not newer than the current build " + strconv.Itoa(cur.Build))
	}
	tmp, err := os.CreateTemp(dir, "upload-*")
	if err != nil {
		return nil, err
	}
	defer os.Remove(tmp.Name())
	h := sha256.New()
	n, err := io.Copy(io.MultiWriter(tmp, h), io.LimitReader(r, maxReleaseBytes+1))
	tmp.Close()
	if err != nil {
		return nil, err
	}
	if n == 0 || n > maxReleaseBytes {
		return nil, errors.New("the app file is empty or too large")
	}
	sum := hex.EncodeToString(h.Sum(nil))
	if meta.SHA256 != "" && !strings.EqualFold(meta.SHA256, sum) {
		return nil, errors.New("the upload was damaged on the way (checksum differs); try again")
	}
	if err := os.Rename(tmp.Name(), filepath.Join(dir, strconv.Itoa(meta.Build)+".zip")); err != nil {
		return nil, err
	}
	meta.Size, meta.SHA256, meta.PublishedAt = n, sum, now()
	b, _ := json.MarshalIndent(meta, "", "  ")
	if err := os.WriteFile(filepath.Join(dir, "latest.json.tmp"), b, 0o644); err != nil {
		return nil, err
	}
	if err := os.Rename(filepath.Join(dir, "latest.json.tmp"), filepath.Join(dir, "latest.json")); err != nil {
		return nil, err
	}
	pruneReleases(dir)
	return &meta, nil
}

func pruneReleases(dir string) {
	entries, _ := os.ReadDir(dir)
	var builds []int
	for _, e := range entries {
		if b, err := strconv.Atoi(strings.TrimSuffix(e.Name(), ".zip")); err == nil && strings.HasSuffix(e.Name(), ".zip") {
			builds = append(builds, b)
		}
	}
	sort.Sort(sort.Reverse(sort.IntSlice(builds)))
	for i, b := range builds {
		if i >= keepReleases {
			os.Remove(filepath.Join(dir, strconv.Itoa(b)+".zip"))
		}
	}
}

// releaseRoutes adds the update routes. Uploading needs the team key in an
// X-Team-Key header; checking and downloading need a registered Mac.
func releaseRoutes(g, auth *router.RouterGroup[*core.RequestEvent], cfg Config) {
	g.POST("/releases", func(e *core.RequestEvent) error {
		key := e.Request.Header.Get("X-Team-Key")
		if cfg.TeamKey == "" || subtle.ConstantTimeCompare([]byte(key), []byte(cfg.TeamKey)) != 1 {
			return e.UnauthorizedError("Wrong team key.", nil)
		}
		build, _ := strconv.Atoi(e.Request.URL.Query().Get("build"))
		notes := ""
		if n := e.Request.Header.Get("X-Release-Notes"); n != "" {
			if b, err := base64.StdEncoding.DecodeString(n); err == nil {
				notes = string(b)
			}
		}
		meta := Release{
			Version: e.Request.URL.Query().Get("version"),
			Build:   build,
			Notes:   strings.TrimSpace(notes),
			SHA256:  e.Request.URL.Query().Get("sha256"),
		}
		r, err := SaveRelease(e.App, meta, e.Request.Body)
		if err != nil {
			return e.BadRequestError(err.Error(), nil)
		}
		return e.JSON(http.StatusOK, r)
	}).Unbind(apis.DefaultBodyLimitMiddlewareId)

	auth.GET("/releases/latest", func(e *core.RequestEvent) error {
		r, err := LatestRelease(e.App)
		if err != nil {
			return e.NotFoundError("No release uploaded yet.", nil)
		}
		return e.JSON(http.StatusOK, r)
	})

	auth.GET("/releases/{build}/download", func(e *core.RequestEvent) error {
		build, err := strconv.Atoi(e.Request.PathValue("build"))
		if err != nil {
			return e.NotFoundError("", nil)
		}
		f, err := os.Open(filepath.Join(releaseDir(e.App), strconv.Itoa(build)+".zip"))
		if err != nil {
			return e.NotFoundError("That version is no longer on the server.", nil)
		}
		defer f.Close()
		st, _ := f.Stat()
		e.Response.Header().Set("Content-Length", strconv.FormatInt(st.Size(), 10))
		return e.Stream(http.StatusOK, "application/zip", f)
	})
}
