package main

import (
	"archive/zip"
	"encoding/json"
	"fmt"
	"io"
	"mime/multipart"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"time"
)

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

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}

func (h *HubServer) Routes() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("/", h.handleIndex)
	mux.HandleFunc("/icon.png", h.handleIcon)
	mux.HandleFunc("/api/info", h.withSecurity(false, false, h.handleInfo))
	mux.HandleFunc("/api/qr", h.withSecurity(false, false, h.handleQR))
	mux.HandleFunc("/api/items", h.withSecurity(true, false, h.handleItems))
	mux.HandleFunc("/api/items/", h.withSecurity(true, false, h.handleItemDelete))
	mux.HandleFunc("/api/text", h.withSecurity(true, false, h.handleSendText))
	mux.HandleFunc("/api/upload", h.withSecurity(true, false, h.handleUpload))
	mux.HandleFunc("/api/download/", h.withSecurity(true, false, h.handleDownload))
	mux.HandleFunc("/api/download-all", h.withSecurity(true, false, h.handleDownloadAll))
	mux.HandleFunc("/api/open-dir", h.withSecurity(true, true, h.handleOpenDir))
	mux.HandleFunc("/api/events", h.withSecurity(true, false, h.handleSSE))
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
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.Header().Set("X-Frame-Options", "SAMEORIGIN")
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
	pin := h.Pin()
	info := DeviceInfo{
		DeviceName:   h.deviceName,
		IP:           ip,
		IPs:          ips,
		Port:         h.port,
		Version:      appVersion,
		StorageDir:   h.storageDir,
		AuthRequired: pin != "",
	}
	if isLoopbackRemote(r.RemoteAddr) && pin != "" {
		info.LocalPin = pin
	}
	writeJSON(w, http.StatusOK, info)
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
			if it.Kind == "file" && isSafeStoredName(it.StoredName) {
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
		Sender   string `json:"sender"`
		SenderID string `json:"senderId"`
		Text     string `json:"text"`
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
	sender := strings.TrimSpace(req.Sender)
	if sender == "" {
		sender = "未知设备"
	}

	item := TransferItem{
		ID:        randomID(),
		Kind:      "text",
		Sender:    sender,
		SenderID:  strings.TrimSpace(req.SenderID),
		Text:      req.Text,
		CreatedAt: formatItemTime(time.Now()),
	}

	h.mu.Lock()
	h.appendItemLocked(item)
	h.saveHistoryLocked()
	h.mu.Unlock()
	h.broadcastUpdate()

	writeJSON(w, http.StatusCreated, item)
}

func readFormPartLimited(part *multipart.Part, limit int64) (string, error) {
	data, err := io.ReadAll(io.LimitReader(part, limit))
	if err != nil {
		return "", err
	}
	return strings.TrimSpace(string(data)), nil
}

func (h *HubServer) handleUpload(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	r.Body = http.MaxBytesReader(w, r.Body, maxUploadSize)
	mr, err := r.MultipartReader()
	if err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid multipart request"})
		return
	}

	id := randomID()
	var (
		sender     string
		senderID   string
		project    string
		version    string
		safeName   string
		written    int64
		gotFile    bool
		partTmp    string
		storedName string
	)

	cleanupTemp := func() {
		if partTmp != "" {
			_ = os.Remove(partTmp)
			partTmp = ""
		}
	}
	defer cleanupTemp()

	for {
		part, nextErr := mr.NextPart()
		if nextErr == io.EOF {
			break
		}
		if nextErr != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": "failed reading multipart stream"})
			return
		}

		field := part.FormName()
		if field == "file" {
			if gotFile {
				_ = part.Close()
				continue
			}
			safeName = sanitizeFileName(part.FileName())
			partTmp = filepath.Join(h.storageDir, ".uploading_"+id+".part")
			dst, err := os.Create(partTmp)
			if err != nil {
				_ = part.Close()
				writeJSON(w, http.StatusInternalServerError, map[string]string{"error": "cannot create file"})
				return
			}
			n, copyErr := io.Copy(dst, part)
			closeErr := dst.Close()
			_ = part.Close()
			if copyErr != nil || closeErr != nil {
				writeJSON(w, http.StatusInternalServerError, map[string]string{"error": "failed saving file"})
				return
			}
			written = n
			gotFile = true
			continue
		}

		switch field {
		case "sender":
			if v, err := readFormPartLimited(part, 4096); err == nil {
				sender = v
			}
		case "senderId":
			if v, err := readFormPartLimited(part, 4096); err == nil {
				senderID = v
			}
		case "project":
			if v, err := readFormPartLimited(part, 4096); err == nil {
				project = v
			}
		case "version":
			if v, err := readFormPartLimited(part, 4096); err == nil {
				version = v
			}
		default:
			_, _ = io.Copy(io.Discard, io.LimitReader(part, 4096))
		}
		_ = part.Close()
	}

	if !gotFile {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "file field is required"})
		return
	}

	storedName = id + "_" + safeName
	dstPath := filepath.Join(h.storageDir, storedName)
	if err := os.Rename(partTmp, dstPath); err != nil {
		writeJSON(w, http.StatusInternalServerError, map[string]string{"error": "failed finalizing file"})
		return
	}
	partTmp = ""

	if sender == "" {
		sender = "局域网设备"
	}

	item := TransferItem{
		ID:         id,
		Kind:       "file",
		Sender:     sender,
		SenderID:   senderID,
		FileName:   safeName,
		StoredName: storedName,
		Size:       written,
		SizeText:   formatBytes(written),
		Project:    project,
		Version:    version,
		CreatedAt:  formatItemTime(time.Now()),
	}

	h.mu.Lock()
	h.appendItemLocked(item)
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

	if target == nil || !isSafeStoredName(target.StoredName) {
		http.NotFound(w, r)
		return
	}

	fullPath := filepath.Join(h.storageDir, target.StoredName)
	w.Header().Set("Content-Disposition", formatContentDisposition(target.FileName))
	w.Header().Set("X-Content-Type-Options", "nosniff")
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
		if it.Kind == "file" && isSafeStoredName(it.StoredName) {
			fileItems = append(fileItems, it)
		}
	}
	h.mu.RUnlock()

	if len(fileItems) == 0 {
		writeJSON(w, http.StatusNotFound, map[string]string{"error": "no files available"})
		return
	}

	zipName := fmt.Sprintf("小华实施_收发文件_%s.zip", time.Now().Format("20060102_150405"))
	w.Header().Set("Content-Type", "application/zip")
	w.Header().Set("Content-Disposition", formatContentDisposition(zipName))
	w.Header().Set("X-Content-Type-Options", "nosniff")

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
	pin := h.Pin()
	trusted := isLoopbackRemote(r.RemoteAddr) || h.isRequestAuthorized(r)
	text := strings.TrimSpace(r.URL.Query().Get("text"))
	if text == "" {
		ip := detectLocalIPv4()
		if trusted && pin != "" {
			text = fmt.Sprintf("http://%s:%d?pin=%s", ip, h.port, pin)
		} else {
			text = fmt.Sprintf("http://%s:%d", ip, h.port)
		}
	} else if !trusted && len(text) > 128 {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "qr text too long"})
		return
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
	if removed.Kind == "file" && isSafeStoredName(removed.StoredName) {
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
		case <-h.shutdownCh:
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
