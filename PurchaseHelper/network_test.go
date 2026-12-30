package main

import (
	"archive/zip"
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// Tests only exercise request policy, pinned metadata and synthetic ZIP files.
// They never call Client.Do, connect to a phone or use any account.
func networkTestRequest(t *testing.T, target string) *http.Request {
	t.Helper()
	req, err := http.NewRequest(http.MethodGet, target, nil)
	if err != nil {
		t.Fatal(err)
	}
	return req
}

func TestStoreTransportAndClones(t *testing.T) {
	previous := http.DefaultTransport
	defer func() { http.DefaultTransport = previous }()
	original := &http.Transport{Proxy: http.ProxyFromEnvironment}
	http.DefaultTransport = original
	restrictNetwork()
	for _, tr := range []*http.Transport{original, original.Clone(), original.Clone().Clone()} {
		if tr.Proxy == nil || tr.TLSClientConfig != nil && tr.TLSClientConfig.InsecureSkipVerify {
			t.Fatal("unexpected transport")
		}
		for _, target := range []string{
			"https://init.itunes.apple.com/bag.xml",
			"https://AUTH.ITUNES.APPLE.COM:443/",
			"https://updates.cdn-apple.com/image",
			"https://is1-ssl.mzstatic.com/image",
		} {
			if proxy, err := tr.Proxy(networkTestRequest(t, target)); proxy != nil || err != nil {
				t.Fatalf("allowed target blocked or proxied: %s", target)
			}
		}
		for _, target := range []string{
			"http://apps.apple.com/", "https://apps.apple.com:8080/",
			"https://localhost/", "https://127.0.0.1/", "https://[::1]/", "https://x.invalid/",
			"https://example.invalid@itunes.apple.com/", "https://apple.com.example.invalid/",
			"https://spoofapple.com/", "https://.apple.com/", "https://x..apple.com/",
			"https://apps.apple.com./", "https://files.pythonhosted.org/",
		} {
			if proxy, err := tr.Proxy(networkTestRequest(t, target)); proxy != nil || err == nil {
				t.Fatalf("denied target allowed: %s", target)
			}
		}
		req := networkTestRequest(t, "https://apps.apple.com/")
		req.Host = "other.invalid"
		if _, err := tr.Proxy(req); err == nil {
			t.Fatal("host override accepted")
		}
	}
}

func TestPreloadOnlyUsesPinnedAsset(t *testing.T) {
	for _, arch := range []string{"amd64", "arm64"} {
		spec, err := runtimeForMac(arch)
		if err != nil {
			t.Fatal(err)
		}
		for _, digest := range []string{spec.archive, spec.library} {
			if raw, err := hex.DecodeString(digest); err != nil || len(raw) != sha256.Size {
				t.Fatal("missing SHA-256 pin")
			}
		}
		req := networkTestRequest(t, spec.endpoint)
		if req.URL.Scheme != "https" || req.URL.Host != "files.pythonhosted.org" ||
			!strings.Contains(req.URL.Path, "/unicorn-2.1.4-") || !strings.HasSuffix(req.URL.Path, ".whl") {
			t.Fatal("unexpected runtime source")
		}
		client := wheelClient(spec)
		tr := client.Transport.(*http.Transport)
		if client.Jar != nil || client.CheckRedirect(req, nil) != http.ErrUseLastResponse {
			t.Fatal("unexpected session or redirect policy")
		}
		if proxy, err := tr.Proxy(req); err != nil || proxy != nil {
			t.Fatal("pinned asset not allowed")
		}
		if _, err := appleOnly(req); err == nil {
			t.Fatal("runtime host allowed during store access")
		}
		for _, target := range []string{spec.endpoint + "?other=1", "https://apps.apple.com/", spec.endpoint + ".zip"} {
			if _, err := tr.Proxy(networkTestRequest(t, target)); err == nil {
				t.Fatal("unexpected URL allowed during preparation")
			}
		}
		req.Header.Set("Cookie", "synthetic=1")
		if _, err := tr.Proxy(req); err == nil {
			t.Fatal("cookie allowed on preparation request")
		}
	}
	if _, err := runtimeForMac("unsupported"); err == nil {
		t.Fatal("unknown CPU supported")
	}
}

func networkTestDigest(data []byte) string {
	sum := sha256.Sum256(data)
	return hex.EncodeToString(sum[:])
}

func networkTestArchive(t *testing.T, entries ...string) ([]byte, runtimeWheel) {
	t.Helper()
	var buffer bytes.Buffer
	file := []byte("local test data")
	w := zip.NewWriter(&buffer)
	for _, name := range entries {
		f, err := w.Create(name)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := f.Write(file); err != nil {
			t.Fatal(err)
		}
	}
	if err := w.Close(); err != nil {
		t.Fatal(err)
	}
	return buffer.Bytes(), runtimeWheel{
		archive: networkTestDigest(buffer.Bytes()),
		library: networkTestDigest(file),
	}
}

func TestRuntimeCacheAndIntegrity(t *testing.T) {
	data, spec := networkTestArchive(t, "ignored.txt", runtimeMember)
	home := t.TempDir()
	cache := filepath.Join(home, "Library", "Caches")
	dir, err := runtimeDirectory(home, cache, spec.library)
	if err != nil {
		t.Fatal(err)
	}
	if dir != filepath.Join(cache, "ipatool", "unicorn", "2.1.4", spec.library) {
		t.Fatal("unexpected library path")
	}
	path := filepath.Join(dir, runtimeLibrary)
	if ok, err := runtimeReady(path, spec.library); ok || err != nil {
		t.Fatal("expected a cold cache")
	}
	if err := installRuntimeWheel(dir, spec, data); err != nil {
		t.Fatal(err)
	}
	files, err := os.ReadDir(dir)
	if err != nil || len(files) != 1 || files[0].Name() != runtimeLibrary {
		t.Fatal("extra files extracted")
	}
	if ok, err := runtimeReady(path, spec.library); !ok || err != nil {
		t.Fatal("verified cache rejected")
	}
	if err := os.WriteFile(path, []byte("changed"), 0600); err != nil {
		t.Fatal(err)
	}
	if ok, err := runtimeReady(path, spec.library); ok || !errors.Is(err, errInvalidRuntime) {
		t.Fatal("changed cache accepted")
	}
}

func TestRuntimeRejectsInvalidArchives(t *testing.T) {
	dir := t.TempDir()
	for _, names := range [][]string{{"wrong/file"}, {runtimeMember, runtimeMember}} {
		data, spec := networkTestArchive(t, names...)
		if err := installRuntimeWheel(dir, spec, data); !errors.Is(err, errInvalidRuntime) {
			t.Fatal("ambiguous or missing library accepted")
		}
	}
	data, spec := networkTestArchive(t, runtimeMember)
	changed := spec
	changed.library = strings.Repeat("0", 64)
	if err := installRuntimeWheel(dir, changed, data); !errors.Is(err, errInvalidRuntime) {
		t.Fatal("wrong library hash accepted")
	}
	data[0] ^= 1
	if err := installRuntimeWheel(dir, spec, data); !errors.Is(err, errInvalidRuntime) {
		t.Fatal("changed archive accepted")
	}
	if files, err := os.ReadDir(dir); err != nil || len(files) != 0 {
		t.Fatal("failed installation left files")
	}
}

func TestRuntimeRejectsLinkedCache(t *testing.T) {
	home := t.TempDir()
	cache := filepath.Join(home, "Library")
	if err := os.Symlink(t.TempDir(), cache); err != nil {
		t.Fatal(err)
	}
	if _, err := runtimeDirectory(home, cache, strings.Repeat("1", 64)); err == nil {
		t.Fatal("linked directory accepted")
	}
	data := []byte("sample")
	dest := filepath.Join(home, "real")
	if err := os.WriteFile(dest, data, 0600); err != nil {
		t.Fatal(err)
	}
	link := filepath.Join(home, runtimeLibrary)
	if err := os.Symlink(dest, link); err != nil {
		t.Fatal(err)
	}
	if ok, err := runtimeReady(link, networkTestDigest(data)); err == nil || ok {
		t.Fatal("linked cache file accepted")
	}
}
