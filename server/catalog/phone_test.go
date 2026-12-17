package catalog

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"

	"github.com/pocketbase/pocketbase/tests"
)

func TestSearchWords(t *testing.T) {
	got := strings.Join(indexWords("ClientX_FinalCut-v3_240312"), " ")
	want := "client x final cut v 3 240312 mar march 2024"
	if got != want {
		t.Fatalf("indexWords = %q, want %q", got, want)
	}
}

func phoneTestApp(t *testing.T) (*tests.TestApp, http.Handler) {
	t.Helper()
	app, err := tests.NewTestApp()
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(app.Cleanup)
	if err := EnsureSchema(app); err != nil {
		t.Fatal(err)
	}
	mac := &Device{ID: "mac1", Name: "Shahin’s MacBook Pro"}
	info := DriveInfo{Name: "SSD 20", FSType: "exfat", Capacity: 2e12, Used: 8e11}
	if _, err := MountDrive(app, "d20", info, mac, now()-60); err != nil {
		t.Fatal(err)
	}
	folders := []json.RawMessage{
		json.RawMessage(`{"p":"Abu Dhabi F1 Content ES Sport","s":486000000000,"f":3,"lc":1797512784}`),
		json.RawMessage(`{"p":"Abu Dhabi F1 Content ES Sport/EDIT FILE","s":38000000000,"f":1}`),
		json.RawMessage(`{"p":"Abu Dhabi F1 Content ES Sport/EDIT FILE/Masks","s":1000}`),
		json.RawMessage(`{"p":"Dubai Marina_240312","s":201000000000}`),
	}
	if _, err := PutSnapshot(app, "d20", Snapshot{Drive: info, Folders: folders}, mac); err != nil {
		t.Fatal(err)
	}
	return app, PhoneHandler(app, Config{PhonePIN: "482913"}, []byte("0123456789abcdef0123456789abcdef"))
}

func call(h http.Handler, method, target, body, cookie string) *httptest.ResponseRecorder {
	r := httptest.NewRequest(method, target, strings.NewReader(body))
	if cookie != "" {
		r.Header.Set("Cookie", cookie)
	}
	w := httptest.NewRecorder()
	h.ServeHTTP(w, r)
	return w
}

func TestPhonePIN(t *testing.T) {
	_, h := phoneTestApp(t)

	if w := call(h, "GET", "/api/drives", "", ""); w.Code != http.StatusUnauthorized {
		t.Fatalf("drives without the PIN: %d", w.Code)
	}
	if w := call(h, "GET", "/", "", ""); w.Code != http.StatusOK || !strings.Contains(w.Body.String(), "SSD Pety") {
		t.Fatalf("page: %d", w.Code)
	}
	if w := call(h, "GET", "/", "", ""); !strings.Contains(w.Header().Get("X-Robots-Tag"), "noindex") {
		t.Fatal("page can be indexed by search engines")
	}
	if w := call(h, "POST", "/api/unlock", `{"pin":"000000"}`, ""); w.Code != http.StatusUnauthorized {
		t.Fatalf("wrong PIN: %d", w.Code)
	}
	w := call(h, "POST", "/api/unlock", `{"pin":"482913"}`, "")
	if w.Code != http.StatusOK {
		t.Fatalf("right PIN: %d", w.Code)
	}
	cookie := w.Result().Cookies()[0]
	if !cookie.HttpOnly {
		t.Fatal("cookie must be HttpOnly")
	}
	jar := cookie.Name + "=" + cookie.Value
	if w := call(h, "GET", "/api/drives", "", jar); w.Code != http.StatusOK || !strings.Contains(w.Body.String(), "Shahin") {
		t.Fatalf("drives with the PIN: %d %s", w.Code, w.Body.String())
	}
	// A forged or tampered cookie doesn't work.
	if w := call(h, "GET", "/api/drives", "", jar+"0"); w.Code != http.StatusUnauthorized {
		t.Fatalf("tampered cookie: %d", w.Code)
	}
	// A different PIN signs everyone out.
	other := PhoneHandler(nil, Config{PhonePIN: "111111"}, []byte("0123456789abcdef0123456789abcdef"))
	if w := call(other, "GET", "/api/status", "", jar); !strings.Contains(w.Body.String(), `"unlocked":false`) {
		t.Fatalf("old cookie after a PIN change: %s", w.Body.String())
	}
}

func TestPhoneLockout(t *testing.T) {
	_, h := phoneTestApp(t)
	for i := 0; i < pinMaxFailures; i++ {
		call(h, "POST", "/api/unlock", `{"pin":"1"}`, "")
	}
	if w := call(h, "POST", "/api/unlock", `{"pin":"482913"}`, ""); w.Code != http.StatusTooManyRequests {
		t.Fatalf("after %d wrong PINs: %d", pinMaxFailures, w.Code)
	}
}

func TestPhoneSearchAndFolders(t *testing.T) {
	_, h := phoneTestApp(t)
	w := call(h, "POST", "/api/unlock", `{"pin":"482913"}`, "")
	c := w.Result().Cookies()[0]
	jar := c.Name + "=" + c.Value

	var res struct {
		Total int
		Hits  []struct{ Drive, Path string }
	}
	for _, q := range []string{"abu dhabi f1", "abu dhab", "dhaby", "march 2024"} {
		w = call(h, "GET", "/api/search?q="+url.QueryEscape(q), "", jar)
		if err := json.Unmarshal(w.Body.Bytes(), &res); err != nil || res.Total == 0 {
			t.Fatalf("search %q found nothing: %s", q, w.Body.String())
		}
	}
	w = call(h, "GET", "/api/search?q=abu+dhabi+f1", "", jar)
	_ = json.Unmarshal(w.Body.Bytes(), &res)
	if res.Hits[0].Path != "Abu Dhabi F1 Content ES Sport" {
		t.Fatalf("best hit: %+v", res.Hits[0])
	}

	var fl struct {
		Folders []struct {
			Name   string
			Inside int
		}
	}
	w = call(h, "GET", "/api/folders?drive=d20&path=", "", jar)
	_ = json.Unmarshal(w.Body.Bytes(), &fl)
	if len(fl.Folders) != 2 || fl.Folders[0].Inside != 1 {
		t.Fatalf("top level: %s", w.Body.String())
	}
	w = call(h, "GET", "/api/folders?drive=d20&path="+url.QueryEscape("Abu Dhabi F1 Content ES Sport/EDIT FILE"), "", jar)
	_ = json.Unmarshal(w.Body.Bytes(), &fl)
	if len(fl.Folders) != 1 || fl.Folders[0].Name != "Masks" {
		t.Fatalf("subfolder: %s", w.Body.String())
	}
	if w := call(h, "GET", "/api/folders?drive=nope", "", jar); w.Code != http.StatusNotFound {
		t.Fatalf("unknown drive: %d", w.Code)
	}
}
