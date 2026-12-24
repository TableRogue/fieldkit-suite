package main

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"mime/multipart"
	"net"
	"net/http"
	"net/http/httptest"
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
