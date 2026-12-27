package main

import (
	"archive/zip"
	"bytes"
	"context"
	"encoding/json"
	"io"
	"mime/multipart"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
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
	} {
		if !strings.Contains(html, needle) {
			t.Fatalf("expected Web UI to contain %q", needle)
		}
	}
}

func TestFutureVisionCommandCenterAPIs(t *testing.T) {
	tmpDir := t.TempDir()
	hub, err := NewHubServer("Vision-PC", 8765, tmpDir)
	if err != nil {
		t.Fatalf("NewHubServer failed: %v", err)
	}
	srv := httptest.NewServer(hub.Routes())
	defer srv.Close()

	// 1. POST & GET /api/snapshot + disk reload persistence
	snapBody := `{"project":"智慧园区三期","deviceName":"测试手机","summary":{"readinessScore":88,"photoCount":6,"pinCount":4,"checklistPassed":7,"checklistTotal":10,"openDefects":2,"rackTotalWatts":640},"rackUnits":[{"startU":40,"name":"CORE-SW","ip":"10.10.0.1","powerWatts":180}]}`
	resp, err := http.Post(srv.URL+"/api/snapshot", "application/json", strings.NewReader(snapBody))
	if err != nil || resp.StatusCode != http.StatusCreated {
		t.Fatalf("POST /api/snapshot failed: err=%v status=%v", err, resp)
	}
	resp.Body.Close()

	hubReloaded, err := NewHubServer("Vision-PC", 8765, tmpDir)
	if err != nil {
		t.Fatalf("reload NewHubServer failed: %v", err)
	}
	srv2 := httptest.NewServer(hubReloaded.Routes())
	defer srv2.Close()

	resp, err = http.Get(srv2.URL + "/api/snapshot")
	if err != nil || resp.StatusCode != http.StatusOK {
		t.Fatalf("GET /api/snapshot failed: %v", err)
	}
	var snapRes map[string]any
	_ = json.NewDecoder(resp.Body).Decode(&snapRes)
	resp.Body.Close()
	if latest, ok := snapRes["latest"].(map[string]any); !ok || latest["project"] != "智慧园区三期" {
		t.Fatalf("expected persisted snapshot for 智慧园区三期, got %+v", snapRes)
	}

	// 2. /api/tasks POST, GET, toggle, DELETE
	resp, err = http.Post(srv.URL+"/api/tasks", "application/json", strings.NewReader(`{"title":"复核A01接地","project":"智慧园区三期","source":"desktop"}`))
	if err != nil || resp.StatusCode != http.StatusCreated {
		t.Fatalf("POST /api/tasks failed: %v", err)
	}
	var task SiteTask
	_ = json.NewDecoder(resp.Body).Decode(&task)
	resp.Body.Close()
	if task.ID == "" || task.Done {
		t.Fatalf("unexpected created task: %+v", task)
	}

	resp, err = http.Post(srv.URL+"/api/tasks/"+task.ID+"/toggle", "application/json", nil)
	if err != nil || resp.StatusCode != http.StatusOK {
		t.Fatalf("toggle task failed: %v", err)
	}
	var toggled SiteTask
	_ = json.NewDecoder(resp.Body).Decode(&toggled)
	resp.Body.Close()
	if !toggled.Done {
		t.Fatalf("expected toggled task to be done")
	}

	delReq, _ := http.NewRequest(http.MethodDelete, srv.URL+"/api/tasks/"+task.ID, nil)
	resp, err = http.DefaultClient.Do(delReq)
	if err != nil || resp.StatusCode != http.StatusOK {
		t.Fatalf("DELETE task failed: %v", err)
	}
	resp.Body.Close()

	// 3. /api/preview/{id} inline Content-Type for .cfg file
	var buf bytes.Buffer
	mw := multipart.NewWriter(&buf)
	fw, _ := mw.CreateFormFile("file", "switch.cfg")
	_, _ = fw.Write([]byte("vlan batch 10 20\n"))
	_ = mw.Close()
	resp, err = http.Post(srv.URL+"/api/upload", mw.FormDataContentType(), &buf)
	if err != nil || resp.StatusCode != http.StatusCreated {
		t.Fatalf("upload failed: %v", err)
	}
	var uploaded TransferItem
	_ = json.NewDecoder(resp.Body).Decode(&uploaded)
	resp.Body.Close()

	resp, err = http.Get(srv.URL + "/api/preview/" + uploaded.ID)
	if err != nil || resp.StatusCode != http.StatusOK {
		t.Fatalf("GET /api/preview failed: %v", err)
	}
	previewCT := resp.Header.Get("Content-Type")
	previewDisp := resp.Header.Get("Content-Disposition")
	previewBody, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if !strings.Contains(previewCT, "text/plain") || !strings.Contains(previewDisp, "inline") || !strings.Contains(string(previewBody), "vlan batch 10 20") {
		t.Fatalf("unexpected preview response: ct=%q disp=%q body=%q", previewCT, previewDisp, string(previewBody))
	}

	// 4. /api/report/export HTML delivery report
	resp, err = http.Get(srv.URL + "/api/report/export")
	if err != nil || resp.StatusCode != http.StatusOK {
		t.Fatalf("GET /api/report/export failed: %v", err)
	}
	reportBytes, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	reportHTML := string(reportBytes)
	if !strings.Contains(resp.Header.Get("Content-Type"), "text/html") || !strings.Contains(reportHTML, "智慧园区三期") || !strings.Contains(reportHTML, "CORE-SW") {
		t.Fatalf("unexpected report export response: ct=%q len=%d", resp.Header.Get("Content-Type"), len(reportHTML))
	}
}

