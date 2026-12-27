package main

import (
	"bufio"
	"context"
	"errors"
	"flag"
	"fmt"
	"net/http"
	"os"
	"os/signal"
	"runtime"
	"strings"
	"syscall"
	"time"
)

func pauseBeforeExitOnWindows() {
	if runtime.GOOS == "windows" {
		fmt.Print("按回车键退出...")
		_, _ = bufio.NewReader(os.Stdin).ReadString('\n')
	}
}

func resolvePinFlag(raw string) string {
	trimmed := strings.TrimSpace(raw)
	switch strings.ToLower(trimmed) {
	case "", "none", "off", "disable", "disabled":
		return ""
	case "auto":
		return GenerateRandomPin()
	default:
		return trimmed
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
	pinFlag := flag.String("pin", "auto", "LAN pairing PIN ('auto' for random 4-digit, 'none' to disable, or custom)")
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

	activePin := resolvePinFlag(*pinFlag)
	hub.SetPin(activePin)

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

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
	if activePin != "" {
		fmt.Printf("  配对码 (PIN): %s  (使用 -pin none 可关闭鉴权)\n", activePin)
	} else {
		fmt.Println("  配对码 (PIN): 已关闭（开放模式）")
	}
	if len(candidateIPs) > 1 {
		for _, extraIP := range candidateIPs[1:] {
			fmt.Printf("  备选地址: http://%s:%d\n", extraIP, actualPort)
		}
	}
	fmt.Printf("  局域网发现: UDP :%d (探测) / :%d (广播信标)\n", discoverPort, beaconPort)
	fmt.Printf("  保存目录: %s\n", hub.storageDir)
	fmt.Println("  提示: 若手机无法扫描或连接，请在 Windows 防火墙允许本程序访问专用/公用网络")
	fmt.Println("========================================")

	srv := &http.Server{
		Handler:           hub.Routes(),
		ReadHeaderTimeout: 15 * time.Second,
		IdleTimeout:       120 * time.Second,
	}

	if !*noBrowser {
		go func() {
			time.Sleep(350 * time.Millisecond)
			openBrowser(localURL)
		}()
	}

	serveErr := make(chan error, 1)
	go func() {
		serveErr <- srv.Serve(ln)
	}()

	select {
	case <-ctx.Done():
		fmt.Println("\n正在关闭小华实施局域网终端...")
		hub.Close()
		shutdownCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		_ = srv.Shutdown(shutdownCtx)
	case err := <-serveErr:
		if err != nil && !errors.Is(err, http.ErrServerClosed) {
			hub.Close()
			fmt.Printf("[错误] 服务异常退出: %v\n", err)
			pauseBeforeExitOnWindows()
			os.Exit(1)
		}
	}
}
