package catalog

import (
	"compress/flate"
	"compress/gzip"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"io"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/pocketbase/pocketbase/apis"
	"github.com/pocketbase/pocketbase/core"
)

// Config holds server settings.
type Config struct {
	// TeamKey lets a Mac register itself once. Each Mac then gets its own
	// token, so one Mac can be revoked without changing the key.
	TeamKey string
	// PhonePIN turns on the phone page, behind this PIN. PhoneOpen turns it
	// on with no PIN. PhoneAddr is where it listens (":8091" by default).
	PhonePIN  string
	PhoneOpen bool
	PhoneAddr string
	// AgentKey turns on the agent connector (MCP) at /mcp on the phone
	// page's port. Every agent uses this one key.
	AgentKey string
}

const maxSnapshotBytes = 256 << 20 // decompressed

// Register wires the schema and the /api/catalog routes into a PocketBase app.
func Register(app core.App, cfg Config) {
	hub := newHub()
	var phoneOnce sync.Once
	app.OnServe().BindFunc(func(se *core.ServeEvent) error {
		if err := EnsureSchema(se.App); err != nil {
			return err
		}
		if seq, err := currentSeq(se.App.DB()); err == nil {
			hub.set(seq)
		}
		Routes(se, cfg, hub)
		phoneOnce.Do(func() { startPhone(se.App, cfg) })
		return se.Next()
	})
}

// Routes adds the catalog API to a router.
func Routes(se *core.ServeEvent, cfg Config, hub *Hub) {
	g := se.Router.Group("/api/catalog")

	g.GET("/health", func(e *core.RequestEvent) error {
		return e.JSON(http.StatusOK, map[string]any{"ok": true, "time": now()})
	})

	g.POST("/register", func(e *core.RequestEvent) error {
		var body struct {
			TeamKey   string `json:"teamKey"`
			Name      string `json:"name"`
			UserName  string `json:"userName"`
			MachineID string `json:"machineId"`
		}
		if err := e.BindBody(&body); err != nil {
			return e.BadRequestError("Invalid body.", err)
		}
		if cfg.TeamKey == "" || subtle.ConstantTimeCompare([]byte(body.TeamKey), []byte(cfg.TeamKey)) != 1 {
			return e.UnauthorizedError("Wrong team key.", nil)
		}
		if strings.TrimSpace(body.Name) == "" {
			return e.BadRequestError("A device name is required.", nil)
		}
		col, err := e.App.FindCollectionByNameOrId(DevicesCollection)
		if err != nil {
			return e.InternalServerError("", err)
		}
		var rec *core.Record
		if body.MachineID != "" {
			rec, _ = e.App.FindFirstRecordByData(DevicesCollection, "machine_id", body.MachineID)
		}
		if rec == nil {
			rec = core.NewRecord(col)
		}
		token := randomToken()
		rec.Set("name", body.Name)
		rec.Set("user_name", body.UserName)
		rec.Set("machine_id", body.MachineID)
		rec.Set("token_hash", hashToken(token))
		rec.Set("revoked", false)
		rec.Set("state", "awake")
		rec.Set("last_seen", now())
		if err := e.App.Save(rec); err != nil {
			return e.InternalServerError("", err)
		}
		hub.bump(e.App)
		return e.JSON(http.StatusOK, map[string]any{"deviceId": rec.Id, "token": token})
	})

	auth := g.Group("")
	auth.BindFunc(func(e *core.RequestEvent) error {
		dev, rec, err := deviceFromRequest(e)
		if err != nil {
			return e.UnauthorizedError("This Mac is not registered or was revoked.", nil)
		}
		// Any authenticated call proves the Mac is awake.
		if rec.GetString("state") != "awake" || now()-int64(rec.GetInt("last_seen")) > 60 {
			rec.Set("state", "awake")
			rec.Set("last_seen", now())
			if err := e.App.Save(rec); err == nil {
				dev.State, dev.LastSeenAt = "awake", now()
			}
		}
		e.Set("device", dev)
		return e.Next()
	})

	auth.POST("/heartbeat", func(e *core.RequestEvent) error {
		var body struct {
			State string `json:"state"`
		}
		_ = e.BindBody(&body)
		if body.State != "asleep" {
			body.State = "awake"
		}
		_, rec, err := deviceFromRequest(e)
		if err != nil {
			return e.UnauthorizedError("", nil)
		}
		rec.Set("state", body.State)
		rec.Set("last_seen", now())
		if err := e.App.Save(rec); err != nil {
			return e.InternalServerError("", err)
		}
		hub.bump(e.App)
		return e.JSON(http.StatusOK, map[string]any{"ok": true})
	})

	auth.POST("/drives/{id}/mount", func(e *core.RequestEvent) error {
		var body struct {
			DriveInfo
			At int64 `json:"at"`
		}
		if err := e.BindBody(&body); err != nil {
			return e.BadRequestError("Invalid body.", err)
		}
		d, err := MountDrive(e.App, e.Request.PathValue("id"), body.DriveInfo, device(e), body.At)
		if err != nil {
			return e.InternalServerError("", err)
		}
		hub.bump(e.App)
		return e.JSON(http.StatusOK, d)
	})

	auth.POST("/drives/{id}/unmount", func(e *core.RequestEvent) error {
		var body struct {
			Used int64 `json:"used"`
			At   int64 `json:"at"`
		}
		_ = e.BindBody(&body)
		d, err := UnmountDrive(e.App, e.Request.PathValue("id"), body.Used, device(e), body.At)
		if err == errNotFound {
			return e.NotFoundError("Unknown drive.", nil)
		}
		if err != nil {
			return e.InternalServerError("", err)
		}
		hub.bump(e.App)
		return e.JSON(http.StatusOK, d)
	})

	auth.PUT("/drives/{id}/snapshot", func(e *core.RequestEvent) error {
		r, err := decodedBody(e.Request)
		if err != nil {
			return e.BadRequestError("Could not read the body.", err)
		}
		var snap Snapshot
		if err := json.NewDecoder(io.LimitReader(r, maxSnapshotBytes)).Decode(&snap); err != nil {
			return e.BadRequestError("Invalid snapshot.", err)
		}
		d, err := PutSnapshot(e.App, e.Request.PathValue("id"), snap, device(e))
		if err != nil {
			return e.InternalServerError("", err)
		}
		hub.bump(e.App)
		return e.JSON(http.StatusOK, d)
	}).Unbind(apis.DefaultBodyLimitMiddlewareId)

	auth.GET("/drives/{id}/folders", func(e *core.RequestEvent) error {
		rev, gz, err := FolderBlob(e.App, e.Request.PathValue("id"))
		if err != nil {
			return e.NotFoundError("No folders for this drive yet.", nil)
		}
		e.Response.Header().Set("X-Revision", strconv.FormatInt(rev, 10))
		if strings.Contains(e.Request.Header.Get("Accept-Encoding"), "gzip") {
			e.Response.Header().Set("Content-Encoding", "gzip")
			return e.Blob(http.StatusOK, "application/json", gz)
		}
		zr, err := gzip.NewReader(strings.NewReader(string(gz)))
		if err != nil {
			return e.InternalServerError("", err)
		}
		return e.Stream(http.StatusOK, "application/json", zr)
	})

	auth.PUT("/marks", func(e *core.RequestEvent) error {
		var m Mark
		if err := e.BindBody(&m); err != nil {
			return e.BadRequestError("Invalid body.", err)
		}
		out, err := PutMark(e.App, m, device(e))
		if err != nil {
			return e.BadRequestError(err.Error(), nil)
		}
		hub.bump(e.App)
		return e.JSON(http.StatusOK, out)
	})

	auth.POST("/drives/{id}/ignore", func(e *core.RequestEvent) error {
		var body struct {
			Ignored bool `json:"ignored"`
		}
		if err := e.BindBody(&body); err != nil {
			return e.BadRequestError("Invalid body.", err)
		}
		d, err := SetIgnored(e.App, e.Request.PathValue("id"), body.Ignored)
		if err != nil {
			return e.InternalServerError("", err)
		}
		hub.bump(e.App)
		return e.JSON(http.StatusOK, d)
	})

	releaseRoutes(g, auth, cfg)

	// Long poll: returns at once if anything changed after `since`, otherwise
	// waits up to `wait` seconds (max 55) for a change.
	auth.GET("/changes", func(e *core.RequestEvent) error {
		since, _ := strconv.ParseInt(e.Request.URL.Query().Get("since"), 10, 64)
		wait, _ := strconv.Atoi(e.Request.URL.Query().Get("wait"))
		if wait > 55 {
			wait = 55
		}
		if wait > 0 && hub.seq() <= since {
			select {
			case <-hub.changed(since):
			case <-time.After(time.Duration(wait) * time.Second):
			case <-e.Request.Context().Done():
				return nil
			}
		}
		c, err := ChangesSince(e.App, since)
		if err != nil {
			return e.InternalServerError("", err)
		}
		return e.JSON(http.StatusOK, c)
	})
}

func device(e *core.RequestEvent) *Device {
	d, _ := e.Get("device").(*Device)
	return d
}

func deviceFromRequest(e *core.RequestEvent) (*Device, *core.Record, error) {
	h := e.Request.Header.Get("Authorization")
	token := strings.TrimSpace(strings.TrimPrefix(h, "Bearer "))
	if token == "" || token == h {
		return nil, nil, errNotFound
	}
	rec, err := e.App.FindFirstRecordByData(DevicesCollection, "token_hash", hashToken(token))
	if err != nil || rec.GetBool("revoked") {
		return nil, nil, errNotFound
	}
	d := deviceFromRecord(rec)
	return &d, rec, nil
}

func decodedBody(r *http.Request) (io.Reader, error) {
	switch strings.ToLower(r.Header.Get("Content-Encoding")) {
	case "gzip":
		return gzip.NewReader(r.Body)
	case "deflate":
		// Apple's NSData zlib compression produces raw DEFLATE.
		return flate.NewReader(r.Body), nil
	default:
		return r.Body, nil
	}
}

func randomToken() string {
	b := make([]byte, 32)
	_, _ = rand.Read(b)
	return hex.EncodeToString(b)
}

func hashToken(t string) string {
	s := sha256.Sum256([]byte(t))
	return hex.EncodeToString(s[:])
}
