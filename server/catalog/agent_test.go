package catalog

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/modelcontextprotocol/go-sdk/mcp"
)

const testAgentKey = "test-agent-key-0123456789abcdef"

type bearer struct{ key string }

func (b bearer) RoundTrip(r *http.Request) (*http.Response, error) {
	r = r.Clone(r.Context())
	r.Header.Set("Authorization", "Bearer "+b.key)
	return http.DefaultTransport.RoundTrip(r)
}

func agentSession(t *testing.T, endpoint string, client *http.Client) *mcp.ClientSession {
	t.Helper()
	c := mcp.NewClient(&mcp.Implementation{Name: "test", Version: "1"}, nil)
	s, err := c.Connect(context.Background(), &mcp.StreamableClientTransport{Endpoint: endpoint, HTTPClient: client, DisableStandaloneSSE: true}, nil)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = s.Close() })
	return s
}

func callTool(t *testing.T, s *mcp.ClientSession, name string, args map[string]any, out any) *mcp.CallToolResult {
	t.Helper()
	res, err := s.CallTool(context.Background(), &mcp.CallToolParams{Name: name, Arguments: args})
	if err != nil {
		t.Fatal(err)
	}
	if out != nil && !res.IsError {
		b, _ := json.Marshal(res.StructuredContent)
		if err := json.Unmarshal(b, out); err != nil {
			t.Fatal(err)
		}
	}
	return res
}

func TestAgentConnector(t *testing.T) {
	app, _ := phoneTestApp(t)
	srv := httptest.NewServer(PhoneHandler(app, Config{AgentKey: testAgentKey}, []byte("0123456789abcdef0123456789abcdef")))
	defer srv.Close()

	// Without the key, or with a wrong one: refused.
	for _, target := range []string{"/mcp", "/mcp/wrong-key"} {
		r, _ := http.Post(srv.URL+target, "application/json", strings.NewReader(`{"jsonrpc":"2.0","id":1,"method":"ping"}`))
		if r.StatusCode != http.StatusUnauthorized {
			t.Fatalf("%s without key: %d", target, r.StatusCode)
		}
	}
	// The phone page is off when only the agent key is set.
	if r, _ := http.Get(srv.URL + "/"); r.StatusCode != http.StatusNotFound {
		t.Fatalf("page should be off: %d", r.StatusCode)
	}

	// Key in the header.
	s := agentSession(t, srv.URL+"/mcp", &http.Client{Transport: bearer{testAgentKey}})
	tools, err := s.ListTools(context.Background(), nil)
	if err != nil {
		t.Fatal(err)
	}
	names := []string{}
	for _, tl := range tools.Tools {
		names = append(names, tl.Name)
		if tl.Annotations == nil || !tl.Annotations.ReadOnlyHint {
			t.Fatalf("%s should be read-only", tl.Name)
		}
	}
	if strings.Join(names, ",") != "browse_folder,list_drives,search_folders" {
		t.Fatalf("tools: %v", names)
	}

	var found searchOut
	callTool(t, s, "search_folders", map[string]any{"query": "abu dhaby"}, &found)
	if found.Total == 0 || found.Results[0].Path != "Abu Dhabi F1 Content ES Sport" || found.Results[0].Drive != "SSD 20" {
		t.Fatalf("search: %+v", found)
	}
	if !strings.HasPrefix(found.Results[0].DriveWhere, "plugged into Shahin") || found.Results[0].Size != "486 GB" {
		t.Fatalf("hit details: %+v", found.Results[0])
	}

	var drives drivesOut
	callTool(t, s, "list_drives", map[string]any{"plugged_in_only": true}, &drives)
	if drives.Count != 1 || drives.Drives[0].Free != "1.2 TB" || drives.Drives[0].PercentUsed != 40 {
		t.Fatalf("drives: %+v", drives)
	}
	callTool(t, s, "list_drives", map[string]any{"min_free_gb": 1500}, &drives)
	if drives.Count != 0 {
		t.Fatalf("min free: %+v", drives)
	}

	var top browseOut
	callTool(t, s, "browse_folder", map[string]any{"drive": "ssd20"}, &top)
	if top.FolderCount != 2 || top.Folders[0].Name != "Abu Dhabi F1 Content ES Sport" || top.Folders[0].FoldersInside != 1 {
		t.Fatalf("top: %+v", top)
	}
	var sub browseOut
	callTool(t, s, "browse_folder", map[string]any{"drive": "SSD 20", "path": "/abu dhabi f1 content es sport/edit file/"}, &sub)
	if sub.Path != "Abu Dhabi F1 Content ES Sport/EDIT FILE" || len(sub.Folders) != 1 || sub.Folders[0].Name != "Masks" {
		t.Fatalf("sub: %+v", sub)
	}
	if res := callTool(t, s, "browse_folder", map[string]any{"drive": "SSD 99"}, nil); !res.IsError {
		t.Fatal("unknown drive should be an error")
	}

	// Key in the URL, for agents that can't set headers.
	s2 := agentSession(t, srv.URL+"/mcp/"+testAgentKey, nil)
	callTool(t, s2, "list_drives", nil, &drives)
	if drives.Count != 1 {
		t.Fatalf("drives via URL key: %+v", drives)
	}
}

func TestAgentKeyTooShort(t *testing.T) {
	h := PhoneHandler(nil, Config{PhonePIN: "482913", AgentKey: "short"}, []byte("0123456789abcdef0123456789abcdef"))
	if w := call(h, "POST", "/mcp/short", `{}`, ""); w.Code != http.StatusNotFound && w.Code != http.StatusMethodNotAllowed {
		t.Fatalf("short key should leave /mcp off: %d", w.Code)
	}
}

func TestHumanBytes(t *testing.T) {
	for in, want := range map[int64]string{0: "0 bytes", 999: "999 bytes", 1_500_000_000: "1.5 GB", 486e9: "486 GB", 2e12: "2 TB", 1_234e9: "1.2 TB"} {
		if got := humanBytes(in); got != want {
			t.Errorf("humanBytes(%d) = %q, want %q", in, got, want)
		}
	}
}
