package main

import (
	"bytes"
	"encoding/json"
	"io"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"testing"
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
	if info.DeviceName != "测试终端-PC" || info.Port != 8765 {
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
