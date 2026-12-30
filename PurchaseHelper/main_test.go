// Offline protocol and storage checks. No real Apple client is constructed.
// All account data, app records and ZIPs are synthetic and local to the tests.
package main

import (
	"archive/zip"
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/majd/ipatool/v2/pkg/appstore"
)

const (
	fakeEmail    = "fixture@example.invalid"
	fakePassword = "fixture-password-never-send"
	fakeCode     = "021743"
	fakeToken    = "fixture-session-token"
	fakeDetail   = "internal-detail-not-for-ui"
)

var fixtureApp = appstore.App{ID: 1729, Name: "Тест", BundleID: "org.example.fixture", Version: "2.1"}

type fakeStore struct {
	login    func(appstore.LoginInput) (appstore.LoginOutput, error)
	history  func(appstore.OwnedAppsInput) (appstore.OwnedAppsOutput, error)
	download func(appstore.DownloadInput) (appstore.DownloadOutput, error)
}

var _ storeClient = (*fakeStore)(nil)

func (f *fakeStore) Login(in appstore.LoginInput) (appstore.LoginOutput, error) {
	if f.login != nil {
		return f.login(in)
	}
	return loginResult(), nil
}

func (f *fakeStore) OwnedApps(in appstore.OwnedAppsInput) (appstore.OwnedAppsOutput, error) {
	if f.history != nil {
		return f.history(in)
	}
	return appstore.OwnedAppsOutput{Page: in.Page, TotalCount: 1, Results: []appstore.App{fixtureApp}}, nil
}

func (f *fakeStore) Download(in appstore.DownloadInput) (appstore.DownloadOutput, error) {
	if f.download == nil {
		panic("unexpected download")
	}
	return f.download(in)
}

func loginResult() appstore.LoginOutput {
	// Exercise removal of a password even if the upstream client returns one.
	return appstore.LoginOutput{Account: appstore.Account{Password: fakePassword, PasswordToken: fakeToken}}
}

func loginRequest() request {
	return request{Op: "login", Email: fakeEmail, Password: fakePassword}
}

func checkPublic(t *testing.T, data []byte) {
	t.Helper()
	for _, marker := range []string{fakeEmail, fakePassword, fakeCode, fakeToken, fakeDetail} {
		if bytes.Contains(data, []byte(marker)) {
			t.Fatal("private input or upstream diagnostics reached the response")
		}
	}
}

func expectFailure(t *testing.T, out response, reason string) {
	t.Helper()
	data, err := json.Marshal(out)
	if err != nil {
		t.Fatal(err)
	}
	checkPublic(t, data)
	if out.Kind != "failure" || out.Error != reason || out.ID != 0 || len(out.Items) != 0 {
		t.Fatalf("expected a bounded failure of type %s", reason)
	}
}

func TestLoginWithCode(t *testing.T) {
	calls := 0
	f := &fakeStore{}
	f.login = func(in appstore.LoginInput) (appstore.LoginOutput, error) {
		calls++
		if in.Email != fakeEmail || in.Password != fakePassword {
			t.Fatal("incorrect login input")
		}
		if calls == 1 && in.AuthCode == "" {
			return appstore.LoginOutput{}, appstore.ErrAuthCodeRequired
		}
		if calls != 2 || in.AuthCode != fakeCode {
			t.Fatal("expected exactly one confirmation")
		}
		return loginResult(), nil
	}
	f.history = func(in appstore.OwnedAppsInput) (appstore.OwnedAppsOutput, error) {
		if in.Account.Password != "" || in.Account.PasswordToken != fakeToken {
			t.Fatal("history should receive a session without a password")
		}
		return appstore.OwnedAppsOutput{Page: 1}, nil
	}
	s := &session{store: f}
	if out := s.handle(loginRequest()); out.Kind != "code" || s.challenge == nil || s.account != nil {
		t.Fatal("missing challenge")
	}
	pending := s.challenge
	out := s.handle(request{Op: "code", Code: fakeCode})
	if out.Kind != "page" || calls != 2 || s.challenge != nil || s.account == nil || s.account.Password != "" {
		t.Fatal("second step did not complete cleanly")
	}
	if pending.Password != "" || pending.Email != "" || pending.AuthCode != "" {
		t.Fatal("challenge still contains credentials")
	}
	expectFailure(t, s.handle(request{Op: "code", Code: fakeCode}), "input")
}

func TestLoginWithoutCodeAndSessionProtocol(t *testing.T) {
	var in, out bytes.Buffer
	for _, req := range []request{loginRequest(), {Op: "stop"}, {Op: "page"}} {
		if err := json.NewEncoder(&in).Encode(req); err != nil {
			t.Fatal(err)
		}
	}
	s := &session{store: &fakeStore{}}
	serve(&in, &out, s)
	checkPublic(t, out.Bytes())
	d := json.NewDecoder(&out)
	var ready, page, extra response
	if d.Decode(&ready) != nil || ready.Kind != "login" || d.Decode(&page) != nil || page.Kind != "page" ||
		len(page.Items) != 1 || page.Items[0].ID != fixtureApp.ID || !errors.Is(d.Decode(&extra), io.EOF) {
		t.Fatal("expected login prompt and one page, followed by a clean stop")
	}
	if s.challenge != nil || s.account == nil || s.account.Password != "" {
		t.Fatal("password retained after single-step login")
	}
}

func TestRejectedCodeClearsChallenge(t *testing.T) {
	calls := 0
	f := &fakeStore{}
	f.login = func(in appstore.LoginInput) (appstore.LoginOutput, error) {
		calls++
		if calls == 1 {
			return appstore.LoginOutput{}, appstore.ErrAuthCodeRequired
		}
		return appstore.LoginOutput{}, fmt.Errorf("%s %s: %w", in.Password, in.AuthCode, appstore.ErrInvalidAuthCode)
	}
	s := &session{store: f}
	if s.handle(loginRequest()).Kind != "code" || s.challenge == nil {
		t.Fatal("expected a pending challenge")
	}
	pending := s.challenge
	expectFailure(t, s.handle(request{Op: "code", Code: "12345x"}), "input")
	if calls != 1 {
		t.Fatal("invalid format reached the store")
	}
	expectFailure(t, s.handle(request{Op: "code", Code: fakeCode}), "code")
	if calls != 2 || s.account != nil || s.challenge != nil || pending.Password != "" {
		t.Fatal("failed confirmation retained login state")
	}
}

func TestTransientStore(t *testing.T) {
	var storage transientStore
	raw := []byte(fakePassword)
	if err := storage.Set("account", raw); err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(raw, make([]byte, len(raw))) || len(storage.state) != 0 {
		t.Fatal("account was retained or the supplied buffer was not cleared")
	}
	if _, err := storage.Get("account"); !errors.Is(err, os.ErrNotExist) {
		t.Fatal("account must not be retrievable")
	}
	state := []byte("local")
	if err := storage.Set("temporary", state); err != nil {
		t.Fatal(err)
	}
	state[0] = 'Z'
	copy1, err := storage.Get("temporary")
	if err != nil || string(copy1) != "local" {
		t.Fatal("stored state depends on its input buffer")
	}
	copy1[0] = 'A'
	if copy2, err := storage.Get("temporary"); err != nil || string(copy2) != "local" {
		t.Fatal("Get must return an independent copy")
	}
	if err := storage.Remove("temporary"); err != nil || len(storage.state) != 0 {
		t.Fatal("temporary state was not removed")
	}
}

func TestErrorsAreBounded(t *testing.T) {
	detail := fmt.Errorf("%s %s %s %s %s", fakeEmail, fakePassword, fakeToken, fakeCode, fakeDetail)
	f := &fakeStore{}
	s := &session{store: f}
	f.login = func(appstore.LoginInput) (appstore.LoginOutput, error) {
		return loginResult(), fmt.Errorf("%v: %w", detail, appstore.ErrInvalidCredentials)
	}
	expectFailure(t, s.handle(loginRequest()), "credentials")
	f.login = func(appstore.LoginInput) (appstore.LoginOutput, error) {
		return loginResult(), detail
	}
	expectFailure(t, s.handle(loginRequest()), "login")
	f.login = nil
	f.history = func(appstore.OwnedAppsInput) (appstore.OwnedAppsOutput, error) {
		return appstore.OwnedAppsOutput{}, detail
	}
	expectFailure(t, s.handle(loginRequest()), "history")
}

func TestIPhonePagesAndSelection(t *testing.T) {
	const size = appstore.MaxOwnedAppsLimit
	calls := 0
	f := &fakeStore{}
	f.history = func(in appstore.OwnedAppsInput) (appstore.OwnedAppsOutput, error) {
		calls++
		if in.Platform != appstore.PlatformIPhone || in.Limit != size || in.Page != calls || calls > 2 {
			t.Fatal("unexpected platform, page or page size")
		}
		page := appstore.OwnedAppsOutput{Page: in.Page, TotalCount: size + 2}
		if in.Page == 1 {
			for id := 1; id <= size; id++ {
				page.Results = append(page.Results, appstore.App{ID: int64(id), Name: "Demo"})
			}
		} else {
			page.Results = []appstore.App{{ID: 1, Name: "Repeated"}, fixtureApp}
		}
		return page, nil
	}
	s := &session{store: f, folder: t.TempDir()}
	expectFailure(t, s.handle(request{Op: "download", ID: fixtureApp.ID}), "state")
	first := s.handle(loginRequest())
	if first.Kind != "page" || !first.More || first.Total != size+2 || len(first.Items) != size {
		t.Fatal("unexpected first page")
	}
	// Not yet seen in the owner's history, so even a genuine-looking ID is rejected.
	expectFailure(t, s.handle(request{Op: "download", ID: fixtureApp.ID}), "unowned")
	second := s.handle(request{Op: "page"})
	if second.Kind != "page" || second.More || len(second.Items) != 1 || second.Items[0].ID != fixtureApp.ID ||
		len(s.owned) != size+1 {
		t.Fatal("second page should extend the history and skip duplicate IDs")
	}
	expectFailure(t, s.handle(request{Op: "page"}), "state")
	expectFailure(t, s.handle(request{Op: "download", ID: -1}), "unowned")
	expectFailure(t, s.handle(request{Op: "download", ID: 99999}), "unowned")
}

// A metadata fixture only, with neither an executable nor a real App Store receipt.
func writeFixture(t *testing.T, path string, entries ...string) {
	t.Helper()
	var data bytes.Buffer
	w := zip.NewWriter(&data)
	for _, xml := range entries {
		part, err := w.Create("iTunesMetadata.plist")
		if err != nil {
			t.Fatal(err)
		}
		if _, err := io.WriteString(part, xml); err != nil {
			t.Fatal(err)
		}
	}
	if err := w.Close(); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, data.Bytes(), 0644); err != nil {
		t.Fatal(err)
	}
}

func metadata(id, bundle string) string {
	return `<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>itemId</key>` +
		id + `<key>softwareVersionBundleId</key><string>` + bundle + `</string></dict></plist>`
}

func TestReceiptChecks(t *testing.T) {
	path := filepath.Join(t.TempDir(), "demo.ipa")
	ok := metadata("<integer>1729</integer>", fixtureApp.BundleID)
	cases := []struct {
		name    string
		entries []string
		accept  bool
	}{
		{"integer", []string{ok}, true},
		{"string", []string{metadata("<string>1729</string>", fixtureApp.BundleID)}, true},
		{"different item", []string{metadata("<integer>9</integer>", fixtureApp.BundleID)}, false},
		{"different bundle", []string{metadata("<integer>1729</integer>", "org.example.other")}, false},
		{"duplicate", []string{ok, ok}, false},
		{"invalid plist", []string{"<broken>"}, false},
		{"missing metadata", nil, false},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			writeFixture(t, path, tc.entries...)
			if matchesReceipt(path, fixtureApp) != tc.accept {
				t.Fatal("wrong receipt verdict")
			}
		})
	}
}

func TestDownloadIsPrivateAndBoundToPurchase(t *testing.T) {
	for _, tc := range []struct {
		name, failure string
		err           error
	}{
		{"downloaded", "", nil},
		{"wrong item", "mismatch", nil},
		{"license", "license", appstore.ErrLicenseRequired},
		{"expired", "expired", appstore.ErrPasswordTokenExpired},
		{"upstream error", "download", errors.New(fakeDetail)},
	} {
		t.Run(tc.name, func(t *testing.T) {
			folder := t.TempDir()
			f := &fakeStore{}
			f.download = func(in appstore.DownloadInput) (appstore.DownloadOutput, error) {
				if in.App.ID != fixtureApp.ID || in.Platform != appstore.PlatformIPhone || !in.ApplySinfs ||
					in.Account.Password != "" || in.Account.PasswordToken != fakeToken {
					t.Fatal("unexpected purchase, platform or session")
				}
				if _, ok := in.Context.Deadline(); !ok {
					t.Fatal("missing timeout")
				}
				dir := filepath.Dir(in.OutputPath)
				stat, err := os.Stat(dir)
				if err != nil || !stat.IsDir() || stat.Mode().Perm()&0077 != 0 || filepath.Dir(dir) != folder ||
					!strings.HasPrefix(filepath.Base(dir), "transfer-") || filepath.Base(in.OutputPath) != "package.ipa" {
					t.Fatal("download outside a fresh private staging directory")
				}
				id := "<integer>1729</integer>"
				if tc.failure == "mismatch" {
					id = "<integer>100</integer>"
				}
				// Even a failed client can leave a partial file. None may be published.
				writeFixture(t, in.OutputPath, metadata(id, fixtureApp.BundleID))
				if tc.err != nil {
					return appstore.DownloadOutput{}, fmt.Errorf("%s: %w", fakeDetail, tc.err)
				}
				return appstore.DownloadOutput{DestinationPath: in.OutputPath}, nil
			}
			s := &session{store: f, folder: folder}
			if s.handle(loginRequest()).Kind != "page" {
				t.Fatal("offline login failed")
			}
			out := s.handle(request{Op: "download", ID: fixtureApp.ID})
			files, err := os.ReadDir(folder)
			if err != nil {
				t.Fatal(err)
			}
			if tc.failure != "" {
				expectFailure(t, out, tc.failure)
				if len(files) != 0 {
					t.Fatal("failed operation left a staging directory or published a file")
				}
				return
			}
			if out.Kind != "download" || out.ID != fixtureApp.ID || len(files) != 1 || files[0].Name() != "1729.ipa" {
				t.Fatal("expected only the owner's completed download")
			}
			info, err := files[0].Info()
			if err != nil || !info.Mode().IsRegular() || info.Mode().Perm() != 0600 {
				t.Fatal("insecure destination permissions")
			}
		})
	}
}
