package catalog

import (
	"context"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"embed"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io/fs"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/pocketbase/pocketbase/core"
)

// The phone page: a small read-only web page for checking drives from a
// phone. It runs on its own port (PHONE_ADDR, :8091 by default) so it can be
// made public (with Tailscale Funnel) while the admin screen and the Macs'
// sync API stay private. It is off unless PHONE_PIN or PHONE_OPEN is set.

//go:embed phone
var phoneFiles embed.FS

const (
	phoneCookie      = "pety"
	phoneCookieDays  = 180
	pinMaxFailures   = 10
	pinFailureWindow = 15 * time.Minute
	searchLimit      = 60
)

// phoneDrive is what the phone page shows about a drive.
type phoneDrive struct {
	ID          string `json:"id"`
	Name        string `json:"name"`
	State       string `json:"state"`
	DeviceID    string `json:"-"`
	DeviceName  string `json:"mac"`
	Asleep      bool   `json:"asleep"`
	PluggedAt   int64  `json:"pluggedAt"`
	LastSeenAt  int64  `json:"lastSeenAt"`
	IndexedAt   int64  `json:"indexedAt"`
	Capacity    int64  `json:"capacity"`
	Used        int64  `json:"used"`
	FolderCount int64  `json:"folderCount"`
	FSType      string `json:"fsType"`
	revision    int64
}

// phoneFolder is the part of a folder record the phone page needs.
type phoneFolder struct {
	Path    string `json:"p"`
	Size    int64  `json:"s"`
	Folders int64  `json:"f"`
	Latest  int64  `json:"lc"`
	Changed int64  `json:"ch"`
}

type driveFolders struct {
	revision int64
	list     []phoneFolder
	children map[string][]int // parent path ("" = top level) → folder indexes
}

// phoneCatalog is an in-memory copy of the catalog, refreshed when the
// server's change counter moves.
type phoneCatalog struct {
	app     core.App
	mu      sync.Mutex
	seq     int64
	loaded  bool
	drives  []*phoneDrive
	byID    map[string]*phoneDrive
	folders map[string]*driveFolders
	index   *searchIndex
}

func (c *phoneCatalog) refresh() error {
	c.mu.Lock()
	defer c.mu.Unlock()
	seq, err := currentSeq(c.app.DB())
	if err != nil {
		return err
	}
	devices := map[string]Device{}
	if recs, err := c.app.FindAllRecords(DevicesCollection); err == nil {
		for _, r := range recs {
			devices[r.Id] = deviceFromRecord(r)
		}
	}
	if c.loaded && seq == c.seq {
		// Only the Macs' names and sleep may have changed.
		for _, d := range c.drives {
			applyDevice(d, devices)
		}
		return nil
	}
	var rows []Drive
	if err := c.app.DB().NewQuery(`SELECT * FROM catalog_drives WHERE ignored = FALSE`).All(&rows); err != nil {
		return err
	}
	drives := make([]*phoneDrive, 0, len(rows))
	byID := map[string]*phoneDrive{}
	folders := map[string]*driveFolders{}
	for _, r := range rows {
		if r.Name == "" {
			continue
		}
		d := &phoneDrive{ID: r.ID, Name: r.Name, State: r.State, DeviceID: r.DeviceID, DeviceName: r.DeviceName,
			PluggedAt: r.PluggedAt, LastSeenAt: r.LastSeenAt, IndexedAt: r.IndexedAt, Capacity: r.Capacity,
			Used: r.Used, FolderCount: r.FolderCount, FSType: r.FSType, revision: r.Revision}
		applyDevice(d, devices)
		drives = append(drives, d)
		byID[d.ID] = d
		if old := c.folders[d.ID]; old != nil && old.revision == r.Revision {
			folders[d.ID] = old
			continue
		}
		if df, err := loadDriveFolders(c.app, d.ID); err == nil {
			folders[d.ID] = df
		}
	}
	c.drives, c.byID, c.folders = drives, byID, folders
	c.index = buildSearchIndex(drives, folders)
	c.seq, c.loaded = seq, true
	return nil
}

func applyDevice(d *phoneDrive, devices map[string]Device) {
	if dev, ok := devices[d.DeviceID]; ok {
		if dev.Name != "" {
			d.DeviceName = dev.Name
		}
		d.Asleep = dev.State == "asleep"
	}
}

func loadDriveFolders(app core.App, id string) (*driveFolders, error) {
	rev, gz, err := FolderBlob(app, id)
	if err != nil {
		return nil, err
	}
	raw, err := DecodeFoldersRaw(gz)
	if err != nil {
		return nil, err
	}
	df := &driveFolders{revision: rev, children: map[string][]int{}}
	if err := json.Unmarshal(raw, &df.list); err != nil {
		return nil, err
	}
	for i, f := range df.list {
		parent := ""
		if k := strings.LastIndex(f.Path, "/"); k >= 0 {
			parent = f.Path[:k]
		}
		df.children[parent] = append(df.children[parent], i)
	}
	return df, nil
}

// pinGate checks the team PIN and the cookie that remembers it.
type pinGate struct {
	pin      string
	key      []byte // HMAC key; changing the PIN changes it, which signs every phone out
	mu       sync.Mutex
	failures []time.Time
}

func newPinGate(pin string, secret []byte) *pinGate {
	m := hmac.New(sha256.New, secret)
	m.Write([]byte("pin:" + pin))
	return &pinGate{pin: pin, key: m.Sum(nil)}
}

func (g *pinGate) sign(exp int64) string {
	m := hmac.New(sha256.New, g.key)
	m.Write([]byte(strconv.FormatInt(exp, 10)))
	return strconv.FormatInt(exp, 10) + "." + hex.EncodeToString(m.Sum(nil))
}

func (g *pinGate) valid(cookie string) bool {
	expStr, _, ok := strings.Cut(cookie, ".")
	if !ok {
		return false
	}
	exp, err := strconv.ParseInt(expStr, 10, 64)
	if err != nil || exp < time.Now().Unix() {
		return false
	}
	return hmac.Equal([]byte(g.sign(exp)), []byte(cookie))
}

// locked reports whether too many wrong PINs were tried lately. The limit is
// for everyone together, so guessing a 6-digit PIN would take years.
func (g *pinGate) locked() bool {
	g.mu.Lock()
	defer g.mu.Unlock()
	cutoff := time.Now().Add(-pinFailureWindow)
	keep := g.failures[:0]
	for _, t := range g.failures {
		if t.After(cutoff) {
			keep = append(keep, t)
		}
	}
	g.failures = keep
	return len(g.failures) >= pinMaxFailures
}

func (g *pinGate) fail() {
	g.mu.Lock()
	g.failures = append(g.failures, time.Now())
	g.mu.Unlock()
}

func (g *pinGate) check(pin string) bool {
	return subtle.ConstantTimeCompare([]byte(strings.TrimSpace(pin)), []byte(g.pin)) == 1
}

// phoneSecret is a random key kept in the data folder, so the cookies on
// phones survive a server restart.
func phoneSecret(dataDir string) ([]byte, error) {
	path := filepath.Join(dataDir, "phone_secret")
	if b, err := os.ReadFile(path); err == nil && len(b) >= 32 {
		return b, nil
	}
	b := make([]byte, 32)
	if _, err := rand.Read(b); err != nil {
		return nil, err
	}
	return b, os.WriteFile(path, b, 0o600)
}

// PhoneHandler serves the phone page and its read-only API, and the agent
// connector at /mcp when AGENT_KEY is set. Each is left out when it is off.
func PhoneHandler(app core.App, cfg Config, secret []byte) http.Handler {
	cat := &phoneCatalog{app: app}
	mux := http.NewServeMux()
	mux.HandleFunc("GET /robots.txt", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/plain")
		_, _ = w.Write([]byte("User-agent: *\nDisallow: /\n"))
	})
	if agentOn(cfg) {
		h := agentAuth(cfg.AgentKey, agentHandler(cat, "1"))
		for _, m := range []string{"GET", "POST", "DELETE"} {
			mux.Handle(m+" /mcp", h)
			mux.Handle(m+" /mcp/{key}", h)
		}
	}
	if !pageOn(cfg) {
		return securityHeaders(mux)
	}
	var gate *pinGate
	if cfg.PhonePIN != "" {
		gate = newPinGate(cfg.PhonePIN, secret)
	}
	static, _ := fs.Sub(phoneFiles, "phone")
	files := http.FileServer(http.FS(static))

	unlocked := func(r *http.Request) bool {
		if gate == nil {
			return true
		}
		c, err := r.Cookie(phoneCookie)
		return err == nil && gate.valid(c.Value)
	}
	api := func(h func(w http.ResponseWriter, r *http.Request)) http.HandlerFunc {
		return func(w http.ResponseWriter, r *http.Request) {
			w.Header().Set("Cache-Control", "no-store")
			if !unlocked(r) {
				writeJSON(w, http.StatusUnauthorized, map[string]any{"error": "Enter the team PIN."})
				return
			}
			if err := cat.refresh(); err != nil {
				writeJSON(w, http.StatusInternalServerError, map[string]any{"error": "The catalogue could not be read."})
				return
			}
			h(w, r)
		}
	}

	mux.Handle("GET /", http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/" && !strings.Contains(r.URL.Path, ".") {
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Cache-Control", "no-cache")
		files.ServeHTTP(w, r)
	}))

	mux.HandleFunc("GET /api/status", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-store")
		writeJSON(w, http.StatusOK, map[string]any{"pin": gate != nil, "unlocked": unlocked(r)})
	})

	mux.HandleFunc("POST /api/unlock", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-store")
		if gate == nil {
			writeJSON(w, http.StatusOK, map[string]any{"ok": true})
			return
		}
		if gate.locked() {
			writeJSON(w, http.StatusTooManyRequests, map[string]any{"error": "Too many wrong PINs. Try again in 15 minutes."})
			return
		}
		var body struct {
			PIN string `json:"pin"`
		}
		if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 1024)).Decode(&body); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]any{"error": "Enter the team PIN."})
			return
		}
		if !gate.check(body.PIN) {
			gate.fail()
			time.Sleep(400 * time.Millisecond)
			writeJSON(w, http.StatusUnauthorized, map[string]any{"error": "That’s not the team PIN."})
			return
		}
		exp := time.Now().Add(phoneCookieDays * 24 * time.Hour)
		http.SetCookie(w, &http.Cookie{
			Name: phoneCookie, Value: gate.sign(exp.Unix()), Path: "/", Expires: exp,
			MaxAge: phoneCookieDays * 86400, HttpOnly: true, SameSite: http.SameSiteLaxMode,
			Secure: r.TLS != nil || strings.EqualFold(r.Header.Get("X-Forwarded-Proto"), "https"),
		})
		writeJSON(w, http.StatusOK, map[string]any{"ok": true})
	})

	mux.HandleFunc("GET /api/drives", api(func(w http.ResponseWriter, r *http.Request) {
		cat.mu.Lock()
		defer cat.mu.Unlock()
		list := append([]*phoneDrive{}, cat.drives...)
		sort.Slice(list, func(a, b int) bool { return list[a].LastSeenAt > list[b].LastSeenAt })
		writeJSON(w, http.StatusOK, map[string]any{"drives": list, "serverTime": now()})
	}))

	mux.HandleFunc("GET /api/search", api(func(w http.ResponseWriter, r *http.Request) {
		cat.mu.Lock()
		defer cat.mu.Unlock()
		q := r.URL.Query().Get("q")
		if len(q) > 200 {
			q = q[:200]
		}
		hits, total := cat.index.search(q, cat.byID, cat.folders, now(), searchLimit)
		type hitJSON struct {
			Drive   string `json:"drive"`
			Path    string `json:"path"`
			Size    int64  `json:"size"`
			Changed int64  `json:"changed"`
		}
		out := make([]hitJSON, 0, len(hits))
		for _, h := range hits {
			e := cat.index.entries[h.entry]
			f := cat.folders[e.drive].list[e.folder]
			out = append(out, hitJSON{Drive: e.drive, Path: f.Path, Size: f.Size, Changed: folderDate(f)})
		}
		writeJSON(w, http.StatusOK, map[string]any{"query": q, "total": total, "hits": out, "serverTime": now()})
	}))

	mux.HandleFunc("GET /api/folders", api(func(w http.ResponseWriter, r *http.Request) {
		cat.mu.Lock()
		defer cat.mu.Unlock()
		d := cat.byID[r.URL.Query().Get("drive")]
		if d == nil {
			writeJSON(w, http.StatusNotFound, map[string]any{"error": "That drive isn’t in the catalogue."})
			return
		}
		path := strings.Trim(r.URL.Query().Get("path"), "/")
		type folderJSON struct {
			Name    string `json:"name"`
			Path    string `json:"path"`
			Size    int64  `json:"size"`
			Inside  int    `json:"inside"`
			Changed int64  `json:"changed"`
		}
		out := []folderJSON{}
		if df := cat.folders[d.ID]; df != nil {
			for _, i := range df.children[path] {
				f := df.list[i]
				name := f.Path[strings.LastIndex(f.Path, "/")+1:]
				out = append(out, folderJSON{Name: name, Path: f.Path, Size: f.Size, Inside: len(df.children[f.Path]), Changed: folderDate(f)})
			}
		}
		writeJSON(w, http.StatusOK, map[string]any{"drive": d, "path": path, "folders": out, "serverTime": now()})
	}))

	return securityHeaders(mux)
}

// folderDate is when anything below the folder last changed.
func folderDate(f phoneFolder) int64 {
	if f.Latest > 0 {
		return f.Latest
	}
	return f.Changed
}

func securityHeaders(h http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hd := w.Header()
		hd.Set("Content-Security-Policy", "default-src 'self'; img-src 'self'; style-src 'self'; script-src 'self'; connect-src 'self'; manifest-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'")
		hd.Set("X-Content-Type-Options", "nosniff")
		hd.Set("Referrer-Policy", "no-referrer")
		hd.Set("X-Frame-Options", "DENY")
		hd.Set("X-Robots-Tag", "noindex, nofollow")
		h.ServeHTTP(w, r)
	})
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}

func pageOn(cfg Config) bool  { return cfg.PhonePIN != "" || cfg.PhoneOpen }
func agentOn(cfg Config) bool { return len(cfg.AgentKey) >= agentKeyMinLen }

// startPhone runs the phone page and the agent connector on their own port
// until the app stops.
func startPhone(app core.App, cfg Config) {
	if cfg.AgentKey != "" && !agentOn(cfg) {
		log.Printf("agent connector: off, AGENT_KEY must be at least %d characters", agentKeyMinLen)
	}
	if !pageOn(cfg) && !agentOn(cfg) {
		log.Println("phone page: off (set PHONE_PIN to turn it on)")
		log.Println("agent connector: off (set AGENT_KEY to turn it on)")
		return
	}
	secret, err := phoneSecret(app.DataDir())
	if err != nil {
		log.Println("phone page: off, could not create its key:", err)
		return
	}
	addr := cfg.PhoneAddr
	if addr == "" {
		addr = "0.0.0.0:8091"
	}
	srv := &http.Server{Addr: addr, Handler: PhoneHandler(app, cfg, secret), ReadHeaderTimeout: 10 * time.Second}
	go func() {
		switch {
		case cfg.PhonePIN != "":
			log.Printf("phone page: http://%s (with the team PIN)", addr)
		case cfg.PhoneOpen:
			log.Printf("phone page: http://%s (open to anyone with the link)", addr)
		default:
			log.Println("phone page: off (set PHONE_PIN to turn it on)")
		}
		if agentOn(cfg) {
			log.Printf("agent connector: http://%s/mcp (with the agent key)", addr)
		} else if cfg.AgentKey == "" {
			log.Println("agent connector: off (set AGENT_KEY to turn it on)")
		}
		if err := srv.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
			log.Println("phone page stopped:", err)
		}
	}()
	app.OnTerminate().BindFunc(func(e *core.TerminateEvent) error {
		ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
		defer cancel()
		_ = srv.Shutdown(ctx)
		return e.Next()
	})
}
