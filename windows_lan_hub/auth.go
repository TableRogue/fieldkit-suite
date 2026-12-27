package main

import (
	"crypto/subtle"
	"net"
	"net/http"
	"net/url"
	"strings"
)

func isLoopbackRemote(remoteAddr string) bool {
	host, _, err := net.SplitHostPort(remoteAddr)
	if err != nil {
		host = remoteAddr
	}
	ip := net.ParseIP(strings.Trim(host, "[]"))
	return ip != nil && ip.IsLoopback()
}

func splitHostPortSafe(hostPort string) (host, port string) {
	h, p, err := net.SplitHostPort(hostPort)
	if err != nil {
		return strings.Trim(hostPort, "[]"), ""
	}
	return strings.Trim(h, "[]"), p
}

func isLoopbackHostName(host string) bool {
	lower := strings.ToLower(strings.TrimSpace(host))
	if lower == "localhost" {
		return true
	}
	ip := net.ParseIP(lower)
	return ip != nil && ip.IsLoopback()
}

func isSameOriginHost(originHost, requestHost string) bool {
	if strings.EqualFold(strings.TrimSpace(originHost), strings.TrimSpace(requestHost)) {
		return true
	}
	oh, op := splitHostPortSafe(originHost)
	rh, rp := splitHostPortSafe(requestHost)
	if op != rp {
		return false
	}
	return isLoopbackHostName(oh) && isLoopbackHostName(rh)
}

func extractRequestToken(r *http.Request) string {
	if tok := strings.TrimSpace(r.Header.Get(tokenHeader)); tok != "" {
		return tok
	}
	return strings.TrimSpace(r.URL.Query().Get("pin"))
}

func (h *HubServer) isRequestAuthorized(r *http.Request) bool {
	pin := h.Pin()
	if pin == "" {
		return true
	}
	token := extractRequestToken(r)
	if token == "" {
		return false
	}
	return subtle.ConstantTimeCompare([]byte(token), []byte(pin)) == 1
}

func (h *HubServer) withSecurity(requireAuth bool, loopbackOnly bool, next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if origin := strings.TrimSpace(r.Header.Get("Origin")); origin != "" {
			if strings.EqualFold(origin, "null") {
				writeJSON(w, http.StatusForbidden, map[string]string{"error": "禁止跨站请求"})
				return
			}
			u, err := url.Parse(origin)
			if err != nil || u.Host == "" || !isSameOriginHost(u.Host, r.Host) {
				writeJSON(w, http.StatusForbidden, map[string]string{"error": "禁止跨站请求"})
				return
			}
		}

		if loopbackOnly && !isLoopbackRemote(r.RemoteAddr) {
			writeJSON(w, http.StatusForbidden, map[string]string{"error": "仅允许本机操作打开目录"})
			return
		}

		if requireAuth && !h.isRequestAuthorized(r) {
			writeJSON(w, http.StatusUnauthorized, map[string]any{
				"error":        "需要局域网配对码",
				"authRequired": true,
			})
			return
		}

		next(w, r)
	}
}
