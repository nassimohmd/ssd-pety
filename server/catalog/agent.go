package catalog

import (
	"context"
	"crypto/subtle"
	"fmt"
	"math"
	"net/http"
	"sort"
	"strings"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"
)

// The agent connector: an MCP server, so any AI agent that supports MCP
// (Claude, ChatGPT, OpenBot, Gemini CLI, Cursor…) can look things up in the
// catalogue. It is read-only, runs on the phone page's port at /mcp, and is
// off unless AGENT_KEY is set. Agents send the key as "Authorization: Bearer
// <key>", or put it in the URL (/mcp/<key>) when they can't set headers.

const (
	agentKeyMinLen     = 24
	agentDefaultLimit  = 30
	agentMaxLimit      = 100
	agentFolderMaxList = 200
)

const agentInstructions = `SSD Pety is a team's catalogue of their external SSDs (mostly 4K video and photo shoots).
It lists every folder on every drive (folders only, never file names), each folder's size, when it last changed,
and for each drive: which Mac it is plugged into now or was last seen on, and how much space is free.
Use search_folders to find where something is, list_drives for what is plugged in where or which drives have space,
and browse_folder to see what is inside a drive or folder. Everything is read-only.
Sizes are decimal (1 TB = 1000 GB), as macOS shows them. Times are UTC.`

// agentAuth wraps the MCP handler with the shared key check.
func agentAuth(key string, h http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		got := r.PathValue("key")
		if got == "" {
			if v, ok := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer "); ok {
				got = strings.TrimSpace(v)
			}
		}
		if subtle.ConstantTimeCompare([]byte(got), []byte(key)) != 1 {
			w.Header().Set("Cache-Control", "no-store")
			writeJSON(w, http.StatusUnauthorized, map[string]any{"error": "Missing or wrong SSD Pety agent key."})
			return
		}
		w.Header().Set("Cache-Control", "no-store")
		h.ServeHTTP(w, r)
	})
}

// agentHandler is the MCP endpoint. It shares the phone page's catalogue.
func agentHandler(cat *phoneCatalog, version string) http.Handler {
	s := mcp.NewServer(&mcp.Implementation{Name: "ssd-pety", Title: "SSD Pety", Version: version},
		&mcp.ServerOptions{Instructions: agentInstructions})
	closed := false
	ro := func(title string) *mcp.ToolAnnotations {
		return &mcp.ToolAnnotations{Title: title, ReadOnlyHint: true, IdempotentHint: true, OpenWorldHint: &closed}
	}

	mcp.AddTool(s, &mcp.Tool{
		Name: "search_folders",
		Description: "Find folders on any drive by name. Every word must match, in the folder's name or the folders above it " +
			"or the drive's name; small typos are allowed, and dates like 'dec 2025' or '2025-12' work. " +
			"Best matches first; drives that are plugged in rank higher.",
		Annotations: ro("Search folders"),
	}, func(ctx context.Context, _ *mcp.CallToolRequest, in searchIn) (*mcp.CallToolResult, searchOut, error) {
		if err := cat.refresh(); err != nil {
			return nil, searchOut{}, errCatalogue
		}
		cat.mu.Lock()
		defer cat.mu.Unlock()
		q := strings.TrimSpace(in.Query)
		if q == "" {
			return nil, searchOut{}, fmt.Errorf("query is empty")
		}
		if len(q) > 200 {
			q = q[:200]
		}
		limit := clampLimit(in.Limit, agentDefaultLimit, agentMaxLimit)
		ts := now()
		hits, total := cat.index.search(q, cat.byID, cat.folders, ts, limit)
		out := searchOut{Query: q, Total: total, Shown: len(hits), Results: []folderHit{}}
		for _, h := range hits {
			e := cat.index.entries[h.entry]
			d := cat.byID[e.drive]
			f := cat.folders[e.drive].list[e.folder]
			out.Results = append(out.Results, folderHit{
				Drive: d.Name, DriveID: d.ID, Path: f.Path, Size: humanBytes(f.Size), SizeBytes: f.Size,
				Changed: isoTime(folderDate(f)), DriveWhere: whereNow(d, ts),
			})
		}
		return nil, out, nil
	})

	mcp.AddTool(s, &mcp.Tool{
		Name: "list_drives",
		Description: "List the drives: which Mac each is plugged into (or was last seen on, and when), free space, " +
			"size and folder count. Newest seen first, plugged-in drives at the top. Filters are optional and combine.",
		Annotations: ro("List drives"),
	}, func(ctx context.Context, _ *mcp.CallToolRequest, in drivesIn) (*mcp.CallToolResult, drivesOut, error) {
		if err := cat.refresh(); err != nil {
			return nil, drivesOut{}, errCatalogue
		}
		cat.mu.Lock()
		defer cat.mu.Unlock()
		ts := now()
		list := append([]*phoneDrive{}, cat.drives...)
		sort.SliceStable(list, func(a, b int) bool {
			pa, pb := list[a].State == "plugged", list[b].State == "plugged"
			if pa != pb {
				return pa
			}
			return list[a].LastSeenAt > list[b].LastSeenAt
		})
		out := drivesOut{CheckedAt: isoTime(ts), Drives: []driveInfo{}}
		for _, d := range list {
			if in.PluggedInOnly && d.State != "plugged" {
				continue
			}
			if in.MinFreeGB > 0 && float64(d.Capacity-d.Used) < in.MinFreeGB*1e9 {
				continue
			}
			if in.NotSeenForDays > 0 && (d.State == "plugged" || ts-d.LastSeenAt < int64(in.NotSeenForDays*86400)) {
				continue
			}
			if n := strings.TrimSpace(in.NameContains); n != "" && !strings.Contains(strings.ToLower(d.Name), strings.ToLower(n)) {
				continue
			}
			out.Drives = append(out.Drives, driveSummary(d, ts))
		}
		out.Count = len(out.Drives)
		return nil, out, nil
	})

	mcp.AddTool(s, &mcp.Tool{
		Name: "browse_folder",
		Description: "Show a drive's details and the folders directly inside it, or inside one of its folders. " +
			"Give the drive by name (as list_drives shows it) or id, and optionally a folder path from the drive's top, " +
			"like 'Clients/Acme/2025'. Folders only: file names are not catalogued.",
		Annotations: ro("Browse a drive"),
	}, func(ctx context.Context, _ *mcp.CallToolRequest, in browseIn) (*mcp.CallToolResult, browseOut, error) {
		if err := cat.refresh(); err != nil {
			return nil, browseOut{}, errCatalogue
		}
		cat.mu.Lock()
		defer cat.mu.Unlock()
		d, err := cat.findDrive(in.Drive)
		if err != nil {
			return nil, browseOut{}, err
		}
		ts := now()
		path := strings.Trim(strings.ReplaceAll(in.Path, "\\", "/"), "/ ")
		out := browseOut{Drive: driveSummary(d, ts), Path: path, Folders: []folderEntry{}}
		df := cat.folders[d.ID]
		if df == nil {
			return nil, out, nil
		}
		if path != "" {
			found := false
			for i, f := range df.list {
				if strings.EqualFold(f.Path, path) {
					path, found = df.list[i].Path, true
					out.Path = path
					out.Size, out.SizeBytes, out.Changed = humanBytes(f.Size), f.Size, isoTime(folderDate(f))
					break
				}
			}
			if !found {
				return nil, browseOut{}, fmt.Errorf("there is no folder %q on %s; browse its top level or use search_folders", in.Path, d.Name)
			}
		}
		kids := df.children[path]
		out.FolderCount = len(kids)
		for _, i := range kids {
			f := df.list[i]
			out.Folders = append(out.Folders, folderEntry{
				Name: f.Path[strings.LastIndex(f.Path, "/")+1:], Path: f.Path, Size: humanBytes(f.Size), SizeBytes: f.Size,
				FoldersInside: len(df.children[f.Path]), Changed: isoTime(folderDate(f)),
			})
		}
		sort.SliceStable(out.Folders, func(a, b int) bool { return out.Folders[a].SizeBytes > out.Folders[b].SizeBytes })
		if len(out.Folders) > agentFolderMaxList {
			out.Folders = out.Folders[:agentFolderMaxList]
			out.Note = fmt.Sprintf("Only the largest %d of %d folders are listed.", agentFolderMaxList, len(kids))
		}
		return nil, out, nil
	})

	return mcp.NewStreamableHTTPHandler(func(*http.Request) *mcp.Server { return s },
		&mcp.StreamableHTTPOptions{
			Stateless: true, JSONResponse: true, MaxRequestBodyBytes: 64 << 10,
			// Every request needs the agent key, which a web page can't know,
			// and a proxy on the same machine (tailscale funnel/serve on a NAS)
			// arrives from 127.0.0.1 with the public host name.
			DisableLocalhostProtection: true,
		})
}

var errCatalogue = fmt.Errorf("the catalogue could not be read; try again in a moment")

type searchIn struct {
	Query string `json:"query" jsonschema:"what to look for, e.g. 'abu dhabi f1 raw' or 'wedding dec 2025'"`
	Limit int    `json:"limit,omitempty" jsonschema:"how many results to return (default 30, at most 100)"`
}

type folderHit struct {
	Drive      string `json:"drive"`
	DriveID    string `json:"drive_id"`
	Path       string `json:"path" jsonschema:"folder path from the drive's top"`
	Size       string `json:"size"`
	SizeBytes  int64  `json:"size_bytes"`
	Changed    string `json:"changed,omitempty" jsonschema:"when anything inside last changed (UTC)"`
	DriveWhere string `json:"drive_where" jsonschema:"where the drive is now, or where it was last seen"`
}

type searchOut struct {
	Query   string      `json:"query"`
	Total   int         `json:"total_matches"`
	Shown   int         `json:"shown"`
	Results []folderHit `json:"results"`
}

type drivesIn struct {
	PluggedInOnly  bool    `json:"plugged_in_only,omitempty" jsonschema:"only drives plugged into a Mac right now"`
	MinFreeGB      float64 `json:"min_free_gb,omitempty" jsonschema:"only drives with at least this much free space, in GB"`
	NotSeenForDays float64 `json:"not_seen_for_days,omitempty" jsonschema:"only unplugged drives not seen for at least this many days"`
	NameContains   string  `json:"name_contains,omitempty" jsonschema:"only drives whose name contains this text"`
}

type driveInfo struct {
	Name          string `json:"name"`
	ID            string `json:"id"`
	PluggedIn     bool   `json:"plugged_in"`
	Where         string `json:"where" jsonschema:"plain-language status, e.g. 'plugged into Shahin's MacBook Pro' or 'last seen 3 days ago on …'"`
	Mac           string `json:"mac,omitempty" jsonschema:"the Mac it is plugged into, or was last seen on"`
	MacAsleep     bool   `json:"mac_asleep,omitempty"`
	PluggedInAt   string `json:"plugged_in_at,omitempty"`
	LastSeen      string `json:"last_seen,omitempty"`
	LastIndexed   string `json:"last_indexed,omitempty"`
	Capacity      string `json:"capacity"`
	Free          string `json:"free"`
	FreeBytes     int64  `json:"free_bytes"`
	CapacityBytes int64  `json:"capacity_bytes"`
	PercentUsed   int    `json:"percent_used"`
	Folders       int64  `json:"folders"`
	Format        string `json:"format,omitempty"`
}

type drivesOut struct {
	CheckedAt string      `json:"checked_at"`
	Count     int         `json:"count"`
	Drives    []driveInfo `json:"drives"`
}

type browseIn struct {
	Drive string `json:"drive" jsonschema:"the drive's name (e.g. 'SSD 20') or id"`
	Path  string `json:"path,omitempty" jsonschema:"folder path from the drive's top; leave out for the top level"`
}

type folderEntry struct {
	Name          string `json:"name"`
	Path          string `json:"path"`
	Size          string `json:"size"`
	SizeBytes     int64  `json:"size_bytes"`
	FoldersInside int    `json:"folders_inside"`
	Changed       string `json:"changed,omitempty"`
}

type browseOut struct {
	Drive       driveInfo     `json:"drive"`
	Path        string        `json:"path"`
	Size        string        `json:"size,omitempty"`
	SizeBytes   int64         `json:"size_bytes,omitempty"`
	Changed     string        `json:"changed,omitempty"`
	FolderCount int           `json:"folder_count"`
	Folders     []folderEntry `json:"folders" jsonschema:"folders directly inside, largest first"`
	Note        string        `json:"note,omitempty"`
}

// findDrive matches a drive by id, then exact name, then a unique partial
// name, ignoring case and spaces. Call with cat.mu held.
func (c *phoneCatalog) findDrive(q string) (*phoneDrive, error) {
	q = strings.TrimSpace(q)
	if q == "" {
		return nil, fmt.Errorf("say which drive, by name or id")
	}
	if d := c.byID[q]; d != nil {
		return d, nil
	}
	norm := func(s string) string { return strings.ToLower(strings.Join(strings.Fields(s), "")) }
	nq := norm(q)
	var partial []*phoneDrive
	for _, d := range c.drives {
		n := norm(d.Name)
		if n == nq {
			return d, nil
		}
		if strings.Contains(n, nq) {
			partial = append(partial, d)
		}
	}
	if len(partial) == 1 {
		return partial[0], nil
	}
	if len(partial) > 1 {
		names := make([]string, 0, len(partial))
		for _, d := range partial {
			names = append(names, d.Name)
		}
		return nil, fmt.Errorf("%q matches several drives: %s", q, strings.Join(names, ", "))
	}
	return nil, fmt.Errorf("no drive called %q; use list_drives to see the names", q)
}

func driveSummary(d *phoneDrive, ts int64) driveInfo {
	free := d.Capacity - d.Used
	if free < 0 {
		free = 0
	}
	pct := 0
	if d.Capacity > 0 {
		pct = int(math.Round(float64(d.Used) * 100 / float64(d.Capacity)))
	}
	info := driveInfo{
		Name: d.Name, ID: d.ID, PluggedIn: d.State == "plugged", Where: whereNow(d, ts), Mac: d.DeviceName,
		LastSeen: isoTime(d.LastSeenAt), LastIndexed: isoTime(d.IndexedAt),
		Capacity: humanBytes(d.Capacity), Free: humanBytes(free), FreeBytes: free, CapacityBytes: d.Capacity,
		PercentUsed: pct, Folders: d.FolderCount, Format: d.FSType,
	}
	if info.PluggedIn {
		info.PluggedInAt = isoTime(d.PluggedAt)
		info.MacAsleep = d.Asleep
	}
	return info
}

// whereNow says where a drive is, the way the app does.
func whereNow(d *phoneDrive, ts int64) string {
	mac := d.DeviceName
	if mac == "" {
		mac = "a Mac"
	}
	if d.State == "plugged" {
		if d.Asleep {
			return "plugged into " + mac + " (the Mac is asleep)"
		}
		return "plugged into " + mac
	}
	if d.LastSeenAt == 0 {
		return "not seen yet"
	}
	return "last seen " + agoText(ts-d.LastSeenAt) + " on " + mac
}

func agoText(secs int64) string {
	switch {
	case secs < 90:
		return "just now"
	case secs < 3600:
		return fmt.Sprintf("%d minutes ago", (secs+30)/60)
	case secs < 2*3600:
		return "an hour ago"
	case secs < 86400:
		return fmt.Sprintf("%d hours ago", secs/3600)
	case secs < 2*86400:
		return "yesterday"
	case secs < 14*86400:
		return fmt.Sprintf("%d days ago", secs/86400)
	case secs < 60*86400:
		return fmt.Sprintf("%d weeks ago", secs/(7*86400))
	default:
		return fmt.Sprintf("%d months ago", secs/(30*86400))
	}
}

func isoTime(ts int64) string {
	if ts <= 0 {
		return ""
	}
	return time.Unix(ts, 0).UTC().Format(time.RFC3339)
}

// humanBytes uses decimal units, like Finder.
func humanBytes(b int64) string {
	units := []string{"bytes", "KB", "MB", "GB", "TB", "PB"}
	v, i := float64(b), 0
	for v >= 1000 && i < len(units)-1 {
		v /= 1000
		i++
	}
	switch {
	case i == 0:
		return fmt.Sprintf("%d bytes", b)
	case v >= 100:
		return fmt.Sprintf("%.0f %s", v, units[i])
	default:
		return strings.TrimSuffix(fmt.Sprintf("%.1f", v), ".0") + " " + units[i]
	}
}

func clampLimit(n, def, max int) int {
	if n <= 0 {
		return def
	}
	if n > max {
		return max
	}
	return n
}
