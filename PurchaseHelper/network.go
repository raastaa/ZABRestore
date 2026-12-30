package main

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/sha256"
	"crypto/tls"
	"encoding/hex"
	"errors"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"time"
)

var errNetworkTarget = errors.New("network destination rejected")

// Call once, before Prepare, NewAppStore or any other work in this helper.
// ipatool v2.8.3 clones the concrete *http.Transport for multiple clients.
// Mutating the original before first use protects both these clones and the
// ordinary clients that use the default transport. Never use a proxy from env.
func restrictNetwork() {
	t := http.DefaultTransport.(*http.Transport)
	t.Proxy = appleOnly
	// Keep all requests on the regular RoundTrip path, including reused sockets.
	t.Protocols = &http.Protocols{}
	t.Protocols.SetHTTP1(true)
	t.ForceAttemptHTTP2 = false
}

func appleOnly(r *http.Request) (*url.URL, error) {
	if r == nil || r.URL == nil || r.URL.Scheme != "https" || r.URL.User != nil ||
		r.URL.Opaque != "" || r.URL.Fragment != "" || r.Method == http.MethodConnect {
		return nil, errNetworkTarget
	}
	host := r.URL.Hostname()
	if len(host) == 0 || len(host) > 253 ||
		(r.URL.Host != host && r.URL.Host != host+":443") ||
		(r.Host != "" && !strings.EqualFold(r.Host, r.URL.Host)) ||
		r.Header.Get("Host") != "" {
		return nil, errNetworkTarget
	}
	for _, label := range strings.Split(host, ".") {
		if len(label) == 0 || len(label) > 63 || label[0] == '-' || label[len(label)-1] == '-' {
			return nil, errNetworkTarget
		}
		for _, c := range label {
			if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '-') {
				return nil, errNetworkTarget
			}
		}
	}
	host = strings.ToLower(host)
	if strings.HasSuffix(host, ".apple.com") || strings.HasSuffix(host, ".cdn-apple.com") ||
		strings.HasSuffix(host, ".mzstatic.com") {
		return nil, nil
	}
	return nil, errNetworkTarget
}

// Only this dependency is allowed outside Apple's domains. Both checksums and
// the exact asset names match majd/ipatool v2.8.3 internal/sap/unicorn/artifact.go.
const (
	runtimeLibrary = "libunicorn.2.dylib"
	runtimeMember  = "unicorn/lib/" + runtimeLibrary
	runtimeLimit   = 64 << 20
)

type runtimeWheel struct {
	endpoint string
	archive  string
	library  string
}

func runtimeForMac(arch string) (runtimeWheel, error) {
	switch arch {
	case "arm64":
		return runtimeWheel{
			endpoint: "https://files.pythonhosted.org/packages/6c/ae/4943c6f8524d729ec7d5e69df6407ea05d710fe77471d91cecf3fc64eb57/unicorn-2.1.4-cp37-abi3-macosx_11_0_arm64.whl",
			archive:  "d6c93e0f60328d8f4a1792af3f834137a28050fcc2305f2ec01efe8558a9844e",
			library:  "7207c8e3d7a63118fb0bca73e01816797fd51b1d8a39a4cbc7abfd562ee59c85",
		}, nil
	case "amd64":
		return runtimeWheel{
			endpoint: "https://files.pythonhosted.org/packages/c8/a7/92b47771e2107a201632a199cec91e8a81ee8a071ca6b7e7d600d8c61ac9/unicorn-2.1.4-cp37-abi3-macosx_10_9_x86_64.whl",
			archive:  "2a6f738fab5fabffa56af1e7bbf16ea1e91466c342f8dc64f125bd70f36c6b80",
			library:  "51c4a6f3ce22628ecd3acd1c49b921a818ffb989ca2c473134cc7eb06094f256",
		}, nil
	default:
		return runtimeWheel{}, errors.New("unsupported runtime architecture")
	}
}

func wheelClient(spec runtimeWheel) *http.Client {
	return &http.Client{
		Timeout: 2 * time.Minute,
		CheckRedirect: func(*http.Request, []*http.Request) error {
			return http.ErrUseLastResponse
		},
		Transport: &http.Transport{
			Proxy: func(r *http.Request) (*url.URL, error) {
				if r == nil || r.URL == nil || r.Method != http.MethodGet ||
					r.URL.String() != spec.endpoint || r.Host != "files.pythonhosted.org" ||
					r.Header.Get("Host") != "" || r.Header.Get("Cookie") != "" ||
					r.Header.Get("Authorization") != "" || r.Header.Get("Proxy-Authorization") != "" {
					return nil, errNetworkTarget
				}
				return nil, nil
			},
			TLSClientConfig:       &tls.Config{MinVersion: tls.VersionTLS12},
			TLSHandshakeTimeout:   15 * time.Second,
			ResponseHeaderTimeout: 30 * time.Second,
			DisableCompression:    true,
			DisableKeepAlives:     true,
		},
	}
}

// The parent supplies a private HOME. Reject redirected cache components and
// keep installation in the content-addressed folder expected by ipatool.
func runtimeDirectory(home, cache, checksum string) (string, error) {
	relative, err := filepath.Rel(home, cache)
	if err != nil || !filepath.IsAbs(home) || !filepath.IsLocal(relative) {
		return "", errors.New("invalid runtime cache")
	}
	if decoded, e := hex.DecodeString(checksum); e != nil || len(decoded) != sha256.Size {
		return "", errors.New("invalid runtime digest")
	}
	path := home
	parts := filepath.Join(relative, "ipatool", "unicorn", "2.1.4", checksum)
	for _, part := range strings.Split(parts, string(filepath.Separator)) {
		path = filepath.Join(path, part)
		if err := os.Mkdir(path, 0700); err != nil && !errors.Is(err, os.ErrExist) {
			return "", errors.New("cannot create runtime cache")
		}
		info, err := os.Lstat(path)
		if err != nil || !info.IsDir() || (part == checksum && info.Mode().Perm()&0077 != 0) {
			return "", errors.New("untrusted runtime directory")
		}
	}
	return path, nil
}

var errInvalidRuntime = errors.New("runtime integrity check failed")

// A missing file is the only reason to download. Fail closed if a cached file
// exists but is not the expected regular library.
func runtimeReady(path, digest string) (bool, error) {
	info, err := os.Lstat(path)
	if errors.Is(err, os.ErrNotExist) {
		return false, nil
	}
	if err != nil || !info.Mode().IsRegular() || info.Size() < 1 || info.Size() > runtimeLimit {
		return false, errInvalidRuntime
	}
	f, err := os.Open(path)
	if err != nil {
		return false, errInvalidRuntime
	}
	defer f.Close()
	opened, err := f.Stat()
	if err != nil || !os.SameFile(info, opened) {
		return false, errInvalidRuntime
	}
	h := sha256.New()
	n, err := io.Copy(h, io.LimitReader(f, runtimeLimit+1))
	if err != nil || n != info.Size() || hex.EncodeToString(h.Sum(nil)) != digest {
		return false, errInvalidRuntime
	}
	return true, nil
}

func installRuntimeWheel(dir string, spec runtimeWheel, content []byte) error {
	if len(content) == 0 || len(content) > runtimeLimit {
		return errInvalidRuntime
	}
	sum := sha256.Sum256(content)
	if hex.EncodeToString(sum[:]) != spec.archive {
		return errInvalidRuntime
	}
	z, err := zip.NewReader(bytes.NewReader(content), int64(len(content)))
	if err != nil {
		return errInvalidRuntime
	}
	var member *zip.File
	for _, entry := range z.File {
		if entry.Name != runtimeMember {
			continue
		}
		if member != nil || !entry.Mode().IsRegular() || entry.Flags&1 != 0 ||
			entry.UncompressedSize64 == 0 || entry.UncompressedSize64 > runtimeLimit {
			return errInvalidRuntime
		}
		member = entry
	}
	if member == nil {
		return errInvalidRuntime
	}
	reader, err := member.Open()
	if err != nil {
		return errInvalidRuntime
	}
	defer reader.Close()
	tmp, err := os.CreateTemp(dir, ".unicorn-*")
	if err != nil {
		return errors.New("cannot create runtime library")
	}
	defer os.Remove(tmp.Name())
	h := sha256.New()
	n, copyErr := io.Copy(io.MultiWriter(h, tmp), io.LimitReader(reader, runtimeLimit+1))
	closeErr := tmp.Close()
	if copyErr != nil || closeErr != nil || uint64(n) != member.UncompressedSize64 ||
		hex.EncodeToString(h.Sum(nil)) != spec.library {
		return errInvalidRuntime
	}
	// No file name from the archive is ever used as a destination.
	dst := filepath.Join(dir, runtimeLibrary)
	if err := os.Rename(tmp.Name(), dst); err != nil {
		return errors.New("cannot publish runtime library")
	}
	if ok, err := runtimeReady(dst, spec.library); err != nil || !ok {
		return errInvalidRuntime
	}
	return nil
}

// Run before gathering account details. No cookies or Store state are shared.
func preloadRuntime(ctx context.Context) error {
	if runtime.GOOS != "darwin" {
		return errors.New("macOS is required")
	}
	spec, err := runtimeForMac(runtime.GOARCH)
	if err != nil {
		return err
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return errors.New("missing private home")
	}
	cache, err := os.UserCacheDir()
	if err != nil {
		return errors.New("missing private cache")
	}
	dir, err := runtimeDirectory(home, cache, spec.library)
	if err != nil {
		return err
	}
	if ok, err := runtimeReady(filepath.Join(dir, runtimeLibrary), spec.library); ok || err != nil {
		return err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, spec.endpoint, nil)
	if err != nil {
		return errNetworkTarget
	}
	client := wheelClient(spec)
	defer client.CloseIdleConnections()
	res, err := client.Do(req)
	if err != nil {
		return errors.New("runtime download unavailable")
	}
	defer res.Body.Close()
	if res.StatusCode != http.StatusOK || res.ContentLength > runtimeLimit {
		return errors.New("runtime download refused")
	}
	body, err := io.ReadAll(io.LimitReader(res.Body, runtimeLimit+1))
	if err != nil {
		return errors.New("runtime download incomplete")
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	return installRuntimeWheel(dir, spec, body)
}
