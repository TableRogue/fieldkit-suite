package main

import (
	"context"
	"crypto/rand"
	"embed"
	"encoding/hex"
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"log"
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

//go:embed web/index.html
var webFS embed.FS

const (
	appVersion    = "0.1.2"
	discoverPort  = 8766
	beaconPort    = 8767
	discoverMagic = "FIELDKIT_DISCOVER"
	maxUploadSize = 512 << 20 // 512 MB
)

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

type DeviceInfo struct {
	DeviceName string   `json:"deviceName"`
	IP         string   `json:"ip"`
	IPs        []string `json:"ips,omitempty"`
	Port       int      `json:"port"`
	Version    string   `json:"version"`
}

type HubServer struct {
	mu          sync.RWMutex
	deviceName  string
	port        int
	storageDir  string
	items       []TransferItem
	sseClients  map[chan string]struct{}
	sseMu       sync.Mutex
}

func NewHubServer(deviceName string, port int, storageDir string) (*HubServer, error) {
	if err := os.MkdirAll(storageDir, 0o755); err != nil {
		return nil, err
	}
	return &HubServer{
		deviceName: deviceName,
		port:       port,
		storageDir: storageDir,
		items:      make([]TransferItem, 0, 64),
		sseClients: make(map[chan string]struct{}),
	}, nil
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
	mux.HandleFunc("/api/info", h.withCORS(h.handleInfo))
	mux.HandleFunc("/api/items", h.withCORS(h.handleItems))
	mux.HandleFunc("/api/items/", h.withCORS(h.handleItemDelete))
	mux.HandleFunc("/api/text", h.withCORS(h.handleSendText))
	mux.HandleFunc("/api/upload", h.withCORS(h.handleUpload))
	mux.HandleFunc("/api/download/", h.withCORS(h.handleDownload))
	mux.HandleFunc("/api/events", h.withCORS(h.handleSSE))
	return mux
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
	})
}

func (h *HubServer) handleItems(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	h.mu.RLock()
	out := make([]TransferItem, len(h.items))
	copy(out, h.items)
	h.mu.RUnlock()
	writeJSON(w, http.StatusOK, map[string]any{"items": out})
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

	ctx := r.Context()
	for {
		select {
		case <-ctx.Done():
			return
		case msg := <-ch:
			_, _ = fmt.Fprintf(w, "data: %s\n\n", msg)
			flusher.Flush()
		}
	}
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

func main() {
	hostName, _ := os.Hostname()
	if hostName == "" {
		hostName = "Windows 实施终端"
	}

	port := flag.Int("port", 8765, "HTTP listen port")
	dir := flag.String("dir", "./received_files", "Directory to store received files")
	name := flag.String("name", hostName, "Display name of this Windows terminal")
	noBrowser := flag.Bool("no-browser", false, "Do not automatically open browser on startup")
	flag.Parse()

	hub, err := NewHubServer(*name, *port, *dir)
	if err != nil {
		log.Fatalf("初始化存储目录失败: %v", err)
	}

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	hub.startUDPDiscovery(ctx)
	hub.startUDPBeacon(ctx, 1500*time.Millisecond)

	ifaces := listLocalIPv4Interfaces()
	lanIP := detectLocalIPv4()
	candidateIPs := collectCandidateLANIPs(ifaces, lanIP)
	lanURL := fmt.Sprintf("http://%s:%d", lanIP, *port)
	localURL := fmt.Sprintf("http://127.0.0.1:%d", *port)

	fmt.Println("========================================")
	fmt.Printf("  工勘 · 局域网收发终端 v%s (%s)\n", appVersion, hub.deviceName)
	fmt.Printf("  本机访问: %s\n", localURL)
	fmt.Printf("  手机连接: %s\n", lanURL)
	if len(candidateIPs) > 1 {
		for _, extraIP := range candidateIPs[1:] {
			fmt.Printf("  备选地址: http://%s:%d\n", extraIP, *port)
		}
	}
	fmt.Printf("  局域网发现: UDP :%d (探测) / :%d (广播信标)\n", discoverPort, beaconPort)
	fmt.Printf("  保存目录: %s\n", *dir)
	fmt.Println("  提示: 若手机无法扫描或连接，请在 Windows 防火墙允许本程序访问专用/公用网络")
	fmt.Println("========================================")

	if !*noBrowser {
		go func() {
			time.Sleep(350 * time.Millisecond)
			openBrowser(localURL)
		}()
	}

	addr := fmt.Sprintf(":%d", *port)
	if err := http.ListenAndServe(addr, hub.Routes()); err != nil {
		log.Fatalf("服务启动失败: %v", err)
	}
}
