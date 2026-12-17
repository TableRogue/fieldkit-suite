package main

import (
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
	"strings"
	"sync"
	"time"
)

//go:embed web/index.html
var webFS embed.FS

const (
	appVersion    = "1.0.0"
	discoverPort  = 8766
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
	DeviceName string `json:"deviceName"`
	IP         string `json:"ip"`
	Port       int    `json:"port"`
	Version    string `json:"version"`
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

func detectLocalIPv4() string {
	ifaces, err := net.Interfaces()
	if err != nil {
		return "127.0.0.1"
	}
	var fallback string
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
			switch v := addr.(type) {
			case *net.IPNet:
				ip = v.IP
			case *net.IPAddr:
				ip = v.IP
			}
			if ip == nil || ip.IsLoopback() {
				continue
			}
			v4 := ip.To4()
			if v4 == nil {
				continue
			}
			s := v4.String()
			if strings.HasPrefix(s, "192.168.") || strings.HasPrefix(s, "10.") || strings.HasPrefix(s, "172.") {
				return s
			}
			if fallback == "" {
				fallback = s
			}
		}
	}
	if fallback != "" {
		return fallback
	}
	return "127.0.0.1"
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
	writeJSON(w, http.StatusOK, DeviceInfo{
		DeviceName: h.deviceName,
		IP:         detectLocalIPv4(),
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

func (h *HubServer) startUDPDiscovery() {
	addr, err := net.ResolveUDPAddr("udp4", fmt.Sprintf(":%d", discoverPort))
	if err != nil {
		log.Printf("UDP discovery resolve error: %v", err)
		return
	}
	conn, err := net.ListenUDP("udp4", addr)
	if err != nil {
		log.Printf("UDP discovery listen error (port %d): %v", discoverPort, err)
		return
	}
	defer conn.Close()

	buf := make([]byte, 512)
	for {
		n, remote, err := conn.ReadFromUDP(buf)
		if err != nil {
			continue
		}
		if strings.TrimSpace(string(buf[:n])) == discoverMagic {
			payload, _ := json.Marshal(DeviceInfo{
				DeviceName: h.deviceName,
				IP:         detectLocalIPv4(),
				Port:       h.port,
				Version:    appVersion,
			})
			_, _ = conn.WriteToUDP(payload, remote)
		}
	}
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

	go hub.startUDPDiscovery()

	lanIP := detectLocalIPv4()
	lanURL := fmt.Sprintf("http://%s:%d", lanIP, *port)
	localURL := fmt.Sprintf("http://127.0.0.1:%d", *port)

	fmt.Println("========================================")
	fmt.Printf("  工勘 · 局域网收发终端 (%s)\n", hub.deviceName)
	fmt.Printf("  本机访问: %s\n", localURL)
	fmt.Printf("  手机连接: %s\n", lanURL)
	fmt.Printf("  保存目录: %s\n", *dir)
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
