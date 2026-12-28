package main

import (
	"crypto/rand"
	"embed"
	"fmt"
	"math/big"
	"sync"
)

//go:embed web/index.html web/icon.png
var webFS embed.FS

const (
	appVersion      = "0.1.4a"
	discoverPort    = 8766
	beaconPort      = 8767
	discoverMagic   = "FIELDKIT_DISCOVER"
	maxUploadSize   = 512 << 20 // 512 MB
	historyFile     = "fieldkit_history.json"
	maxHistoryItems = 500
	tokenHeader     = "X-FieldKit-Token"
)

type TransferItem struct {
	ID         string `json:"id"`
	Kind       string `json:"kind"` // "text" | "file"
	Sender     string `json:"sender"`
	SenderID   string `json:"senderId,omitempty"`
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
	SenderID   string `json:"senderId,omitempty"`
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
	DeviceName   string   `json:"deviceName"`
	IP           string   `json:"ip"`
	IPs          []string `json:"ips,omitempty"`
	Port         int      `json:"port"`
	Version      string   `json:"version"`
	StorageDir   string   `json:"storageDir,omitempty"`
	AuthRequired bool     `json:"authRequired,omitempty"`
	LocalPin     string   `json:"localPin,omitempty"`
}

type HubServer struct {
	mu         sync.RWMutex
	deviceName string
	port       int
	storageDir string
	pin        string
	items      []TransferItem
	sseClients map[chan string]struct{}
	sseMu      sync.Mutex
	shutdownCh chan struct{}
	closeOnce  sync.Once
}

func GenerateRandomPin() string {
	n, err := rand.Int(rand.Reader, big.NewInt(10000))
	if err != nil {
		return "2468"
	}
	return fmt.Sprintf("%04d", n.Int64())
}

func (h *HubServer) SetPin(pin string) {
	h.mu.Lock()
	h.pin = pin
	h.mu.Unlock()
}

func (h *HubServer) Pin() string {
	h.mu.RLock()
	defer h.mu.RUnlock()
	return h.pin
}

func (h *HubServer) Close() {
	h.closeOnce.Do(func() {
		close(h.shutdownCh)
	})
}
