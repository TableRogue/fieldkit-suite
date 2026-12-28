# 小华实施 (FieldKit Suite)

面向现场工程实施人员的**离线优先**工具箱套件，采用**暖米素描本（彩铅手绘风）**视觉体系、公司 HS 徽标图标与统一**双框交错**加载动效，涵盖 Android 移动端与 Windows 电脑端局域网协同。

> 当前版本：`v0.1.4a`（Android `0.1.4a` / `versionCode 15` · Windows LAN Hub `0.1.4a`）

---

## 一、核心组成与功能

### 1. Android 移动端（`mobile_flutter/` · 小华实施）

内置 4 个同级现场实施核心模块与统一设置中心，首页支持多项目隔离切换与拖拽排序；采用**原子文件持久化（`fieldkit_state.json`）+ 串行防抖写队列**（自动兼容迁移旧版 `SharedPreferences`）：

1. **拍照归档（彩铅绿 `#4E8C6F`）**
   - **实拍取景器**：暖深炭灰单屏取景，支持画幅裁切（全屏 / 4:3 / 16:9 / 1:1）、点击对焦、双指缩放与一键复原、闪光灯/常亮补光、九宫格参考线、前后镜头切换、点击左下水印快速切项目，以及实拍自动烧录中文信息水印（标签、项目、时间、自定义附注）。
   - **无损原图与并发限流**：开启水印时自动保留无水印原图副本，**拍后修改标签自动从原图重绘水印**；后台图片处理走有限并发队列（最多 2 路），缩略图使用 `cacheWidth` 限制解码分辨率，有效避免大批量拍照 OOM。
   - **树状多级标签**：每个项目独立隔离标签模板，支持任意层级、跨分支通用/树状归属模式、批量逗号新增、长按重命名不丢子树，以及 `.json` 模板导入导出。
   - **归档浏览与流式导出**：支持**列表 / 网格 / 目录**三种视图（均支持长按多选批量导出与删除）、标签与日期搜索、从相册导入（保留原始扩展名）；导出使用后台 Isolate **流式 `ZipFileEncoder`（图片 `STORE` 无重压）**，内存占用恒定，支持系统分享、局域网直发电脑或一键存入文件管理。
2. **便签（彩铅橙 `#D97E3A`）**
   - 极简现场速记与待办清单，支持标题/内容/项目实时搜索与筛选（全部 / 待办 / 未完成 / 置顶 / 仅当前项目）。
   - 支持点击卡片直接编辑、置顶、删除二次确认与撤销、一键复制，以及通过局域网（携带设备 `senderId` 与 PIN 配对码）直接发送至电脑端。
3. **局域网传输（彩铅蓝 `#3B6EA5`）**
   - 无外网 / 弱网现场下与 Windows 终端双向收发多选文件与多行配置文本（支持上传/下载进度提示、下载直存文件管理、**原生 `FileProvider` `ACTION_VIEW` 直接打开**并支持无查看器自动回退系统分享、删除远程记录）。
   - **离线扫码直连与 PIN 配对**：内置纯 Dart（`zxing2`，零 GMS 依赖）离线二维码扫码页，扫码自动解析 `http://<ip>:<port>?pin=<pin>` 完成配对；支持 **SSE 实时同步**、**Android 原生 `WifiManager.MulticastLock`** 提升广播发现率、**UDP 探测（`:8766`）+ 定时广播信标（`:8767`）+ 网段 HTTP 探测兜底**，下载流带 30s 分块空闲超时。
4. **文件管理（彩铅红 `#C45B56`）**
   - 按项目与跨项目全局分组管理，异步缓存实体文件存在状态，导入文件自动复制至应用持久目录。
   - 每个文件自带 Git 式多版本时间轴：支持提交新版本、重命名/迁移项目、切换 `HEAD`、编辑版本备注、原生**打开** / **分享**拆分按钮与一键局域网发送。
5. **设置与完整备份**
   - 支持自定义本机设备名、局域网默认端口、JPEG 压缩画质（75% / 85% / 95%）、水印日期与自定义附注、本地存储占用统计（含原图缓存）、一键清理临时导出包与水印原图缓存。
   - 清晰区分：**完整数据备份 / 恢复（`.zip`，含照片、原图、托管文件及全部配置，自动防 Zip Slip 并重映射路径）** 与 **轻量配置备份 / 恢复（`.json`，不含实体文件）**。

### 2. Windows 局域网收发终端（`windows_lan_hub/`）

- 使用 Go 纯标准库构建，**零外部依赖单文件 `.exe`**，代码已模块化拆分（`types.go` / `storage.go` / `auth.go` / `handlers.go` / `network.go` / `qr.go` / `main.go`）。
- **安全加固**：移除通配 `CORS *`，加入 `Origin` 同源 CSRF 校验与本机回环限制；默认启动自动生成 **4 位随机配对码（PIN）**（可通过 `-pin none` 关闭或自定义），`localPin` 仅对本机回环可见；上传文件名过滤控制字符、尾部点号及 Windows 保留设备名，历史加载校验路径穿越。
- **流式上传与优雅退出**：上传改用 `r.MultipartReader()` 直写磁盘，彻底杜绝大文件泄漏 `%TEMP%` 临时文件；支持 `Ctrl+C` / `SIGTERM` 优雅关停并唤醒全部 SSE 连接；离线纯本地二维码升级支持 **ISO/IEC 18004 Version 5-L** 与 Rule 3 掩码惩罚。
- 内嵌暖米素描本彩铅风 Web 操作台，支持配对码解锁弹窗、真实终端设备名与持久 `senderId` 归属标识、多文件拖拽上传进度、多行文本收发、SSE 实时刷新、历史记录含月日时间戳持久化与一键打包下载 `.zip`。

---

## 二、设计风格与动效规范

- **界面风格（暖米素描本）**：暖米色横线素描纸底（`#FAF6EE`）、暖象牙卡片（`#FFFDF8`）、炭灰手绘描边（`#3F3932`）与暖偏移阴影，配合四大模块彩铅主题色，在强光户外与室内机房均具备清晰层次与高对比度。
- **加载动效（双框交错）**：Android 端自定义 `NestedSquareLoader` 与 Windows Web 端内嵌 SVG 动效保持一致，在所有异步节点提供流畅反馈。
- **应用图标**：采用公司 HS 图形徽标暖米彩铅重绘版，完整适配 Android 自适应图标（Adaptive Icon）与 Windows Web 终端角标 / Favicon。

---

## 三、云端自动打包与发布（推荐）

仓库已固化 Android Gradle 脚手架与 `pubspec.lock`，[`.github/workflows/build-release.yml`](.github/workflows/build-release.yml) 流水线包含完整静态检查与竞态测试门禁：

1. **Windows LAN Hub**：`go vet ./...` → `go test -v -race ./...` → 交叉编译单文件 `FieldKit-LAN-Hub-windows-amd64.exe`。
2. **Android App**：`flutter pub get` → `flutter analyze --no-fatal-infos` → `flutter test` → 原生环境变量签名构建 `FieldKit-Android-release.apk` → `apksigner` 校验正式签名 `CN=FieldKit Suite`（保留固定包名 `com.fieldkit.toolbox.fieldkit_toolbox` 可直接覆盖升级）。
3. 推送 `v*` 标签（如 `git tag v0.1.4a && git push origin v0.1.4a`）时自动发布 GitHub Release。

---

## 四、本地构建与测试

### 1. Windows 局域网收发终端（Go 1.22+，零外部依赖）

```bash
cd windows_lan_hub
# 静态检查、单元测试与竞态检查
go vet ./...
go test -v -race ./...

# Windows 本机一键打包单文件 .exe
build_windows.bat

# 或在 Linux / macOS 上交叉编译 Windows .exe
GOOS=windows GOARCH=amd64 CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o FieldKit-LAN-Hub-windows-amd64.exe .
```

常用启动参数：
```bash
# 默认自动生成 4 位随机配对码
FieldKit-LAN-Hub-windows-amd64.exe -port 8765 -dir ./received_files -name 小华实施终端

# 指定固定配对码或关闭配对码鉴权
FieldKit-LAN-Hub-windows-amd64.exe -pin 4829
FieldKit-LAN-Hub-windows-amd64.exe -pin none
```

### 2. Android 移动端（Flutter 3.24+ / 推荐 3.50+）

仓库已完整提交 Android Gradle 脚手架与 `pubspec.lock`，无需再手动执行 `flutter create`：

```bash
cd mobile_flutter
flutter pub get
flutter analyze
flutter test

# 构建 Android Release APK（未配置 release-keystore.jks 时回退 debug 签名便于本地测试）
flutter build apk --release
```

---

## 五、局域网通信协议（移动端 ↔ Windows 端）

除 `/api/info` 与 `/api/qr` 外，开启配对码后所有 `/api/*` 接口需在 Header 携带 `X-FieldKit-Token: <PIN>` 或在查询参数附带 `?pin=<PIN>`：

| 接口 | 方法 | 鉴权 | 说明 |
| --- | --- | :---: | --- |
| `/`、`/icon.png` | `GET` | 否 | Web 操作台静态资源与公司徽标 |
| `/api/info` | `GET` | 否 | 返回设备名、候选 IP、端口、版本与 `authRequired`（`localPin` 仅本机回环返回） |
| `/api/qr` | `GET` | 否 | 纯本地生成 SVG 二维码（V1–V5-L；本机/已鉴权请求默认附带 `?pin=`） |
| `/api/items` | `GET` / `DELETE` | PIN | 获取最近 500 条传输记录 / 清空全部记录与磁盘文件 |
| `/api/text` | `POST` | PIN | 发送文本 JSON：`{"sender":"...","senderId":"...","text":"..."}` |
| `/api/upload` | `POST` | PIN | 流式 `multipart/form-data` 上传文件（字段：`file`, `sender`, `senderId`, `project`, `version`，上限 512 MB） |
| `/api/download/{id}` | `GET` | PIN | 下载指定文件（安全 `Content-Disposition`） |
| `/api/download-all` | `GET` | PIN | 打包下载全部文件为 `.zip` |
| `/api/items/{id}` | `DELETE` | PIN | 删除单条记录及对应磁盘文件 |
| `/api/open-dir` | `POST` | PIN + 本机 | 仅限本机回环调用，在文件管理器中打开接收目录 |
| `/api/events` | `GET` | PIN | SSE 实时推送流 |
| UDP `:8766` / `:8767` | 发现 | — | 广播 `FIELDKIT_DISCOVER` 至 `:8766`、监听 `:8767` 信标，配合网段 HTTP 探测兜底 |
