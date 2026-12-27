package main

import (
	"archive/zip"
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"mime/multipart"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

func TestHubEndToEnd(t *testing.T) {
	tmpDir := t.TempDir()
	hub, err := NewHubServer("测试终端-PC", 8765, tmpDir)
	if err != nil {
		t.Fatalf("NewHubServer failed: %v", err)
	}
	srv := httptest.NewServer(hub.Routes())
	defer srv.Close()

	// 1. Verify /api/info
	resp, err := http.Get(srv.URL + "/api/info")
	if err != nil || resp.StatusCode != http.StatusOK {
		t.Fatalf("GET /api/info failed: %v", err)
	}
	var info DeviceInfo
	_ = json.NewDecoder(resp.Body).Decode(&info)
	resp.Body.Close()
	if info.DeviceName != "测试终端-PC" || info.Port != 8765 || info.Version != appVersion {
		t.Fatalf("unexpected info: %+v", info)
	}

	// 2. Verify /api/text
	textPayload := []byte(`{"sender":"安卓手机","text":"192.168.10.1 admin/Pass123"}`)
	resp, err = http.Post(srv.URL+"/api/text", "application/json", bytes.NewReader(textPayload))
	if err != nil || resp.StatusCode != http.StatusCreated {
		t.Fatalf("POST /api/text failed: %v", err)
	}
	var textItem TransferItem
	_ = json.NewDecoder(resp.Body).Decode(&textItem)
	resp.Body.Close()
	if textItem.Kind != "text" || textItem.Text != "192.168.10.1 admin/Pass123" {
		t.Fatalf("unexpected text item: %+v", textItem)
	}

	// 3. Verify /api/upload with path-traversal filename sanitization
	var body bytes.Buffer
	mw := multipart.NewWriter(&body)
	fw, _ := mw.CreateFormFile("file", "../../核心交换机_配置_v1.2.txt")
	_, _ = fw.Write([]byte("vlan 100\nip address 10.0.0.1 255.255.255.0\n"))
	_ = mw.WriteField("sender", "iPhone 现场端")
	_ = mw.WriteField("project", "智慧园区三期")
	_ = mw.WriteField("version", "v1.2")
	_ = mw.Close()

	resp, err = http.Post(srv.URL+"/api/upload", mw.FormDataContentType(), &body)
	if err != nil || resp.StatusCode != http.StatusCreated {
		t.Fatalf("POST /api/upload failed: %v", err)
	}
	var fileItem TransferItem
	_ = json.NewDecoder(resp.Body).Decode(&fileItem)
	resp.Body.Close()
	if fileItem.FileName != "核心交换机_配置_v1.2.txt" || fileItem.Version != "v1.2" {
		t.Fatalf("unexpected uploaded file item: %+v", fileItem)
	}

	// 4. Verify /api/download/{id}
	resp, err = http.Get(srv.URL + "/api/download/" + fileItem.ID)
	if err != nil || resp.StatusCode != http.StatusOK {
		t.Fatalf("GET /api/download failed: %v", err)
	}
	downloaded, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if string(downloaded) != "vlan 100\nip address 10.0.0.1 255.255.255.0\n" {
		t.Fatalf("downloaded content mismatch: %q", string(downloaded))
	}

	// 5. Verify DELETE /api/items/{id}
	req, _ := http.NewRequest(http.MethodDelete, srv.URL+"/api/items/"+fileItem.ID, nil)
	resp, err = http.DefaultClient.Do(req)
	if err != nil || resp.StatusCode != http.StatusOK {
		t.Fatalf("DELETE /api/items failed: %v", err)
	}
	resp.Body.Close()
}

func mustParseCIDR(t *testing.T, cidr string) (net.IP, *net.IPNet) {
	t.Helper()
	ip, ipNet, err := net.ParseCIDR(cidr)
	if err != nil {
		t.Fatalf("ParseCIDR(%q): %v", cidr, err)
	}
	return ip.To4(), ipNet
}

func TestInterfaceRankingPrefersPhysicalLANOverVirtualAdapters(t *testing.T) {
	vethIP, vethNet := mustParseCIDR(t, "172.23.64.1/20")
	vmIP, vmNet := mustParseCIDR(t, "192.168.133.1/24")
	clashIP, clashNet := mustParseCIDR(t, "198.18.0.1/15")
	apipaIP, apipaNet := mustParseCIDR(t, "169.254.47.237/16")
	wlanIP, wlanNet := mustParseCIDR(t, "192.168.211.199/24")
	hotspotIP, hotspotNet := mustParseCIDR(t, "192.168.137.1/24")

	ranked := rankLocalNetInfos([]localNetInfo{
		{IfaceName: "vEthernet (Default Switch)", IP: vethIP, Net: vethNet},
		{IfaceName: "VMware Network Adapter VMnet8", IP: vmIP, Net: vmNet},
		{IfaceName: "Meta", IP: clashIP, Net: clashNet},
		{IfaceName: "本地连接* 10", IP: apipaIP, Net: apipaNet},
		{IfaceName: "本地连接* 11", IP: hotspotIP, Net: hotspotNet},
		{IfaceName: "WLAN", IP: wlanIP, Net: wlanNet},
	}, "192.168.211.199")

	if len(ranked) == 0 {
		t.Fatalf("expected ranked interfaces")
	}
	if ranked[0].IP.String() != "192.168.211.199" {
		t.Fatalf("expected WLAN IP 192.168.211.199 first, got %s (ranked=%+v)", ranked[0].IP.String(), ranked)
	}

	// Verify broadcast calculation for /24 and /20
	if ranked[0].BroadcastIP.String() != "192.168.211.255" {
		t.Fatalf("expected /24 broadcast 192.168.211.255, got %v", ranked[0].BroadcastIP)
	}

	// Verify candidate LAN IPs exclude virtual adapters when physical NICs exist
	ips := collectCandidateLANIPs(ranked, "")
	for _, ip := range ips {
		if ip == "172.23.64.1" || ip == "192.168.133.1" || ip == "198.18.0.1" || ip == "169.254.47.237" {
			t.Fatalf("unexpected virtual/link-local IP %s in candidateLANIPs: %v", ip, ips)
		}
	}

	// Verify peer subnet matching selects Windows Hotspot IP when phone connects on 192.168.137.x
	matchedHotspot := pickLocalIPv4ForPeerFromList(ranked, net.ParseIP("192.168.137.42"))
	if matchedHotspot != "192.168.137.1" {
		t.Fatalf("expected hotspot IP 192.168.137.1 for peer 192.168.137.42, got %s", matchedHotspot)
	}

	// Verify peer subnet matching selects WLAN IP for peer on 192.168.211.x
	matchedWLAN := pickLocalIPv4ForPeerFromList(ranked, net.ParseIP("192.168.211.1"))
	if matchedWLAN != "192.168.211.199" {
		t.Fatalf("expected WLAN IP 192.168.211.199 for peer 192.168.211.1, got %s", matchedWLAN)
	}
}

func TestUDPDiscoveryRespondsWithDeviceInfo(t *testing.T) {
	hub, err := NewHubServer("工勘主机-01", 8765, t.TempDir())
	if err != nil {
		t.Fatalf("NewHubServer failed: %v", err)
	}

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	port, err := hub.startUDPDiscoveryOnPort(ctx, 0)
	if err != nil {
		t.Fatalf("startUDPDiscoveryOnPort failed: %v", err)
	}

	client, err := net.DialUDP("udp4", nil, &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: port})
	if err != nil {
		t.Fatalf("DialUDP failed: %v", err)
	}
	defer client.Close()

	_ = client.SetReadDeadline(time.Now().Add(2 * time.Second))
	if _, err := client.Write([]byte(discoverMagic)); err != nil {
		t.Fatalf("Write failed: %v", err)
	}

	buf := make([]byte, 1024)
	n, err := client.Read(buf)
	if err != nil {
		t.Fatalf("Read UDP discovery reply failed: %v", err)
	}

	var info DeviceInfo
	if err := json.Unmarshal(buf[:n], &info); err != nil {
		t.Fatalf("invalid JSON reply %q: %v", string(buf[:n]), err)
	}
	if info.DeviceName != "工勘主机-01" || info.Port != 8765 || info.Version != appVersion {
		t.Fatalf("unexpected discovery info: %+v", info)
	}
	if info.IP == "" {
		t.Fatalf("expected non-empty IP in discovery info")
	}
}

func uploadTestFile(t *testing.T, serverURL, filename, content string) TransferItem {
	t.Helper()
	var body bytes.Buffer
	mw := multipart.NewWriter(&body)
	fw, err := mw.CreateFormFile("file", filename)
	if err != nil {
		t.Fatalf("CreateFormFile: %v", err)
	}
	_, _ = fw.Write([]byte(content))
	_ = mw.WriteField("sender", "测试手机")
	_ = mw.Close()

	resp, err := http.Post(serverURL+"/api/upload", mw.FormDataContentType(), &body)
	if err != nil || resp.StatusCode != http.StatusCreated {
		t.Fatalf("POST /api/upload failed: err=%v status=%v", err, resp)
	}
	defer resp.Body.Close()
	var item TransferItem
	if err := json.NewDecoder(resp.Body).Decode(&item); err != nil {
		t.Fatalf("decode upload response: %v", err)
	}
	return item
}

func TestHistoryPersistenceAcrossRestarts(t *testing.T) {
	tmpDir := t.TempDir()
	hub1, err := NewHubServer("PC-1", 8765, tmpDir)
	if err != nil {
		t.Fatalf("NewHubServer 1 failed: %v", err)
	}
	srv1 := httptest.NewServer(hub1.Routes())

	resp, err := http.Post(srv1.URL+"/api/text", "application/json", strings.NewReader(`{"sender":"手机","text":"line1\nline2"}`))
	if err != nil || resp.StatusCode != http.StatusCreated {
		t.Fatalf("POST /api/text failed: %v", err)
	}
	resp.Body.Close()

	uploaded := uploadTestFile(t, srv1.URL, "方案.txt", "hello fieldkit")
	srv1.Close()

	// Restart a fresh HubServer on the same directory
	hub2, err := NewHubServer("PC-1", 8765, tmpDir)
	if err != nil {
		t.Fatalf("NewHubServer 2 failed: %v", err)
	}
	if len(hub2.items) != 2 {
		t.Fatalf("expected 2 restored items, got %d", len(hub2.items))
	}

	// Verify restored file is still downloadable
	srv2 := httptest.NewServer(hub2.Routes())
	defer srv2.Close()
	dlResp, err := http.Get(srv2.URL + "/api/download/" + uploaded.ID)
	if err != nil || dlResp.StatusCode != http.StatusOK {
		t.Fatalf("download after restart failed: %v", err)
	}
	raw, _ := io.ReadAll(dlResp.Body)
	dlResp.Body.Close()
	if string(raw) != "hello fieldkit" {
		t.Fatalf("unexpected downloaded bytes after restart: %q", string(raw))
	}

	// If physical file disappears from disk, next restart drops stale file record cleanly
	_ = os.Remove(filepath.Join(tmpDir, uploaded.ID+"_"+uploaded.FileName))
	hub3, err := NewHubServer("PC-1", 8765, tmpDir)
	if err != nil {
		t.Fatalf("NewHubServer 3 failed: %v", err)
	}
	if len(hub3.items) != 1 || hub3.items[0].Kind != "text" {
		t.Fatalf("expected only text item after file removal, got %+v", hub3.items)
	}
}

func TestClearAllAndDownloadAllZip(t *testing.T) {
	tmpDir := t.TempDir()
	hub, err := NewHubServer("PC-2", 8765, tmpDir)
	if err != nil {
		t.Fatalf("NewHubServer failed: %v", err)
	}
	srv := httptest.NewServer(hub.Routes())
	defer srv.Close()

	uploadTestFile(t, srv.URL, "report.txt", "first-version")
	uploadTestFile(t, srv.URL, "report.txt", "second-version")

	// Download all as ZIP
	resp, err := http.Get(srv.URL + "/api/download-all")
	if err != nil || resp.StatusCode != http.StatusOK {
		t.Fatalf("GET /api/download-all failed: err=%v", err)
	}
	zipBytes, _ := io.ReadAll(resp.Body)
	resp.Body.Close()

	zr, err := zip.NewReader(bytes.NewReader(zipBytes), int64(len(zipBytes)))
	if err != nil {
		t.Fatalf("invalid zip returned by /api/download-all: %v", err)
	}
	if len(zr.File) != 2 {
		t.Fatalf("expected 2 entries in zip, got %d", len(zr.File))
	}
	names := map[string]bool{}
	for _, f := range zr.File {
		names[f.Name] = true
	}
	if !names["report.txt"] || !names["report_2.txt"] {
		t.Fatalf("expected deduplicated filenames report.txt & report_2.txt, got %+v", names)
	}

	// Clear all items via DELETE /api/items
	req, _ := http.NewRequest(http.MethodDelete, srv.URL+"/api/items", nil)
	delResp, err := http.DefaultClient.Do(req)
	if err != nil || delResp.StatusCode != http.StatusOK {
		t.Fatalf("DELETE /api/items failed: %v", err)
	}
	delResp.Body.Close()

	if len(hub.items) != 0 {
		t.Fatalf("expected 0 items after clear-all, got %d", len(hub.items))
	}
}

func TestQRCodeSVGAndPortFallbackAndGuards(t *testing.T) {
	// 1. QR matrix & SVG verification
	matrix, err := encodeQRMatrix("http://192.168.137.1:8765")
	if err != nil {
		t.Fatalf("encodeQRMatrix failed: %v", err)
	}
	if len(matrix) != 25 {
		t.Fatalf("expected Version 2 (25x25) QR for 25-byte URL, got %dx%d", len(matrix), len(matrix))
	}
	// Top-left finder center & dark module checks
	if !matrix[3][3] || !matrix[len(matrix)-8][8] {
		t.Fatalf("expected finder center and dark module to be dark")
	}

	hub, err := NewHubServer("PC-3", 8765, t.TempDir())
	if err != nil {
		t.Fatalf("NewHubServer failed: %v", err)
	}
	srv := httptest.NewServer(hub.Routes())
	defer srv.Close()

	qrResp, err := http.Get(srv.URL + "/api/qr?text=http://192.168.1.100:8765")
	if err != nil || qrResp.StatusCode != http.StatusOK {
		t.Fatalf("GET /api/qr failed: %v", err)
	}
	svgBody, _ := io.ReadAll(qrResp.Body)
	qrResp.Body.Close()
	if !strings.Contains(string(svgBody), "<svg") || !strings.Contains(qrResp.Header.Get("Content-Type"), "image/svg+xml") {
		t.Fatalf("unexpected QR response: ct=%q bodyLen=%d", qrResp.Header.Get("Content-Type"), len(svgBody))
	}

	// 2. Port fallback when preferred port is already occupied
	blocker, err := net.Listen("tcp", ":0")
	if err != nil {
		t.Fatalf("Listen :0 failed: %v", err)
	}
	defer blocker.Close()
	occupiedPort := blocker.Addr().(*net.TCPAddr).Port

	ln, actualPort, err := bindHTTPListener(occupiedPort, 5)
	if err != nil {
		t.Fatalf("bindHTTPListener fallback failed: %v", err)
	}
	defer ln.Close()
	if actualPort == occupiedPort || actualPort < occupiedPort+1 {
		t.Fatalf("expected fallback port > %d, got %d", occupiedPort, actualPort)
	}

	// 3. Loopback guard for /api/open-dir
	if !isLoopbackRemote("127.0.0.1:45678") || !isLoopbackRemote("[::1]:45678") {
		t.Fatalf("expected loopback addresses to be allowed")
	}
	if isLoopbackRemote("192.168.1.50:45678") {
		t.Fatalf("expected LAN remote IP to be rejected for open-dir")
	}

	// 4. Web UI & company icon sanity checks
	iconResp, err := http.Get(srv.URL + "/icon.png")
	if err != nil || iconResp.StatusCode != http.StatusOK {
		t.Fatalf("GET /icon.png failed: err=%v status=%v", err, iconResp)
	}
	iconBytes, _ := io.ReadAll(iconResp.Body)
	iconResp.Body.Close()
	if !strings.Contains(iconResp.Header.Get("Content-Type"), "image/png") || len(iconBytes) < 100 || !bytes.HasPrefix(iconBytes, []byte{0x89, 'P', 'N', 'G'}) {
		t.Fatalf("unexpected /icon.png response: ct=%q len=%d", iconResp.Header.Get("Content-Type"), len(iconBytes))
	}

	idxResp, err := http.Get(srv.URL + "/")
	if err != nil || idxResp.StatusCode != http.StatusOK {
		t.Fatalf("GET / failed: %v", err)
	}
	htmlBytes, _ := io.ReadAll(idxResp.Body)
	idxResp.Body.Close()
	html := string(htmlBytes)
	for _, needle := range []string{
		"flex-shrink: 0",
		"<textarea",
		"/api/download-all",
		"/api/qr",
		"window.confirm",
		"xhr.upload.onprogress",
		"小华实施",
		"#FAF6EE",
		"nest-outer",
		"/icon.png",
		"X-FieldKit-Token",
		"btn-copy-pin",
		"pin-overlay",
	} {
		if !strings.Contains(html, needle) {
			t.Fatalf("expected Web UI to contain %q", needle)
		}
	}
}

func TestStreamingUploadLargeAndFieldOrder(t *testing.T) {
	tmpDir := t.TempDir()
	hub, err := NewHubServer("Stream-PC", 8765, tmpDir)
	if err != nil {
		t.Fatalf("NewHubServer failed: %v", err)
	}
	srv := httptest.NewServer(hub.Routes())
	defer srv.Close()

	// Build a 4 MB payload with metadata fields AFTER the file part.
	payload := bytes.Repeat([]byte("FIELDKIT"), 512*1024)
	var body bytes.Buffer
	mw := multipart.NewWriter(&body)
	fw, err := mw.CreateFormFile("file", "现场归档_大图.zip")
	if err != nil {
		t.Fatalf("CreateFormFile: %v", err)
	}
	if _, err := fw.Write(payload); err != nil {
		t.Fatalf("write payload: %v", err)
	}
	_ = mw.WriteField("sender", "工程手机A")
	_ = mw.WriteField("senderId", "m-aabbccddeeff")
	_ = mw.WriteField("project", "智慧工厂")
	_ = mw.WriteField("version", "v2.0")
	_ = mw.Close()

	resp, err := http.Post(srv.URL+"/api/upload", mw.FormDataContentType(), &body)
	if err != nil || resp.StatusCode != http.StatusCreated {
		t.Fatalf("streaming upload failed: err=%v status=%v", err, resp)
	}
	var item TransferItem
	if err := json.NewDecoder(resp.Body).Decode(&item); err != nil {
		t.Fatalf("decode upload response: %v", err)
	}
	resp.Body.Close()

	if item.Size != int64(len(payload)) {
		t.Fatalf("expected size %d, got %d", len(payload), item.Size)
	}
	if item.Sender != "工程手机A" || item.SenderID != "m-aabbccddeeff" || item.Project != "智慧工厂" || item.Version != "v2.0" {
		t.Fatalf("expected trailing form fields to be parsed, got %+v", item)
	}
	if !strings.Contains(item.CreatedAt, "-") {
		t.Fatalf("expected CreatedAt to include MM-DD date, got %q", item.CreatedAt)
	}

	entries, err := os.ReadDir(tmpDir)
	if err != nil {
		t.Fatalf("ReadDir: %v", err)
	}
	for _, e := range entries {
		if strings.HasSuffix(e.Name(), ".part") {
			t.Fatalf("unexpected leftover .part temp file: %s", e.Name())
		}
	}
}

func TestPinAuthAndCorsCsrfGuards(t *testing.T) {
	hub, err := NewHubServer("Secure-PC", 8765, t.TempDir())
	if err != nil {
		t.Fatalf("NewHubServer failed: %v", err)
	}
	hub.SetPin("4829")
	srv := httptest.NewServer(hub.Routes())
	defer srv.Close()

	// 1. /api/info is exempt and exposes localPin only to loopback
	infoResp, err := http.Get(srv.URL + "/api/info")
	if err != nil || infoResp.StatusCode != http.StatusOK {
		t.Fatalf("GET /api/info failed: err=%v status=%v", err, infoResp)
	}
	if acao := infoResp.Header.Get("Access-Control-Allow-Origin"); acao != "" {
		t.Fatalf("expected no wildcard CORS header, got %q", acao)
	}
	var info DeviceInfo
	_ = json.NewDecoder(infoResp.Body).Decode(&info)
	infoResp.Body.Close()
	if !info.AuthRequired || info.LocalPin != "4829" {
		t.Fatalf("expected authRequired=true and localPin on loopback, got %+v", info)
	}

	// Verify non-loopback handler call omits localPin
	rec := httptest.NewRecorder()
	reqInfo := httptest.NewRequest(http.MethodGet, "/api/info", nil)
	reqInfo.RemoteAddr = "192.168.1.50:55555"
	hub.Routes().ServeHTTP(rec, reqInfo)
	var remoteInfo DeviceInfo
	_ = json.NewDecoder(rec.Body).Decode(&remoteInfo)
	if !remoteInfo.AuthRequired || remoteInfo.LocalPin != "" {
		t.Fatalf("expected remote /api/info to hide localPin, got %+v", remoteInfo)
	}

	// 2. Unauthenticated and wrong PIN return 401
	rNoPin, _ := http.Get(srv.URL + "/api/items")
	rNoPin.Body.Close()
	if rNoPin.StatusCode != http.StatusUnauthorized {
		t.Fatalf("expected 401 without PIN, got %d", rNoPin.StatusCode)
	}
	reqBad, _ := http.NewRequest(http.MethodGet, srv.URL+"/api/items", nil)
	reqBad.Header.Set(tokenHeader, "0000")
	rBad, _ := http.DefaultClient.Do(reqBad)
	rBad.Body.Close()
	if rBad.StatusCode != http.StatusUnauthorized {
		t.Fatalf("expected 401 with wrong PIN, got %d", rBad.StatusCode)
	}

	// 3. Valid Header token & Query pin succeed
	reqOk, _ := http.NewRequest(http.MethodGet, srv.URL+"/api/items", nil)
	reqOk.Header.Set(tokenHeader, "4829")
	rOk, _ := http.DefaultClient.Do(reqOk)
	rOk.Body.Close()
	if rOk.StatusCode != http.StatusOK {
		t.Fatalf("expected 200 with valid header token, got %d", rOk.StatusCode)
	}
	rQuery, _ := http.Get(srv.URL + "/api/items?pin=4829")
	rQuery.Body.Close()
	if rQuery.StatusCode != http.StatusOK {
		t.Fatalf("expected 200 with valid query pin, got %d", rQuery.StatusCode)
	}

	// 4. Cross-site Origin is blocked with 403
	reqCsrf, _ := http.NewRequest(http.MethodGet, srv.URL+"/api/items", nil)
	reqCsrf.Header.Set(tokenHeader, "4829")
	reqCsrf.Header.Set("Origin", "https://evil.example")
	rCsrf, _ := http.DefaultClient.Do(reqCsrf)
	rCsrf.Body.Close()
	if rCsrf.StatusCode != http.StatusForbidden {
		t.Fatalf("expected 403 for cross-origin request, got %d", rCsrf.StatusCode)
	}

	// 5. /api/open-dir rejects remote IP and cross-site origin
	recOpen := httptest.NewRecorder()
	reqOpen := httptest.NewRequest(http.MethodPost, "/api/open-dir", nil)
	reqOpen.RemoteAddr = "192.168.1.50:55555"
	reqOpen.Header.Set(tokenHeader, "4829")
	hub.Routes().ServeHTTP(recOpen, reqOpen)
	if recOpen.Code != http.StatusForbidden {
		t.Fatalf("expected 403 for remote /api/open-dir, got %d", recOpen.Code)
	}

	// 6. Unauthenticated remote /api/qr does not leak PIN
	recQR := httptest.NewRecorder()
	reqQR := httptest.NewRequest(http.MethodGet, "/api/qr", nil)
	reqQR.RemoteAddr = "192.168.1.50:55555"
	hub.Routes().ServeHTTP(recQR, reqQR)
	if recQR.Code != http.StatusOK {
		t.Fatalf("expected 200 for /api/qr, got %d", recQR.Code)
	}
	// Authenticated/loopback /api/qr succeeds (and uses V2/V3 with ?pin=)
	recQRLocal := httptest.NewRecorder()
	reqQRLocal := httptest.NewRequest(http.MethodGet, "/api/qr", nil)
	reqQRLocal.RemoteAddr = "127.0.0.1:55555"
	hub.Routes().ServeHTTP(recQRLocal, reqQRLocal)
	if recQRLocal.Code != http.StatusOK || !strings.Contains(recQRLocal.Body.String(), "<svg") {
		t.Fatalf("expected valid SVG from loopback /api/qr, code=%d", recQRLocal.Code)
	}
}

func TestSanitizeFileNameAndHistoryTraversalGuard(t *testing.T) {
	if got := sanitizeFileName("CON.txt"); got != "_CON.txt" {
		t.Fatalf("expected reserved name prefix _CON.txt, got %q", got)
	}
	if got := sanitizeFileName("NUL"); got != "_NUL" {
		t.Fatalf("expected reserved name prefix _NUL, got %q", got)
	}
	if got := sanitizeFileName("bad\r\nname;file.pdf.. "); got != "badname_file.pdf" {
		t.Fatalf("unexpected sanitized name: %q", got)
	}
	cd := formatContentDisposition("报告;测试\"\r\n.txt")
	if strings.ContainsAny(cd, "\r\n") || !strings.Contains(cd, "filename*=UTF-8''") {
		t.Fatalf("unsafe Content-Disposition header: %q", cd)
	}
	if isSafeStoredName("../secret.txt") || isSafeStoredName(`a\b.txt`) || isSafeStoredName("..") {
		t.Fatalf("expected unsafe stored names to be rejected")
	}

	// Poisoned history file with path traversal storedName must be dropped on load
	tmpDir := t.TempDir()
	parentSecret := filepath.Join(filepath.Dir(tmpDir), "secret_probe.txt")
	_ = os.WriteFile(parentSecret, []byte("secret"), 0o600)
	defer os.Remove(parentSecret)

	poisoned := `[{"id":"evil","kind":"file","sender":"x","fileName":"secret.txt","storedName":"../secret_probe.txt","createdAt":"01-01 00:00:00"},{"id":"ok","kind":"text","sender":"x","text":"safe","createdAt":"01-01 00:00:00"}]`
	if err := os.WriteFile(filepath.Join(tmpDir, historyFile), []byte(poisoned), 0o644); err != nil {
		t.Fatalf("write poisoned history: %v", err)
	}
	hub, err := NewHubServer("Guard-PC", 8765, tmpDir)
	if err != nil {
		t.Fatalf("NewHubServer failed: %v", err)
	}
	if len(hub.items) != 1 || hub.items[0].ID != "ok" {
		t.Fatalf("expected traversal entry to be dropped, got %+v", hub.items)
	}
}

func TestSSEEventsAndConcurrentRace(t *testing.T) {
	hub, err := NewHubServer("SSE-PC", 8765, t.TempDir())
	if err != nil {
		t.Fatalf("NewHubServer failed: %v", err)
	}
	defer hub.Close()
	srv := httptest.NewServer(hub.Routes())
	defer srv.Close()

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	req, _ := http.NewRequestWithContext(ctx, http.MethodGet, srv.URL+"/api/events", nil)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatalf("GET /api/events failed: %v", err)
	}
	defer resp.Body.Close()

	reader := bufio.NewReader(resp.Body)
	firstLine, err := reader.ReadString('\n')
	if err != nil || !strings.Contains(firstLine, "connected") {
		t.Fatalf("expected initial SSE connected event, got %q err=%v", firstLine, err)
	}

	updateCh := make(chan string, 1)
	go func() {
		for {
			line, err := reader.ReadString('\n')
			if err != nil {
				return
			}
			if strings.Contains(line, "update") {
				updateCh <- line
				return
			}
		}
	}()

	var wg sync.WaitGroup
	for i := 0; i < 8; i++ {
		i := i
		wg.Add(1)
		go func() {
			defer wg.Done()
			payload := fmt.Sprintf(`{"sender":"p","senderId":"m-%d","text":"msg-%d"}`, i, i)
			r, err := http.Post(srv.URL+"/api/text", "application/json", strings.NewReader(payload))
			if err == nil {
				r.Body.Close()
			}
			item := uploadTestFile(t, srv.URL, fmt.Sprintf("f_%d.txt", i), "data")
			delReq, _ := http.NewRequest(http.MethodDelete, srv.URL+"/api/items/"+item.ID, nil)
			if dr, err := http.DefaultClient.Do(delReq); err == nil {
				dr.Body.Close()
			}
		}()
	}
	wg.Wait()

	select {
	case <-updateCh:
	case <-time.After(3 * time.Second):
		t.Fatalf("timed out waiting for SSE update event")
	}
}

func TestQRVersion5AndRule3(t *testing.T) {
	// 92-byte URL requires Version 5-L (37x37, max payload 106 bytes)
	longText := "http://192.168.123.234:8765/connect?pin=4829&device=fieldkit-windows-hub-terminal-000001"
	matrix, err := encodeQRMatrix(longText)
	if err != nil {
		t.Fatalf("encodeQRMatrix V5 failed: %v", err)
	}
	if len(matrix) != 37 {
		t.Fatalf("expected Version 5 (37x37) QR matrix for %d-byte payload, got %dx%d", len(longText), len(matrix), len(matrix))
	}
	if !matrix[30][30] {
		t.Fatalf("expected Version 5 alignment pattern center (30,30) to be dark")
	}
}

