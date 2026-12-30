// A short-lived client for the signed-in owner's iPhone purchases.
// No command line credentials, saved account, CLI keyring, web server or log.
package main

import (
    "bufio"
    "context"
    "encoding/json"
    "errors"
    "io"
    "net/http/cookiejar"
    "os"
    "path/filepath"
    "runtime"
    "strconv"
    "strings"
    "sync"
    "syscall"
    "time"
    "unicode"

    "github.com/majd/ipatool/v2/pkg/appstore"
    "github.com/majd/ipatool/v2/pkg/util/machine"
    "github.com/majd/ipatool/v2/pkg/util/operatingsystem"
)

type transientCookies struct { *cookiejar.Jar }
func (transientCookies) Save() error { return nil }

// The library passes serialized credentials to Set even in library mode.
// Discard that record. Protocol state used during login lives only in this process.
type transientStore struct {
    mu sync.Mutex
    state map[string][]byte
}

func (m *transientStore) Get(k string) ([]byte, error) {
    m.mu.Lock()
    defer m.mu.Unlock()
    v, ok := m.state[k]
    if !ok { return nil, os.ErrNotExist }
    return append([]byte(nil), v...), nil
}
func (m *transientStore) Set(k string, v []byte) error {
    if k == "account" { clear(v); return nil }
    m.mu.Lock()
    defer m.mu.Unlock()
    if m.state == nil { m.state = make(map[string][]byte) }
    clear(m.state[k])
    m.state[k] = append([]byte(nil), v...)
    return nil
}
func (m *transientStore) Remove(k string) error {
    m.mu.Lock()
    defer m.mu.Unlock()
    clear(m.state[k])
    delete(m.state, k)
    return nil
}

// Deliberately expose no purchase, search, account export or token refresh method.
type storeClient interface {
    Login(appstore.LoginInput) (appstore.LoginOutput, error)
    OwnedApps(appstore.OwnedAppsInput) (appstore.OwnedAppsOutput, error)
    Download(appstore.DownloadInput) (appstore.DownloadOutput, error)
}

type request struct {
    Op string `json:"op"`
    Email string `json:"email"`
    Password string `json:"password"`
    Code string `json:"code"`
    ID int64 `json:"id"`
}
type item struct {
    ID int64 `json:"id"`
    Name string `json:"name"`
    Bundle string `json:"bundleID"`
    Version string `json:"version"`
}
type response struct {
    Kind string `json:"kind"`
    ID int64 `json:"id,omitempty"`
    Items []item `json:"items,omitempty"`
    More bool `json:"more,omitempty"`
    Total int `json:"total,omitempty"`
    Error string `json:"error,omitempty"`
}
type session struct {
    store storeClient
    folder string
    challenge *appstore.LoginInput
    account *appstore.Account
    owned map[int64]appstore.App
    page int
    end bool
}
func failure(reason string) response { return response{Kind:"failure", Error:reason} }

func (s *session) handle(req request) response {
    switch req.Op {
    case "login":
        if s.account != nil || s.challenge != nil || len(req.Email) > 320 || req.Email == "" ||
           req.Password == "" || len(req.Password)>4096 || strings.ContainsAny(req.Email, "\r\n\x00") {
            return failure("input")
        }
        return s.signIn(appstore.LoginInput{Email:req.Email,Password:req.Password})
    case "code":
        if s.challenge == nil || len(req.Code)!=6 || strings.Trim(req.Code,"0123456789")!="" { return failure("input") }
        input := *s.challenge
        *s.challenge = appstore.LoginInput{}
        s.challenge = nil
        input.AuthCode = req.Code
        return s.signIn(input)
    case "page":
        if s.account != nil && !s.end { return s.list() }
    case "download":
        if s.account != nil { return s.download(req.ID) }
    }
    return failure("state")
}

func (s *session) signIn(input appstore.LoginInput) response {
    logged, err := s.store.Login(input)
    if errors.Is(err,appstore.ErrAuthCodeRequired) && input.AuthCode=="" {
        s.challenge = &input
        return response{Kind:"code"}
    }
    input = appstore.LoginInput{}
    logged.Account.Password = ""
    if err != nil {
        if errors.Is(err,appstore.ErrInvalidCredentials) { return failure("credentials") }
        if errors.Is(err,appstore.ErrInvalidAuthCode) || errors.Is(err,appstore.ErrAuthCodeRequired) { return failure("code") }
        return failure("login")
    }
    if logged.Account.PasswordToken == "" { return failure("login") }
    s.account = &logged.Account
    s.owned = make(map[int64]appstore.App)
    return s.list()
}

func safeLabel(src string, length int) string {
    if len(src)>length || strings.Contains(src,"@") || strings.IndexFunc(src,func(r rune)bool {
        return unicode.IsControl(r) || unicode.Is(unicode.Cf, r)
    })>=0 { return "" }
    return strings.TrimSpace(src)
}

func (s *session) list() response {
    page := s.page+1
    const size=appstore.MaxOwnedAppsLimit
    result,err:=s.store.OwnedApps(appstore.OwnedAppsInput{Account:*s.account, Page:page,Limit:size,Platform:appstore.PlatformIPhone})
    if errors.Is(err,appstore.ErrPasswordTokenExpired) { return failure("expired") }
    if err!=nil || result.Page!=page || result.TotalCount<0 || len(result.Results)>size { return failure("history") }
    var items []item
    for _,a:=range result.Results {
        if a.ID<=0 || a.ID>999999999999 || safeLabel(a.BundleID,255)!=a.BundleID { continue }
        if _, seen:=s.owned[a.ID]; seen { continue }
        name:=safeLabel(a.Name,512)
        if name=="" { name="App Store · "+strconv.FormatInt(a.ID,10) }
        items=append(items,item{a.ID,name,a.BundleID,safeLabel(a.Version,64)})
        s.owned[a.ID]=a
    }
    s.page=page
    s.end=page>=100 || len(result.Results)==0 || page*size>=result.TotalCount
    return response{Kind:"page", Items:items,More:!s.end,Total:result.TotalCount}
}

func (s *session) download(id int64) response {
    app,ok:=s.owned[id]
    if !ok || id<=0 || app.ID!=id { return failure("unowned") }
    // No user-provided paths. Each download runs in a brand-new private directory.
    dir,err:=os.MkdirTemp(s.folder,"transfer-")
    if err!=nil { return failure("storage") }
    defer os.RemoveAll(dir)
    dest:=filepath.Join(dir,"package.ipa")
    ctx,cancel:=context.WithTimeout(context.Background(),25*time.Minute)
    defer cancel()
    result,err:=s.store.Download(appstore.DownloadInput{Context:ctx,Account:*s.account,App:app,
        OutputPath:dest,Platform:appstore.PlatformIPhone,ApplySinfs:true})
    if errors.Is(err,appstore.ErrPasswordTokenExpired) { return failure("expired") }
    if errors.Is(err,appstore.ErrLicenseRequired) { return failure("license") }
    if err!=nil { return failure("download") }
    if result.DestinationPath!=dest || !matchesReceipt(dest,app) { return failure("mismatch") }
    final:=filepath.Join(s.folder,strconv.FormatInt(id,10)+".ipa")
    if os.Chmod(dest,0600)!=nil || os.Link(dest,final)!=nil { return failure("storage") }
    return response{Kind:"download",ID:id}
}

func serve(input io.Reader, output io.Writer, s *session) {
    r:=bufio.NewReaderSize(input,32768)
    w:=json.NewEncoder(output)
    if w.Encode(response{Kind:"login"})!=nil { return }
    for {
        timeout:=15*time.Minute
        if s.challenge!=nil { timeout=3*time.Minute }
        alarm:=time.AfterFunc(timeout,func(){os.Exit(0)})
        raw,err:=r.ReadSlice('\n')
        alarm.Stop()
        if err!=nil { return }
        var req request
        err=json.Unmarshal(raw,&req)
        clear(raw)
        if err!=nil || req.Op=="stop" { return }
        out:=s.handle(req)
        req=request{}
        if out.Kind=="page" { runtime.GC() }
        if w.Encode(out)!=nil { return }
        if out.Kind=="failure" && (s.account==nil || out.Error=="expired" || out.Error=="history" || out.Error=="state") { return }
    }
}

func main() {
    syscall.Umask(0077)
    _ = syscall.Setrlimit(syscall.RLIMIT_CORE,&syscall.Rlimit{Cur:0,Max:0})
    restrictNetwork()
    if len(os.Args)==2 && os.Args[1]=="--self-test" {
        // Offline startup check for the signed, bundled helper.
        _ = json.NewEncoder(os.Stdout).Encode(response{Kind:"offline"})
        return
    }
    if len(os.Args)!=1 { return }
    parent:=os.Getppid()
    go func(){
        for range time.Tick(2*time.Second) {
            if parent==1 || os.Getppid()!=parent { os.Exit(0) }
        }
    }()
    cwd,err:=os.Getwd()
    if err!=nil || !strings.HasPrefix(filepath.Base(cwd),"ZABSession-") { return }
    ctx,cancel:=context.WithTimeout(context.Background(),18*time.Minute)
    defer cancel()
    // Complete non-Apple dependency setup before requesting any user input.
    if preloadRuntime(ctx)!=nil {
        _ = json.NewEncoder(os.Stdout).Encode(failure("runtime"))
        return
    }
    if appstore.Prepare(ctx)!=nil {
        _ = json.NewEncoder(os.Stdout).Encode(failure("prepare"))
        return
    }
    jar,err:=cookiejar.New(nil)
    if err!=nil {return}
    system:=operatingsystem.New()
    client:=appstore.NewAppStore(appstore.Args{
        Keychain:&transientStore{}, CookieJar:transientCookies{jar},
        OperatingSystem:system, Machine:machine.New(machine.Args{OS:system}),
    })
    serve(os.Stdin,os.Stdout,&session{store:client,folder:cwd})
}
