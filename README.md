# 工勘 · 实施工具箱 (FieldKit Suite)

面向现场工程实施人员的离线优先工具箱套件，包含：

- **`mobile_flutter/`**：Android + iOS 双端 Flutter 应用（一套代码），内置 4 个同级核心模块：
  1. **拍照归档**：单屏深色取景器、自定义多级树状联动标签、自定义水印/网格、平铺/层级目录归档库、扁平命名或层级目录 `.zip` 导出、标签模板 `.json` 导入导出。
  2. **便签**：极简现场速记（全部 / 待办 / 置顶，支持勾选与置顶）。
  3. **局域网传输**：弱网/无外网环境下与 Windows 终端双向收发文件与文本字段；右上角从本机选文件，左下角联动文件管理选文件。
  4. **文件管理**：按项目归属并支持跨项目与全局文件访问；每个文件自带 Git 式版本线（提交新版本、编辑、删除、切换 `HEAD`、一键局域网发送），支持实时搜索。
- **`windows_lan_hub/`**：Windows 电脑端局域网文件与文本收发工具（Go 纯标准库零依赖，单文件 `.exe`），启动后自动监听局域网端口并打开本地极简操作台，支持拖拽上传、下载、文本双向同步与 UDP 自动发现。
- **`.github/workflows/build-release.yml`**：GitHub Actions 一键自动化构建流水线，推送到 GitHub 后自动编译产出：
  - Android 安装包：`FieldKit-Android-release.apk`
  - iOS 未签名构建包：`FieldKit-iOS-unsigned.ipa`（可用 AltStore / Sideloadly / 自签证书安装，或在 macOS Xcode 中配置团队证书签名）
  - Windows 单文件可执行程序：`FieldKit-LAN-Hub-windows-amd64.exe`

---

## 一、云端自动打包（推荐，无需本地配环境）

1. 在 GitHub 新建一个私有或公开仓库，将本目录全部文件推送上去：
   ```bash
   git init
   git add .
   git commit -m "init fieldkit suite"
   git branch -M main
   git remote add origin <你的仓库地址>
   git push -u origin main
   ```
2. 打开仓库的 **Actions** 页面，运行 **Build FieldKit Release**（或推送 `v*` 标签自动触发）。
3. 构建完成后，在 Workflow Run 底部的 **Artifacts** 中直接下载三端产物：
   - `fieldkit-windows-exe`
   - `fieldkit-android-apk`
   - `fieldkit-ios-unsigned-ipa`

---

## 二、本地构建说明

### 1. Windows 局域网收发工具（Go 1.22+，零外部依赖）

```bash
cd windows_lan_hub
# 运行单元测试与接口联调测试
go test -v ./...

# Windows 本机一键打包单文件 .exe
build_windows.bat

# 或在 Linux / macOS 上交叉编译 Windows .exe
GOOS=windows GOARCH=amd64 go build -ldflags="-s -w" -o FieldKit-LAN-Hub.exe .
```

运行 `FieldKit-LAN-Hub.exe` 后：
- 自动侦测本机局域网 IP（默认端口 `8765`，UDP 发现端口 `8766`）。
- 自动打开浏览器管理界面，也可通过命令行参数自定义：`FieldKit-LAN-Hub.exe -port 8765 -dir ./received_files -name 现场实施终端`。

### 2. Android / iOS 移动端（Flutter 3.24+）

```bash
cd mobile_flutter
flutter create . --platforms=android,ios
flutter pub get
flutter test

# 构建 Android APK
flutter build apk --release
# 产物位置: build/app/outputs/flutter-apk/app-release.apk

# 构建 iOS（需 macOS + Xcode）
flutter build ios --release
```

> 说明：`flutter create . --platforms=android,ios` 会自动补齐原生 Gradle / Xcode 脚手架，同时保留本工程已配置好的 `lib/`、`test/`、`pubspec.yaml`、`AndroidManifest.xml` 与 `Info.plist` 权限项。

---

## 三、局域网通信协议（移动端 ↔ Windows 端）

所有通信均在局域网内完成，无需连接互联网：

| 接口 | 方法 | 说明 |
| --- | --- | --- |
| `/api/info` | `GET` | 返回设备名、局域网 IP、端口与版本号 |
| `/api/items` | `GET` | 获取当前会话全部文件与文本记录 |
| `/api/text` | `POST` | 发送文本字段 JSON：`{"sender":"手机端","text":"..."}` |
| `/api/upload` | `POST` | `multipart/form-data` 上传文件（字段：`file`, `sender`, `project`, `version`） |
| `/api/download/{id}` | `GET` | 下载指定文件 |
| `/api/items/{id}` | `DELETE` | 删除记录及对应文件 |
| `/api/events` | `GET` | SSE 实时推送流（桌面界面即时刷新） |
| UDP `:8766` / `:8767` | 发现 | 手机向各网卡广播 `FIELDKIT_DISCOVER` 至 `:8766`、监听 Windows 端 `:8767` 定时信标，并自动启用网段 TCP/HTTP 探测兜底 |
