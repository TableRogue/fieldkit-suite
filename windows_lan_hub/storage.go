package main

import (
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"time"
)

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
		sseClients: make(map[chan string]struct{}),
		shutdownCh: make(chan struct{}),
	}
	hub.loadHistory()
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
			if !isSafeStoredName(s.StoredName) {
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
			SenderID:   s.SenderID,
			Text:       s.Text,
			FileName:   s.FileName,
			StoredName: s.StoredName,
			Size:       s.Size,
			SizeText:   s.SizeText,
			Project:    s.Project,
			Version:    s.Version,
			CreatedAt:  s.CreatedAt,
		})
		if len(loaded) >= maxHistoryItems {
			break
		}
	}
	h.items = loaded
}

func (h *HubServer) appendItemLocked(item TransferItem) {
	h.items = append([]TransferItem{item}, h.items...)
	if len(h.items) > maxHistoryItems {
		h.items = h.items[:maxHistoryItems]
	}
}

func (h *HubServer) saveHistoryLocked() {
	persisted := make([]persistedTransferItem, len(h.items))
	for i, it := range h.items {
		persisted[i] = persistedTransferItem{
			ID:         it.ID,
			Kind:       it.Kind,
			Sender:     it.Sender,
			SenderID:   it.SenderID,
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

func formatItemTime(t time.Time) string {
	return t.Format("01-02 15:04:05")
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

func isWindowsReservedName(name string) bool {
	stem := name
	if dot := strings.IndexByte(stem, '.'); dot >= 0 {
		stem = stem[:dot]
	}
	upper := strings.ToUpper(strings.TrimSpace(stem))
	switch upper {
	case "CON", "PRN", "AUX", "NUL",
		"COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
		"LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9":
		return true
	}
	return false
}

func sanitizeFileName(name string) string {
	normalized := strings.ReplaceAll(name, "\\", "/")
	base := filepath.Base(normalized)

	var b strings.Builder
	b.Grow(len(base))
	for _, r := range base {
		if r < 0x20 || r == 0x7f {
			continue
		}
		switch r {
		case '/', '\\', ':', '*', '?', '"', '<', '>', '|', ';':
			b.WriteByte('_')
		default:
			b.WriteRune(r)
		}
	}

	cleaned := strings.TrimSpace(b.String())
	cleaned = strings.TrimRight(cleaned, ". ")
	cleaned = strings.TrimSpace(cleaned)
	if cleaned == "" || cleaned == "." || cleaned == ".." {
		return "unnamed_file"
	}
	if isWindowsReservedName(cleaned) {
		cleaned = "_" + cleaned
	}
	return cleaned
}

func isSafeStoredName(name string) bool {
	if name == "" || name == "." || name == ".." {
		return false
	}
	if strings.Contains(name, "/") || strings.Contains(name, "\\") {
		return false
	}
	if strings.ContainsRune(name, '\x00') {
		return false
	}
	return filepath.Base(name) == name
}

func formatContentDisposition(fileName string) string {
	var asciiFallback strings.Builder
	asciiFallback.Grow(len(fileName))
	for _, r := range fileName {
		if r < 0x20 || r > 0x7e || r == '"' || r == '\\' || r == ';' {
			asciiFallback.WriteByte('_')
		} else {
			asciiFallback.WriteRune(r)
		}
	}
	fallback := asciiFallback.String()
	if strings.Trim(fallback, " _.") == "" {
		fallback = "download"
	}
	encoded := url.PathEscape(fileName)
	return fmt.Sprintf(`attachment; filename="%s"; filename*=UTF-8''%s`, fallback, encoded)
}
