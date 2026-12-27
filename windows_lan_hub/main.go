package main

import (
	"archive/zip"
	"bufio"
	"context"
	"crypto/rand"
	"embed"
	"encoding/hex"
	"encoding/json"
	"flag"
	"fmt"
	"html"
	"io"
	"log"
	"mime"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"sort"
	"strings"
	"sync"
	"time"
)

//go:embed web/index.html web/icon.png
var webFS embed.FS

const (
	appVersion    = "2.0.0-vision"
	discoverPort  = 8766
	beaconPort    = 8767
	discoverMagic = "FIELDKIT_DISCOVER"
	maxUploadSize = 512 << 20 // 512 MB
	historyFile   = "fieldkit_history.json"
	snapshotsFile = "fieldkit_snapshots.json"
	tasksFile     = "fieldkit_tasks.json"
)

type SiteTask struct {
	ID        string `json:"id"`
	Title     string `json:"title"`
	Project   string `json:"project,omitempty"`
	Priority  string `json:"priority,omitempty"`
	Source    string `json:"source,omitempty"`
	Done      bool   `json:"done"`
	CreatedAt string `json:"createdAt"`
}

type TransferItem struct {
	ID         string `json:"id"`
	Kind       string `json:"kind"` // "text" | "file"
	Sender     string `json:"sender"`
	Text       string `json:"text,omitempty"`
	FileName   string `json:"fileName,omitempty"`
	StoredName string `json:"-"`
	Size       int64  `json:"size,omitempty"`
	SizeText   string `json:"sizeText,omitempty"`
	Project    string `json:"project,omitempty"`
	Version    string `json:"version,omitempty"`
	CreatedAt  string `json:"createdAt"`
}

type persistedTransferItem struct {
	ID         string `json:"id"`
	Kind       string `json:"kind"`
	Sender     string `json:"sender"`
	Text       string `json:"text,omitempty"`
	FileName   string `json:"fileName,omitempty"`
	StoredName string `json:"storedName,omitempty"`
	Size       int64  `json:"size,omitempty"`
	SizeText   string `json:"sizeText,omitempty"`
	Project    string `json:"project,omitempty"`
	Version    string `json:"version,omitempty"`
	CreatedAt  string `json:"createdAt"`
}

type DeviceInfo struct {
	DeviceName string   `json:"deviceName"`
	IP         string   `json:"ip"`
	IPs        []string `json:"ips,omitempty"`
	Port       int      `json:"port"`
	Version    string   `json:"version"`
	StorageDir string   `json:"storageDir,omitempty"`
}

type HubServer struct {
	mu         sync.RWMutex
	deviceName string
	port       int
	storageDir string
	items      []TransferItem
	snapshots  []map[string]any
	tasks      []SiteTask
	sseClients map[chan string]struct{}
	sseMu      sync.Mutex
}

func NewHubServer(deviceName string, port int, storageDir string) (*HubServer, error) {
	if err := os.MkdirAll(storageDir, 0o755); err != nil {
		return nil, err
	}
	absDir := storageDir
	if resolved, err := filepath.Abs(storageDir); err == nil {
		absDir = resolved
	}
	hub := &HubServer{
		deviceName: deviceName,
		port:       port,
		storageDir: absDir,
		items:      make([]TransferItem, 0, 64),
		snapshots:  make([]map[string]any, 0, 16),
		tasks:      make([]SiteTask, 0, 32),
		sseClients: make(map[chan string]struct{}),
	}
	hub.loadHistory()
	hub.loadVisionState()
	return hub, nil
}

func (h *HubServer) historyPath() string {
	return filepath.Join(h.storageDir, historyFile)
}

func (h *HubServer) loadHistory() {
	raw, err := os.ReadFile(h.historyPath())
	if err != nil || len(raw) == 0 {
		return
	}
	var saved []persistedTransferItem
	if err := json.Unmarshal(raw, &saved); err != nil {
		return
	}
	loaded := make([]TransferItem, 0, len(saved))
	for _, s := range saved {
		if s.ID == "" || (s.Kind != "text" && s.Kind != "file") {
			continue
		}
		if s.Kind == "file" {
			if s.StoredName == "" {
				continue
			}
			if _, err := os.Stat(filepath.Join(h.storageDir, s.StoredName)); err != nil {
				continue
			}
		}
		loaded = append(loaded, TransferItem{
			ID:         s.ID,
			Kind:       s.Kind,
			Sender:     s.Sender,
			Text:       s.Text,
			FileName:   s.FileName,
			StoredName: s.StoredName,
			Size:       s.Size,
			SizeText:   s.SizeText,
			Project:    s.Project,
			Version:    s.Version,
			CreatedAt:  s.CreatedAt,
		})
	}
	h.items = loaded
}

func (h *HubServer) saveHistoryLocked() {
	persisted := make([]persistedTransferItem, len(h.items))
	for i, it := range h.items {
		persisted[i] = persistedTransferItem{
			ID:         it.ID,
			Kind:       it.Kind,
			Sender:     it.Sender,
			Text:       it.Text,
			FileName:   it.FileName,
			StoredName: it.StoredName,
			Size:       it.Size,
			SizeText:   it.SizeText,
			Project:    it.Project,
			Version:    it.Version,
			CreatedAt:  it.CreatedAt,
		}
	}
	data, err := json.MarshalIndent(persisted, "", "  ")
	if err != nil {
		return
	}
	tmpPath := h.historyPath() + ".tmp"
	if err := os.WriteFile(tmpPath, data, 0o644); err != nil {
		return
	}
	if err := os.Rename(tmpPath, h.historyPath()); err != nil {
		_ = os.WriteFile(h.historyPath(), data, 0o644)
		_ = os.Remove(tmpPath)
	}
}

func randomID() string {
	b := make([]byte, 8)
	if _, err := rand.Read(b); err != nil {
		return fmt.Sprintf("%d", time.Now().UnixNano())
	}
	return hex.EncodeToString(b)
}

func formatBytes(n int64) string {
	const (
		kb = 1024
		mb = kb * 1024
		gb = mb * 1024
	)
	switch {
	case n >= gb:
		return fmt.Sprintf("%.2f GB", float64(n)/float64(gb))
	case n >= mb:
		return fmt.Sprintf("%.1f MB", float64(n)/float64(mb))
	case n >= kb:
		return fmt.Sprintf("%.1f KB", float64(n)/float64(kb))
	default:
		return fmt.Sprintf("%d B", n)
	}
}

func sanitizeFileName(name string) string {
	base := filepath.Base(strings.ReplaceAll(name, "\\", "/"))
	base = strings.TrimSpace(base)
	if base == "" || base == "." || base == ".." {
		return "unnamed_file"
	}
	replacer := strings.NewReplacer("/", "_", "\\", "_", ":", "_", "*", "_", "?", "_", "\"", "_", "<", "_", ">", "_", "|", "_")
	return replacer.Replace(base)
}

type localNetInfo struct {
	IfaceName   string
	IP          net.IP
	Net         *net.IPNet
	BroadcastIP net.IP
	IsVirtual   bool
	Score       int
}

func ipv4Mask(mask net.IPMask) net.IPMask {
	if len(mask) == net.IPv4len {
		return mask
	}
	if len(mask) == net.IPv6len {
		return mask[12:16]
	}
	return nil
}

func calcBroadcastIPv4(ip net.IP, mask net.IPMask) net.IP {
	v4 := ip.To4()
	m := ipv4Mask(mask)
	if v4 == nil || m == nil {
		return nil
	}
	b := make(net.IP, net.IPv4len)
	for i := 0; i < net.IPv4len; i++ {
		b[i] = v4[i] | ^m[i]
	}
	return b
}

func isPrivateRFC1918(v4 net.IP) bool {
	if len(v4) != net.IPv4len {
		return false
	}
	if v4[0] == 10 {
		return true
	}
	if v4[0] == 192 && v4[1] == 168 {
		return true
	}
	if v4[0] == 172 && v4[1] >= 16 && v4[1] <= 31 {
		return true
	}
	return false
}

func isBenchmarkOrFakeProxyIP(v4 net.IP) bool {
	// 198.18.0.0/15 is commonly used by Clash / Mihomo / Sing-box TUN fake-ip adapters.
	return len(v4) == net.IPv4len && v4[0] == 198 && (v4[1] == 18 || v4[1] == 19)
}

func isCGNATIP(v4 net.IP) bool {
	// 100.64.0.0/10 is commonly used by Tailscale / carrier-grade NAT.
	return len(v4) == net.IPv4len && v4[0] == 100 && v4[1] >= 64 && v4[1] <= 127
}

func isVirtualInterfaceName(name string) bool {
	lower := strings.ToLower(strings.TrimSpace(name))
	if lower == "" {
		return false
	}
	virtualKeywords := []string{
		"vethernet",
		"hyper-v",
		"default switch",
		"wsl",
		"vmware",
		"vmnet",
		"virtualbox",
		"vbox",
		"host-only",
		"docker",
		"podman",
		"veth",
		"br-",
		"cni",
		"flannel",
		"tailscale",
		"zerotier",
		"wireguard",
		"utun",
		"wintun",
		"clash",
		"mihomo",
		"sing-box",
		"singbox",
		"v2ray",
		"xray",
		"vpn",
		"proxy",
		"npcap",
		"loopback",
		"bluetooth",
		"蓝牙",
		"teredo",
		"isatap",
		"radmin",
		"hamachi",
		"nordlynx",
		"proton",
		"openvpn",
		"anyconnect",
		"sangfor",
		"easyconnect",
		"virtual",
		"meta",
	}
	for _, kw := range virtualKeywords {
		if strings.Contains(lower, kw) {
			return true
		}
	}
	// Match short token names like "wg0", "tun0", "tap0" without catching unrelated words.
	for _, prefix := range []string{"wg", "tun", "tap"} {
		if lower == prefix || strings.HasPrefix(lower, prefix+"0") || strings.HasPrefix(lower, prefix+"1") ||
			strings.HasPrefix(lower, prefix+"2") || strings.HasPrefix(lower, prefix+"-") ||
			strings.HasPrefix(lower, prefix+" ") || strings.HasPrefix(lower, prefix+"_") {
			return true
		}
	}
	return false
}

func isPhysicalLANInterfaceName(name string) bool {
	lower := strings.ToLower(strings.TrimSpace(name))
	for _, kw := range []string{"wlan", "wi-fi", "wifi", "无线", "ethernet", "以太网", "en0", "eth"} {
		if strings.Contains(lower, kw) {
			return true
		}
	}
	return false
}

func scoreLocalNetInfo(ifaceName string, v4 net.IP, defaultOutboundIP string) (score int, virtual bool) {
	virtual = isVirtualInterfaceName(ifaceName) || isBenchmarkOrFakeProxyIP(v4)
	if !virtual {
		score += 100
	}
	if defaultOutboundIP != "" && v4.String() == defaultOutboundIP && !virtual {
		score += 50
	}
	if !virtual && isPhysicalLANInterfaceName(ifaceName) {
		score += 30
	}
	switch {
	case v4[0] == 192 && v4[1] == 168:
		score += 25
	case v4[0] == 10:
		score += 20
	case v4[0] == 172 && v4[1] >= 16 && v4[1] <= 31:
		score += 15
	case isCGNATIP(v4):
		score -= 20
	}
	return score, virtual
}

func detectDefaultOutboundIPv4() string {
	// UDP dial does not transmit packets; it asks the OS routing table for the default outbound IP.
	for _, target := range []string{"223.5.5.5:80", "8.8.8.8:80"} {
		conn, err := net.DialTimeout("udp4", target, 120*time.Millisecond)
		if err != nil {
			continue
		}
		localAddr, ok := conn.LocalAddr().(*net.UDPAddr)
		_ = conn.Close()
		if ok && localAddr != nil && localAddr.IP != nil {
			if v4 := localAddr.IP.To4(); v4 != nil && !v4.IsLoopback() && !v4.IsLinkLocalUnicast() && !v4.IsUnspecified() {
				return v4.String()
			}
		}
	}
	return ""
}

func rankLocalNetInfos(candidates []localNetInfo, defaultOutboundIP string) []localNetInfo {
	out := make([]localNetInfo, 0, len(candidates))
	for _, c := range candidates {
		v4 := c.IP.To4()
		if v4 == nil || v4.IsLoopback() || v4.IsLinkLocalUnicast() || v4.IsLinkLocalMulticast() || v4.IsUnspecified() || v4.IsMulticast() {
			continue
		}
		if isBenchmarkOrFakeProxyIP(v4) {
			continue
		}
		item := c
		item.IP = v4
		item.Score, item.IsVirtual = scoreLocalNetInfo(c.IfaceName, v4, defaultOutboundIP)
		if item.Net != nil && item.BroadcastIP == nil {
			item.BroadcastIP = calcBroadcastIPv4(v4, item.Net.Mask)
		}
		out = append(out, item)
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].Score != out[j].Score {
			return out[i].Score > out[j].Score
		}
		return out[i].IP.String() < out[j].IP.String()
	})
	return out
}

func listLocalIPv4Interfaces() []localNetInfo {
	ifaces, err := net.Interfaces()
	if err != nil {
		return nil
	}
	var raw []localNetInfo
	for _, iface := range ifaces {
		if iface.Flags&net.FlagUp == 0 || iface.Flags&net.FlagLoopback != 0 {
			continue
		}
		addrs, err := iface.Addrs()
		if err != nil {
			continue
		}
		for _, addr := range addrs {
			var ip net.IP
			var ipNet *net.IPNet
			switch v := addr.(type) {
			case *net.IPNet:
				ip = v.IP
				ipNet = v
			case *net.IPAddr:
				ip = v.IP
			}
			if ip == nil {
				continue
			}
			v4 := ip.To4()
			if v4 == nil {
				continue
			}
			var normalizedNet *net.IPNet
			var bcast net.IP
			if ipNet != nil {
				if m := ipv4Mask(ipNet.Mask); m != nil {
					normalizedNet = &net.IPNet{IP: v4.Mask(m), Mask: m}
					bcast = calcBroadcastIPv4(v4, m)
				}
			}
			raw = append(raw, localNetInfo{
				IfaceName:   iface.Name,
				IP:          v4,
				Net:         normalizedNet,
				BroadcastIP: bcast,
			})
		}
	}
	return rankLocalNetInfos(raw, detectDefaultOutboundIPv4())
}

func pickLocalIPv4ForPeerFromList(ifaces []localNetInfo, peerIP net.IP) string {
	if peerV4 := peerIP.To4(); peerV4 != nil && !peerV4.IsLoopback() && !peerV4.IsUnspecified() {
		bestIdx := -1
		bestOnes := -1
		for i, nic := range ifaces {
			if nic.Net == nil || !nic.Net.Contains(peerV4) {
				continue
			}
			ones, _ := nic.Net.Mask.Size()
			if bestIdx < 0 || ones > bestOnes || (ones == bestOnes && nic.Score > ifaces[bestIdx].Score) {
				bestIdx = i
				bestOnes = ones
			}
		}
		if bestIdx >= 0 {
			return ifaces[bestIdx].IP.String()
		}
	}
	if len(ifaces) > 0 {
		return ifaces[0].IP.String()
	}
	return "127.0.0.1"
}

func collectCandidateLANIPs(ifaces []localNetInfo, preferredIP string) []string {
	hasNonVirtual := false
	for _, nic := range ifaces {
		if !nic.IsVirtual {
			hasNonVirtual = true
			break
		}
	}
	seen := make(map[string]struct{})
	ips := make([]string, 0, len(ifaces)+1)
	addIP := func(s string) {
		if s == "" || s == "127.0.0.1" || s == "0.0.0.0" {
			return
		}
		if _, ok := seen[s]; ok {
			return
		}
		seen[s] = struct{}{}
		ips = append(ips, s)
	}
	addIP(preferredIP)
	for _, nic := range ifaces {
		if hasNonVirtual && nic.IsVirtual {
			continue
		}
		addIP(nic.IP.String())
	}
	return ips
}

func detectLocalIPv4() string {
	ifaces := listLocalIPv4Interfaces()
	if len(ifaces) > 0 {
		return ifaces[0].IP.String()
	}
	return "127.0.0.1"
}

func detectLocalIPv4ForPeer(peerIP net.IP) (string, []string) {
	ifaces := listLocalIPv4Interfaces()
	ip := pickLocalIPv4ForPeerFromList(ifaces, peerIP)
	return ip, collectCandidateLANIPs(ifaces, ip)
}

func extractRequestLocalIPv4(r *http.Request) net.IP {
	if r == nil {
		return nil
	}
	if localAddr, ok := r.Context().Value(http.LocalAddrContextKey).(net.Addr); ok && localAddr != nil {
		if tcpAddr, ok := localAddr.(*net.TCPAddr); ok && tcpAddr.IP != nil {
			if v4 := tcpAddr.IP.To4(); v4 != nil && !v4.IsLoopback() && !v4.IsUnspecified() {
				return v4
			}
		}
	}
	return nil
}

func extractRequestRemoteIPv4(r *http.Request) net.IP {
	if r == nil || r.RemoteAddr == "" {
		return nil
	}
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		host = r.RemoteAddr
	}
	ip := net.ParseIP(strings.Trim(host, "[]"))
	if ip == nil {
		return nil
	}
	return ip.To4()
}

func (h *HubServer) broadcastUpdate() {
	h.sseMu.Lock()
	defer h.sseMu.Unlock()
	for ch := range h.sseClients {
		select {
		case ch <- "update":
		default:
		}
	}
}

func (h *HubServer) withCORS(next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Access-Control-Allow-Origin", "*")
		w.Header().Set("Access-Control-Allow-Methods", "GET, POST, DELETE, OPTIONS")
		w.Header().Set("Access-Control-Allow-Headers", "Content-Type")
		if r.Method == http.MethodOptions {
			w.WriteHeader(http.StatusNoContent)
			return
		}
		next(w, r)
	}
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}

func (h *HubServer) Routes() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("/", h.handleIndex)
	mux.HandleFunc("/icon.png", h.handleIcon)
	mux.HandleFunc("/api/info", h.withCORS(h.handleInfo))
	mux.HandleFunc("/api/items", h.withCORS(h.handleItems))
	mux.HandleFunc("/api/items/", h.withCORS(h.handleItemDelete))
	mux.HandleFunc("/api/text", h.withCORS(h.handleSendText))
	mux.HandleFunc("/api/upload", h.withCORS(h.handleUpload))
	mux.HandleFunc("/api/download/", h.withCORS(h.handleDownload))
	mux.HandleFunc("/api/download-all", h.withCORS(h.handleDownloadAll))
	mux.HandleFunc("/api/qr", h.withCORS(h.handleQR))
	mux.HandleFunc("/api/open-dir", h.withCORS(h.handleOpenDir))
	mux.HandleFunc("/api/events", h.withCORS(h.handleSSE))
	mux.HandleFunc("/api/snapshot", h.withCORS(h.handleSnapshots))
	mux.HandleFunc("/api/tasks", h.withCORS(h.handleTasks))
	mux.HandleFunc("/api/tasks/", h.withCORS(h.handleTaskAction))
	mux.HandleFunc("/api/preview/", h.withCORS(h.handlePreview))
	mux.HandleFunc("/api/report/export", h.withCORS(h.handleReportExport))
	return mux
}

func (h *HubServer) handleIcon(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	data, err := webFS.ReadFile("web/icon.png")
	if err != nil {
		http.NotFound(w, r)
		return
	}
	w.Header().Set("Content-Type", "image/png")
	w.Header().Set("Cache-Control", "public, max-age=86400")
	_, _ = w.Write(data)
}

func (h *HubServer) handleIndex(w http.ResponseWriter, r *http.Request) {
	if r.URL.Path != "/" {
		http.NotFound(w, r)
		return
	}
	data, err := webFS.ReadFile("web/index.html")
	if err != nil {
		http.Error(w, "UI asset missing", http.StatusInternalServerError)
		return
	}
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	_, _ = w.Write(data)
}

func (h *HubServer) handleInfo(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	ifaces := listLocalIPv4Interfaces()
	var ip string
	if localV4 := extractRequestLocalIPv4(r); localV4 != nil {
		ip = localV4.String()
	} else {
		ip = pickLocalIPv4ForPeerFromList(ifaces, extractRequestRemoteIPv4(r))
	}
	ips := collectCandidateLANIPs(ifaces, ip)
	writeJSON(w, http.StatusOK, DeviceInfo{
		DeviceName: h.deviceName,
		IP:         ip,
		IPs:        ips,
		Port:       h.port,
		Version:    appVersion,
		StorageDir: h.storageDir,
	})
}

func (h *HubServer) handleItems(w http.ResponseWriter, r *http.Request) {
	switch r.Method {
	case http.MethodGet:
		h.mu.RLock()
		out := make([]TransferItem, len(h.items))
		copy(out, h.items)
		h.mu.RUnlock()
		writeJSON(w, http.StatusOK, map[string]any{"items": out})
	case http.MethodDelete:
		h.mu.Lock()
		oldItems := h.items
		h.items = make([]TransferItem, 0, 64)
		h.saveHistoryLocked()
		h.mu.Unlock()
		for _, it := range oldItems {
			if it.Kind == "file" && it.StoredName != "" {
				_ = os.Remove(filepath.Join(h.storageDir, it.StoredName))
			}
		}
		h.broadcastUpdate()
		writeJSON(w, http.StatusOK, map[string]any{"status": "cleared", "count": len(oldItems)})
	default:
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
	}
}

func (h *HubServer) handleSendText(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	var req struct {
		Sender string `json:"sender"`
		Text   string `json:"text"`
	}
	if err := json.NewDecoder(io.LimitReader(r.Body, 1<<20)).Decode(&req); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid json"})
		return
	}
	req.Text = strings.TrimSpace(req.Text)
	if req.Text == "" {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "text is required"})
		return
	}
	if strings.TrimSpace(req.Sender) == "" {
		req.Sender = "未知设备"
	}

	item := TransferItem{
		ID:        randomID(),
		Kind:      "text",
		Sender:    req.Sender,
		Text:      req.Text,
		CreatedAt: time.Now().Format("15:04:05"),
	}

	h.mu.Lock()
	h.items = append([]TransferItem{item}, h.items...)
	h.saveHistoryLocked()
	h.mu.Unlock()
	h.broadcastUpdate()

	writeJSON(w, http.StatusCreated, item)
}

func (h *HubServer) handleUpload(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	r.Body = http.MaxBytesReader(w, r.Body, maxUploadSize)
	if err := r.ParseMultipartForm(32 << 20); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "failed to parse multipart form"})
		return
	}

	file, header, err := r.FormFile("file")
	if err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "file field is required"})
		return
	}
	defer file.Close()

	safeName := sanitizeFileName(header.Filename)
	id := randomID()
	storedName := id + "_" + safeName
	dstPath := filepath.Join(h.storageDir, storedName)

	dst, err := os.Create(dstPath)
	if err != nil {
		writeJSON(w, http.StatusInternalServerError, map[string]string{"error": "cannot create file"})
		return
	}
	written, copyErr := io.Copy(dst, file)
	closeErr := dst.Close()
	if copyErr != nil || closeErr != nil {
		_ = os.Remove(dstPath)
		writeJSON(w, http.StatusInternalServerError, map[string]string{"error": "failed saving file"})
		return
	}

	sender := strings.TrimSpace(r.FormValue("sender"))
	if sender == "" {
		sender = "局域网设备"
	}

	item := TransferItem{
		ID:         id,
		Kind:       "file",
		Sender:     sender,
		FileName:   safeName,
		StoredName: storedName,
		Size:       written,
		SizeText:   formatBytes(written),
		Project:    strings.TrimSpace(r.FormValue("project")),
		Version:    strings.TrimSpace(r.FormValue("version")),
		CreatedAt:  time.Now().Format("15:04:05"),
	}

	h.mu.Lock()
	h.items = append([]TransferItem{item}, h.items...)
	h.saveHistoryLocked()
	h.mu.Unlock()
	h.broadcastUpdate()

	writeJSON(w, http.StatusCreated, item)
}

func (h *HubServer) handleDownload(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	id := strings.TrimPrefix(r.URL.Path, "/api/download/")
	if id == "" || strings.Contains(id, "/") {
		http.NotFound(w, r)
		return
	}

	h.mu.RLock()
	var target *TransferItem
	for i := range h.items {
		if h.items[i].ID == id && h.items[i].Kind == "file" {
			cp := h.items[i]
			target = &cp
			break
		}
	}
	h.mu.RUnlock()

	if target == nil {
		http.NotFound(w, r)
		return
	}

	fullPath := filepath.Join(h.storageDir, target.StoredName)
	encoded := url.PathEscape(target.FileName)
	w.Header().Set("Content-Disposition", fmt.Sprintf(`attachment; filename="%s"; filename*=UTF-8''%s`, target.FileName, encoded))
	http.ServeFile(w, r, fullPath)
}

func (h *HubServer) handleDownloadAll(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	h.mu.RLock()
	fileItems := make([]TransferItem, 0)
	for _, it := range h.items {
		if it.Kind == "file" && it.StoredName != "" {
			fileItems = append(fileItems, it)
		}
	}
	h.mu.RUnlock()

	if len(fileItems) == 0 {
		writeJSON(w, http.StatusNotFound, map[string]string{"error": "no files available"})
		return
	}

	zipName := fmt.Sprintf("小华实施_收发文件_%s.zip", time.Now().Format("20060102_150405"))
	encoded := url.PathEscape(zipName)
	w.Header().Set("Content-Type", "application/zip")
	w.Header().Set("Content-Disposition", fmt.Sprintf(`attachment; filename="%s"; filename*=UTF-8''%s`, zipName, encoded))

	zw := zip.NewWriter(w)
	usedNames := make(map[string]int)
	for _, it := range fileItems {
		fullPath := filepath.Join(h.storageDir, it.StoredName)
		src, err := os.Open(fullPath)
		if err != nil {
			continue
		}
		entryName := it.FileName
		if cnt := usedNames[entryName]; cnt > 0 {
			ext := filepath.Ext(entryName)
			base := strings.TrimSuffix(entryName, ext)
			entryName = fmt.Sprintf("%s_%d%s", base, cnt+1, ext)
		}
		usedNames[it.FileName]++

		if fw, err := zw.Create(entryName); err == nil {
			_, _ = io.Copy(fw, src)
		}
		_ = src.Close()
	}
	_ = zw.Close()
}

func (h *HubServer) handleQR(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	text := strings.TrimSpace(r.URL.Query().Get("text"))
	if text == "" {
		ip := detectLocalIPv4()
		text = fmt.Sprintf("http://%s:%d", ip, h.port)
	}
	svg, err := renderQRSVG(text)
	if err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}
	w.Header().Set("Content-Type", "image/svg+xml; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	_, _ = io.WriteString(w, svg)
}

func isLoopbackRemote(remoteAddr string) bool {
	host, _, err := net.SplitHostPort(remoteAddr)
	if err != nil {
		host = remoteAddr
	}
	ip := net.ParseIP(strings.Trim(host, "[]"))
	return ip != nil && ip.IsLoopback()
}

func openDirectory(dir string) error {
	switch runtime.GOOS {
	case "windows":
		return exec.Command("explorer", dir).Start()
	case "darwin":
		return exec.Command("open", dir).Start()
	default:
		return exec.Command("xdg-open", dir).Start()
	}
}

func (h *HubServer) handleOpenDir(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	if !isLoopbackRemote(r.RemoteAddr) {
		writeJSON(w, http.StatusForbidden, map[string]string{"error": "仅允许本机操作打开目录"})
		return
	}
	if err := openDirectory(h.storageDir); err != nil {
		writeJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{"status": "opened", "dir": h.storageDir})
}

func (h *HubServer) handleItemDelete(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodDelete {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	id := strings.TrimPrefix(r.URL.Path, "/api/items/")
	if id == "" || strings.Contains(id, "/") {
		http.NotFound(w, r)
		return
	}

	h.mu.Lock()
	idx := -1
	var removed TransferItem
	for i, it := range h.items {
		if it.ID == id {
			idx = i
			removed = it
			break
		}
	}
	if idx >= 0 {
		h.items = append(h.items[:idx], h.items[idx+1:]...)
		h.saveHistoryLocked()
	}
	h.mu.Unlock()

	if idx < 0 {
		http.NotFound(w, r)
		return
	}
	if removed.Kind == "file" && removed.StoredName != "" {
		_ = os.Remove(filepath.Join(h.storageDir, removed.StoredName))
	}
	h.broadcastUpdate()
	writeJSON(w, http.StatusOK, map[string]string{"status": "deleted"})
}

func (h *HubServer) handleSSE(w http.ResponseWriter, r *http.Request) {
	flusher, ok := w.(http.Flusher)
	if !ok {
		http.Error(w, "streaming unsupported", http.StatusInternalServerError)
		return
	}
	w.Header().Set("Content-Type", "text/event-stream")
	w.Header().Set("Cache-Control", "no-cache")
	w.Header().Set("Connection", "keep-alive")

	ch := make(chan string, 8)
	h.sseMu.Lock()
	h.sseClients[ch] = struct{}{}
	h.sseMu.Unlock()

	defer func() {
		h.sseMu.Lock()
		delete(h.sseClients, ch)
		h.sseMu.Unlock()
	}()

	_, _ = fmt.Fprintf(w, "data: connected\n\n")
	flusher.Flush()

	heartbeat := time.NewTicker(15 * time.Second)
	defer heartbeat.Stop()

	ctx := r.Context()
	for {
		select {
		case <-ctx.Done():
			return
		case <-heartbeat.C:
			_, _ = fmt.Fprintf(w, ": ping\n\n")
			flusher.Flush()
		case msg := <-ch:
			_, _ = fmt.Fprintf(w, "data: %s\n\n", msg)
			flusher.Flush()
		}
	}
}

func (h *HubServer) snapshotsPath() string {
	return filepath.Join(h.storageDir, snapshotsFile)
}

func (h *HubServer) tasksPath() string {
	return filepath.Join(h.storageDir, tasksFile)
}

func writeJSONFileAtomic(path string, v any) {
	data, err := json.MarshalIndent(v, "", "  ")
	if err != nil {
		return
	}
	tmpPath := path + ".tmp"
	if err := os.WriteFile(tmpPath, data, 0o644); err != nil {
		return
	}
	if err := os.Rename(tmpPath, path); err != nil {
		_ = os.WriteFile(path, data, 0o644)
		_ = os.Remove(tmpPath)
	}
}

func (h *HubServer) loadVisionState() {
	if raw, err := os.ReadFile(h.snapshotsPath()); err == nil && len(raw) > 0 {
		var saved []map[string]any
		if err := json.Unmarshal(raw, &saved); err == nil {
			h.snapshots = saved
		}
	}
	if raw, err := os.ReadFile(h.tasksPath()); err == nil && len(raw) > 0 {
		var saved []SiteTask
		if err := json.Unmarshal(raw, &saved); err == nil {
			h.tasks = saved
		}
	}
}

func (h *HubServer) saveSnapshotsLocked() {
	writeJSONFileAtomic(h.snapshotsPath(), h.snapshots)
}

func (h *HubServer) saveTasksLocked() {
	writeJSONFileAtomic(h.tasksPath(), h.tasks)
}

func (h *HubServer) handleSnapshots(w http.ResponseWriter, r *http.Request) {
	switch r.Method {
	case http.MethodGet:
		h.mu.RLock()
		out := make([]map[string]any, len(h.snapshots))
		copy(out, h.snapshots)
		var latest map[string]any
		if len(out) > 0 {
			latest = out[0]
		}
		h.mu.RUnlock()
		writeJSON(w, http.StatusOK, map[string]any{
			"snapshots": out,
			"latest":    latest,
		})
	case http.MethodPost:
		var snap map[string]any
		if err := json.NewDecoder(io.LimitReader(r.Body, 4<<20)).Decode(&snap); err != nil || snap == nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid snapshot json"})
			return
		}
		project, _ := snap["project"].(string)
		project = strings.TrimSpace(project)
		if project == "" {
			project = "未命名项目"
			snap["project"] = project
		}
		if syncedAt, _ := snap["syncedAt"].(string); strings.TrimSpace(syncedAt) == "" {
			snap["syncedAt"] = time.Now().Format("01-02 15:04")
		}
		snap["receivedAt"] = time.Now().Format("2006-01-02 15:04:05")

		h.mu.Lock()
		filtered := make([]map[string]any, 0, len(h.snapshots)+1)
		filtered = append(filtered, snap)
		for _, old := range h.snapshots {
			if p, _ := old["project"].(string); strings.TrimSpace(p) == project {
				continue
			}
			filtered = append(filtered, old)
			if len(filtered) >= 30 {
				break
			}
		}
		h.snapshots = filtered
		h.saveSnapshotsLocked()
		h.mu.Unlock()
		h.broadcastUpdate()
		writeJSON(w, http.StatusCreated, map[string]any{"status": "ok", "project": project, "snapshot": snap})
	default:
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
	}
}

func (h *HubServer) handleTasks(w http.ResponseWriter, r *http.Request) {
	switch r.Method {
	case http.MethodGet:
		h.mu.RLock()
		out := make([]SiteTask, len(h.tasks))
		copy(out, h.tasks)
		h.mu.RUnlock()
		writeJSON(w, http.StatusOK, map[string]any{"tasks": out})
	case http.MethodPost:
		var req struct {
			Title    string `json:"title"`
			Project  string `json:"project"`
			Priority string `json:"priority"`
			Source   string `json:"source"`
		}
		if err := json.NewDecoder(io.LimitReader(r.Body, 1<<20)).Decode(&req); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid json"})
			return
		}
		title := strings.TrimSpace(req.Title)
		if title == "" {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": "title is required"})
			return
		}
		prio := strings.TrimSpace(req.Priority)
		if prio == "" {
			prio = "normal"
		}
		source := strings.TrimSpace(req.Source)
		if source == "" {
			source = "desktop"
		}
		task := SiteTask{
			ID:        randomID(),
			Title:     title,
			Project:   strings.TrimSpace(req.Project),
			Priority:  prio,
			Source:    source,
			Done:      false,
			CreatedAt: time.Now().Format("15:04:05"),
		}
		h.mu.Lock()
		h.tasks = append([]SiteTask{task}, h.tasks...)
		h.saveTasksLocked()
		h.mu.Unlock()
		h.broadcastUpdate()
		writeJSON(w, http.StatusCreated, task)
	default:
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
	}
}

func (h *HubServer) handleTaskAction(w http.ResponseWriter, r *http.Request) {
	sub := strings.TrimPrefix(r.URL.Path, "/api/tasks/")
	if sub == "" {
		http.NotFound(w, r)
		return
	}
	if strings.HasSuffix(sub, "/toggle") && r.Method == http.MethodPost {
		id := strings.TrimSuffix(sub, "/toggle")
		if id == "" || strings.Contains(id, "/") {
			http.NotFound(w, r)
			return
		}
		h.mu.Lock()
		var updated *SiteTask
		for i := range h.tasks {
			if h.tasks[i].ID == id {
				h.tasks[i].Done = !h.tasks[i].Done
				cp := h.tasks[i]
				updated = &cp
				h.saveTasksLocked()
				break
			}
		}
		h.mu.Unlock()
		if updated == nil {
			http.NotFound(w, r)
			return
		}
		h.broadcastUpdate()
		writeJSON(w, http.StatusOK, updated)
		return
	}
	if r.Method == http.MethodDelete {
		id := sub
		if strings.Contains(id, "/") {
			http.NotFound(w, r)
			return
		}
		h.mu.Lock()
		found := false
		next := make([]SiteTask, 0, len(h.tasks))
		for _, t := range h.tasks {
			if t.ID == id {
				found = true
				continue
			}
			next = append(next, t)
		}
		if found {
			h.tasks = next
			h.saveTasksLocked()
		}
		h.mu.Unlock()
		if !found {
			http.NotFound(w, r)
			return
		}
		h.broadcastUpdate()
		writeJSON(w, http.StatusOK, map[string]string{"status": "deleted"})
		return
	}
	http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
}

func detectPreviewContentType(fileName string) string {
	ext := strings.ToLower(filepath.Ext(fileName))
	switch ext {
	case ".cfg", ".conf", ".log", ".md", ".ini", ".txt", ".csv", ".yaml", ".yml":
		return "text/plain; charset=utf-8"
	case ".json":
		return "application/json; charset=utf-8"
	case ".svg":
		return "image/svg+xml"
	case ".png":
		return "image/png"
	case ".jpg", ".jpeg":
		return "image/jpeg"
	case ".webp":
		return "image/webp"
	case ".gif":
		return "image/gif"
	case ".pdf":
		return "application/pdf"
	}
	if ct := mime.TypeByExtension(ext); ct != "" {
		return ct
	}
	return "application/octet-stream"
}

func (h *HubServer) handlePreview(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	id := strings.TrimPrefix(r.URL.Path, "/api/preview/")
	if id == "" || strings.Contains(id, "/") {
		http.NotFound(w, r)
		return
	}
	h.mu.RLock()
	var target *TransferItem
	for i := range h.items {
		if h.items[i].ID == id && h.items[i].Kind == "file" {
			cp := h.items[i]
			target = &cp
			break
		}
	}
	h.mu.RUnlock()
	if target == nil {
		http.NotFound(w, r)
		return
	}
	fullPath := filepath.Join(h.storageDir, target.StoredName)
	w.Header().Set("Content-Type", detectPreviewContentType(target.FileName))
	w.Header().Set("Content-Disposition", fmt.Sprintf(`inline; filename="%s"`, sanitizeFileName(target.FileName)))
	http.ServeFile(w, r, fullPath)
}

func buildDemoSnapshot() map[string]any {
	return map[string]any{
		"project":    "智慧园区三期 · 未来示范工程",
		"deviceName": "小华实施演示终端",
		"appVersion": appVersion,
		"syncedAt":   time.Now().Format("01-02 15:04"),
		"summary": map[string]any{
			"readinessScore":  86,
			"photoCount":      6,
			"pinCount":        6,
			"pinIssueCount":   1,
			"rackUnitsCount":  7,
			"rackTotalU":      13,
			"rackTotalWatts":  965,
			"checklistTotal":  10,
			"checklistPassed": 7,
			"checklistFailed": 2,
			"openDefects":     3,
			"highDefects":     2,
			"pendingTodos":    3,
			"fileCount":       3,
			"signed":          true,
		},
		"tagDistribution": map[string]any{
			"A栋数据中心": 3,
			"B栋研发楼":  3,
		},
		"blueprint": map[string]any{
			"title":        "A栋核心机房 · 弱电点位拓扑图",
			"templateType": "server_room",
			"pins": []any{
				map[string]any{"id": "core", "label": "CORE-SW-01 核心交换机", "category": "switch", "status": "verified", "x": 0.48, "y": 0.44, "ip": "10.10.0.1"},
				map[string]any{"id": "cam1", "label": "CAM-01 入口半球", "category": "camera", "status": "verified", "x": 0.24, "y": 0.28, "ip": "10.10.20.11", "uplinkPinId": "core"},
				map[string]any{"id": "ap1", "label": "AP-01 值班区吸顶", "category": "ap", "status": "installed", "x": 0.74, "y": 0.26, "ip": "10.10.30.21", "uplinkPinId": "core"},
				map[string]any{"id": "odf1", "label": "ODF-A 光纤总配线", "category": "fiber", "status": "verified", "x": 0.22, "y": 0.74, "uplinkPinId": "core"},
				map[string]any{"id": "acs1", "label": "ACS-02 空调侧门禁", "category": "access", "status": "installed", "x": 0.76, "y": 0.72, "ip": "10.10.40.12", "uplinkPinId": "core"},
				map[string]any{"id": "def1", "label": "POE-03 桥架松动点", "category": "defect", "status": "issue", "x": 0.56, "y": 0.76, "ip": "10.10.10.13", "uplinkPinId": "core"},
			},
		},
		"rackUnits": []any{
			map[string]any{"startU": 41, "heightU": 1, "name": "ODF-24 光纤配线架", "category": "odf", "powerWatts": 0, "portsUsed": 18, "portsTotal": 24, "status": "ok"},
			map[string]any{"startU": 39, "heightU": 2, "name": "CE6881 核心汇聚交换机", "category": "switch", "ip": "10.10.0.1", "powerWatts": 180, "portsUsed": 32, "portsTotal": 48, "status": "ok"},
			map[string]any{"startU": 37, "heightU": 1, "name": "USG6555E 出口防火墙", "category": "firewall", "ip": "10.10.0.254", "powerWatts": 95, "portsUsed": 8, "portsTotal": 12, "status": "ok"},
			map[string]any{"startU": 32, "heightU": 2, "name": "NVR-64CH 存储录像机", "category": "nvr", "ip": "10.10.20.5", "powerWatts": 160, "portsUsed": 2, "portsTotal": 4, "status": "warn"},
			map[string]any{"startU": 28, "heightU": 2, "name": "PoE 接入交换机 S5735", "category": "switch", "ip": "10.10.10.13", "powerWatts": 310, "portsUsed": 21, "portsTotal": 24, "status": "ok"},
			map[string]any{"startU": 1, "heightU": 4, "name": "UPS 10kVA 在线式电源", "category": "ups", "ip": "10.10.0.200", "powerWatts": 220, "portsUsed": 2, "portsTotal": 2, "status": "ok"},
		},
		"inspectionItems": []any{
			map[string]any{"phase": "机房环境", "title": "机柜垂直度与接地电阻复核", "standard": "实测 0.6Ω (< 1Ω)", "status": "pass"},
			map[string]any{"phase": "网络割接", "title": "核心万兆光口误码与光衰", "standard": "Rx -3.2dBm, CRC=0", "status": "pass"},
			map[string]any{"phase": "布线工艺", "title": "B栋弱电井桥架跨接接地", "standard": "缺 1 处铜编织带跨接", "status": "fail"},
		},
		"defects": []any{
			map[string]any{"title": "B栋3F桥架线缆下垂与标签脱落", "severity": "high", "status": "open", "assignee": "李工（布线组）"},
			map[string]any{"title": "NVR 7号盘位扩容硬盘尚未上架", "severity": "medium", "status": "in_progress", "assignee": "王工（存储组）"},
			map[string]any{"title": "弱电井桥架跨接接地线待补齐", "severity": "high", "status": "open", "assignee": "赵工（电气组）"},
		},
		"signature": map[string]any{
			"signerName": "张总监",
			"signerRole": "甲方代表",
			"signedAt":   time.Now().Format("01-02 15:04"),
		},
	}
}

func snapString(m map[string]any, key string) string {
	if m == nil {
		return ""
	}
	if v, ok := m[key]; ok && v != nil {
		return fmt.Sprint(v)
	}
	return ""
}

func (h *HubServer) handleReportExport(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	useDemo := r.URL.Query().Get("demo") == "1"
	var snap map[string]any
	if !useDemo {
		h.mu.RLock()
		if len(h.snapshots) > 0 {
			snap = h.snapshots[0]
		}
		h.mu.RUnlock()
	}
	if snap == nil {
		snap = buildDemoSnapshot()
	}

	proj := snapString(snap, "project")
	if proj == "" {
		proj = "小华实施项目"
	}
	summary, _ := snap["summary"].(map[string]any)
	readiness := snapString(summary, "readinessScore")
	if readiness == "" {
		readiness = "0"
	}

	var checkRows strings.Builder
	if items, ok := snap["inspectionItems"].([]any); ok {
		for _, raw := range items {
			if m, ok := raw.(map[string]any); ok {
				checkRows.WriteString(fmt.Sprintf("<tr><td>%s</td><td><strong>%s</strong></td><td>%s</td><td>%s</td></tr>",
					html.EscapeString(snapString(m, "phase")),
					html.EscapeString(snapString(m, "title")),
					html.EscapeString(snapString(m, "standard")),
					html.EscapeString(snapString(m, "status")),
				))
			}
		}
	}

	var defectRows strings.Builder
	if list, ok := snap["defects"].([]any); ok {
		for _, raw := range list {
			if m, ok := raw.(map[string]any); ok {
				defectRows.WriteString(fmt.Sprintf("<tr><td><strong>%s</strong></td><td>%s</td><td>%s</td><td>%s</td></tr>",
					html.EscapeString(snapString(m, "title")),
					html.EscapeString(snapString(m, "severity")),
					html.EscapeString(snapString(m, "assignee")),
					html.EscapeString(snapString(m, "status")),
				))
			}
		}
	}

	var rackRows strings.Builder
	if list, ok := snap["rackUnits"].([]any); ok {
		for _, raw := range list {
			if m, ok := raw.(map[string]any); ok {
				rackRows.WriteString(fmt.Sprintf("<tr><td>%sU</td><td><strong>%s</strong></td><td>%s</td><td>%sW</td></tr>",
					html.EscapeString(snapString(m, "startU")),
					html.EscapeString(snapString(m, "name")),
					html.EscapeString(snapString(m, "ip")),
					html.EscapeString(snapString(m, "powerWatts")),
				))
			}
		}
	}

	reportHTML := fmt.Sprintf(`<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="UTF-8" />
<title>小华实施 · %s 交付验收报告</title>
<style>
  body{margin:0;padding:28px 18px;font-family:-apple-system,BlinkMacSystemFont,"Segoe UI","PingFang SC","Microsoft YaHei",sans-serif;background:#FAF6EE;color:#2B2723;}
  .doc{max-width:920px;margin:0 auto;display:flex;flex-direction:column;gap:16px;}
  .card{background:#FFFDF8;border:1.8px solid #3F3932;border-radius:16px;box-shadow:3px 3px 0 rgba(166,138,100,0.16);padding:18px 20px;}
  .hero{border-top:6px solid #3B6EA5;display:flex;justify-content:space-between;align-items:center;gap:12px;flex-wrap:wrap;}
  .score{background:#E4F4F1;border:1.6px solid #2F8F83;border-radius:12px;padding:10px 18px;text-align:center;}
  .score strong{display:block;font-size:28px;color:#2F8F83;font-family:monospace;}
  .kpis{display:grid;grid-template-columns:repeat(auto-fit,minmax(130px,1fr));gap:10px;}
  .kpi{background:#FAF6EE;border:1.2px solid #E3DACB;border-radius:10px;padding:10px;}
  .kpi span{font-size:11px;color:#665E54;}.kpi strong{display:block;font-size:20px;margin-top:3px;font-family:monospace;}
  h2{margin:0 0 10px;font-size:15px;border-left:4px solid #2F8F83;padding-left:9px;}
  table{width:100%%;border-collapse:collapse;font-size:12.5px;}
  th,td{padding:8px 10px;border-bottom:1px solid #E3DACB;text-align:left;}
  th{background:#FAF6EE;color:#665E54;}
</style>
</head>
<body>
<div class="doc">
  <div class="card hero">
    <div>
      <div style="font-size:11.5px;color:#3B6EA5;font-weight:700;">小华实施 · 电脑端指挥中心 v%s</div>
      <h1 style="margin:4px 0 6px;font-size:22px;">%s</h1>
      <div style="font-size:12px;color:#665E54;">来源终端：%s · 同步时间：%s · 导出时间：%s</div>
    </div>
    <div class="score"><strong>%s%%</strong><span style="font-size:11px;color:#665E54;">综合就绪度</span></div>
  </div>
  <div class="card">
    <h2>核心交付指标</h2>
    <div class="kpis">
      <div class="kpi"><span>归档照片</span><strong>%s</strong></div>
      <div class="kpi"><span>图纸点位</span><strong>%s</strong></div>
      <div class="kpi"><span>机柜功耗</span><strong>%sW</strong></div>
      <div class="kpi"><span>验收通过</span><strong>%s/%s</strong></div>
      <div class="kpi"><span>未闭环隐患</span><strong>%s</strong></div>
    </div>
  </div>
  <div class="card"><h2>机柜 U 位明细</h2><table><thead><tr><th>U位</th><th>设备名称</th><th>管理 IP</th><th>功耗</th></tr></thead><tbody>%s</tbody></table></div>
  <div class="card"><h2>验收检查项</h2><table><thead><tr><th>阶段</th><th>检查项</th><th>标准/实测</th><th>结果</th></tr></thead><tbody>%s</tbody></table></div>
  <div class="card"><h2>隐患整改闭环</h2><table><thead><tr><th>隐患标题</th><th>级别</th><th>责任人</th><th>状态</th></tr></thead><tbody>%s</tbody></table></div>
</div>
</body>
</html>`,
		html.EscapeString(proj),
		html.EscapeString(appVersion),
		html.EscapeString(proj),
		html.EscapeString(snapString(snap, "deviceName")),
		html.EscapeString(snapString(snap, "syncedAt")),
		html.EscapeString(time.Now().Format("2006-01-02 15:04")),
		html.EscapeString(readiness),
		html.EscapeString(snapString(summary, "photoCount")),
		html.EscapeString(snapString(summary, "pinCount")),
		html.EscapeString(snapString(summary, "rackTotalWatts")),
		html.EscapeString(snapString(summary, "checklistPassed")),
		html.EscapeString(snapString(summary, "checklistTotal")),
		html.EscapeString(snapString(summary, "openDefects")),
		rackRows.String(),
		checkRows.String(),
		defectRows.String(),
	)

	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	if r.URL.Query().Get("inline") == "1" {
		w.Header().Set("Content-Disposition", `inline; filename="fieldkit_report.html"`)
	} else {
		fileName := fmt.Sprintf("小华实施_%s_交付验收报告.html", sanitizeFileName(proj))
		w.Header().Set("Content-Disposition", fmt.Sprintf(`attachment; filename="%s"; filename*=UTF-8''%s`, fileName, url.PathEscape(fileName)))
	}
	_, _ = w.Write([]byte(reportHTML))
}

func (h *HubServer) startUDPDiscoveryOnPort(ctx context.Context, port int) (int, error) {
	addr, err := net.ResolveUDPAddr("udp4", fmt.Sprintf(":%d", port))
	if err != nil {
		return 0, err
	}
	conn, err := net.ListenUDP("udp4", addr)
	if err != nil {
		return 0, err
	}
	actualPort := conn.LocalAddr().(*net.UDPAddr).Port

	go func() {
		<-ctx.Done()
		_ = conn.Close()
	}()

	go func() {
		defer conn.Close()
		buf := make([]byte, 1024)
		for {
			n, remote, err := conn.ReadFromUDP(buf)
			if err != nil {
				if ctx.Err() != nil {
					return
				}
				continue
			}
			msg := strings.ToUpper(strings.TrimSpace(string(buf[:n])))
			if strings.HasPrefix(msg, discoverMagic) {
				ip, ips := detectLocalIPv4ForPeer(remote.IP)
				payload, err := json.Marshal(DeviceInfo{
					DeviceName: h.deviceName,
					IP:         ip,
					IPs:        ips,
					Port:       h.port,
					Version:    appVersion,
				})
				if err == nil {
					_, _ = conn.WriteToUDP(payload, remote)
				}
			}
		}
	}()

	return actualPort, nil
}

func (h *HubServer) startUDPDiscovery(ctx context.Context) {
	if _, err := h.startUDPDiscoveryOnPort(ctx, discoverPort); err != nil {
		log.Printf("UDP discovery listen error (port %d): %v", discoverPort, err)
	}
}

func (h *HubServer) sendUDPBeaconsOnce(targetPort int) {
	ifaces := listLocalIPv4Interfaces()
	if len(ifaces) == 0 {
		return
	}
	hasNonVirtual := false
	for _, nic := range ifaces {
		if !nic.IsVirtual {
			hasNonVirtual = true
			break
		}
	}
	allIPs := collectCandidateLANIPs(ifaces, "")
	sentLimited := false

	for _, nic := range ifaces {
		if hasNonVirtual && nic.IsVirtual {
			continue
		}
		if nic.BroadcastIP == nil || nic.BroadcastIP.Equal(nic.IP) {
			continue
		}
		ips := collectCandidateLANIPs(ifaces, nic.IP.String())
		if len(ips) == 0 {
			ips = allIPs
		}
		payload, err := json.Marshal(DeviceInfo{
			DeviceName: h.deviceName,
			IP:         nic.IP.String(),
			IPs:        ips,
			Port:       h.port,
			Version:    appVersion,
		})
		if err != nil {
			continue
		}
		conn, err := net.ListenUDP("udp4", &net.UDPAddr{IP: nic.IP, Port: 0})
		if err != nil {
			continue
		}
		_, _ = conn.WriteToUDP(payload, &net.UDPAddr{IP: nic.BroadcastIP, Port: targetPort})
		if !sentLimited {
			_, _ = conn.WriteToUDP(payload, &net.UDPAddr{IP: net.IPv4bcast, Port: targetPort})
			sentLimited = true
		}
		_ = conn.Close()
	}
}

func (h *HubServer) startUDPBeacon(ctx context.Context, interval time.Duration) {
	if interval <= 0 {
		interval = 1500 * time.Millisecond
	}
	go func() {
		h.sendUDPBeaconsOnce(beaconPort)
		ticker := time.NewTicker(interval)
		defer ticker.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
				h.sendUDPBeaconsOnce(beaconPort)
			}
		}
	}()
}

func openBrowser(targetURL string) {
	switch runtime.GOOS {
	case "windows":
		_ = exec.Command("rundll32", "url.dll,FileProtocolHandler", targetURL).Start()
	case "darwin":
		_ = exec.Command("open", targetURL).Start()
	default:
		_ = exec.Command("xdg-open", targetURL).Start()
	}
}

func bindHTTPListener(preferredPort int, maxAttempts int) (net.Listener, int, error) {
	if preferredPort <= 0 || preferredPort > 65535 {
		preferredPort = 8765
	}
	if maxAttempts < 1 {
		maxAttempts = 1
	}
	var lastErr error
	for offset := 0; offset < maxAttempts; offset++ {
		p := preferredPort + offset
		if p > 65535 {
			break
		}
		ln, err := net.Listen("tcp", fmt.Sprintf(":%d", p))
		if err == nil {
			return ln, p, nil
		}
		lastErr = err
	}
	return nil, 0, lastErr
}

func pauseBeforeExitOnWindows() {
	if runtime.GOOS == "windows" {
		fmt.Print("按回车键退出...")
		_, _ = bufio.NewReader(os.Stdin).ReadString('\n')
	}
}

func main() {
	hostName, _ := os.Hostname()
	if hostName == "" {
		hostName = "小华实施终端"
	}

	port := flag.Int("port", 8765, "HTTP listen port")
	dir := flag.String("dir", "./received_files", "Directory to store received files")
	name := flag.String("name", hostName, "Display name of this Windows terminal")
	noBrowser := flag.Bool("no-browser", false, "Do not automatically open browser on startup")
	flag.Parse()

	ln, actualPort, err := bindHTTPListener(*port, 11)
	if err != nil {
		fmt.Printf("[错误] 无法监听端口 %d（及后续备用端口）: %v\n", *port, err)
		fmt.Println("提示：请检查是否已启动另一个小华实施局域网终端，或使用 -port 指定其他端口。")
		pauseBeforeExitOnWindows()
		os.Exit(1)
	}
	defer ln.Close()

	hub, err := NewHubServer(*name, actualPort, *dir)
	if err != nil {
		fmt.Printf("[错误] 初始化存储目录失败: %v\n", err)
		pauseBeforeExitOnWindows()
		os.Exit(1)
	}

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	hub.startUDPDiscovery(ctx)
	hub.startUDPBeacon(ctx, 1500*time.Millisecond)

	ifaces := listLocalIPv4Interfaces()
	lanIP := detectLocalIPv4()
	candidateIPs := collectCandidateLANIPs(ifaces, lanIP)
	lanURL := fmt.Sprintf("http://%s:%d", lanIP, actualPort)
	localURL := fmt.Sprintf("http://127.0.0.1:%d", actualPort)

	fmt.Println("========================================")
	fmt.Printf("  小华实施 · 局域网收发终端 v%s (%s)\n", appVersion, hub.deviceName)
	if actualPort != *port {
		fmt.Printf("  注意: 默认端口 %d 已被占用，已自动切换为 %d\n", *port, actualPort)
	}
	fmt.Printf("  本机访问: %s\n", localURL)
	fmt.Printf("  手机连接: %s\n", lanURL)
	if len(candidateIPs) > 1 {
		for _, extraIP := range candidateIPs[1:] {
			fmt.Printf("  备选地址: http://%s:%d\n", extraIP, actualPort)
		}
	}
	fmt.Printf("  局域网发现: UDP :%d (探测) / :%d (广播信标)\n", discoverPort, beaconPort)
	fmt.Printf("  保存目录: %s\n", hub.storageDir)
	fmt.Println("  提示: 若手机无法扫描或连接，请在 Windows 防火墙允许本程序访问专用/公用网络")
	fmt.Println("========================================")

	if !*noBrowser {
		go func() {
			time.Sleep(350 * time.Millisecond)
			openBrowser(localURL)
		}()
	}

	if err := http.Serve(ln, hub.Routes()); err != nil {
		fmt.Printf("[错误] 服务异常退出: %v\n", err)
		pauseBeforeExitOnWindows()
		os.Exit(1)
	}
}
