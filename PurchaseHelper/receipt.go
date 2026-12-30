package main

import (
    "archive/zip"
    "io"
    "os"
    "strconv"
    "strings"

    "github.com/majd/ipatool/v2/pkg/appstore"
    "howett.net/plist"
)

// Confirm the numeric ID if the Store supplies it. Swift additionally checks
// the application's own Info.plist and compares its bundle ID with the purchase.
func matchesReceipt(path string, expected appstore.App) bool {
    info,err:=os.Lstat(path)
    if err!=nil || !info.Mode().IsRegular() || info.Size()<=0 || info.Size()>=1<<32 { return false }
    z,err:=zip.OpenReader(path)
    if err!=nil { return false }
    defer z.Close()
    var receipt *zip.File
    for _,f:=range z.File {
        if !strings.EqualFold(f.Name,"iTunesMetadata.plist") {continue}
        if receipt!=nil || f.Name!="iTunesMetadata.plist" || f.UncompressedSize64>2<<20 {return false}
        receipt=f
    }
    if receipt==nil {return false}
    r,err:=receipt.Open()
    if err!=nil {return false}
    defer r.Close()
    data,err:=io.ReadAll(io.LimitReader(r,(2<<20)+1))
    if err!=nil || len(data)>2<<20 {return false}
    var fields map[string]interface{}
    if _,err:=plist.Unmarshal(data,&fields);err!=nil {return false}
    if b,ok:=fields["softwareVersionBundleId"].(string);ok && b!="" && expected.BundleID!="" && !strings.EqualFold(b,expected.BundleID) {
        return false
    }
    raw,present:=fields["itemId"]
    if !present {return expected.BundleID!=""}
    switch i:=raw.(type) {
    case uint64: return i==uint64(expected.ID)
    case int64: return i==expected.ID
    case string: return i==strconv.FormatInt(expected.ID,10)
    }
    return false
}
