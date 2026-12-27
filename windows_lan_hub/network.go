package main

import (
	"context"
	"encoding/json"
	"fmt"
	"log"
	"net"
	"net/http"
	"os/exec"
	"runtime"
	"sort"
	"strings"
	"time"
)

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
					DeviceName:   h.deviceName,
					IP:           ip,
					IPs:          ips,
					Port:         h.port,
					Version:      appVersion,
					AuthRequired: h.Pin() != "",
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
	authReq := h.Pin() != ""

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
			DeviceName:   h.deviceName,
			IP:           nic.IP.String(),
			IPs:          ips,
			Port:         h.port,
			Version:      appVersion,
			AuthRequired: authReq,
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
