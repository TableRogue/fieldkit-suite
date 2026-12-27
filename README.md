# 小华实施 (FieldKit Suite)

面向现场工程实施人员的**离线优先**工具箱套件，采用**暖米素描本（彩铅手绘风）**视觉体系、公司 HS 徽标图标与统一**双框交错**加载动效，涵盖 Android 移动端与 Windows 电脑端局域网协同。

> 当前版本：`v0.1.4`（Android `0.1.4+14` / Windows LAN Hub `0.1.4`）

> **未来愿景预览分支 (`feat/future-vision` · `v2.0-vision`)**：本分支新增「图纸点位与 42U 机柜」、「验收清单与手写签收报告工坊」、「离线弱电与网络工具箱（TCP 探测 / CIDR / PoE / CLI）」、「项目作战台」、「小华离线助理 & 2027 未来实验室」、「照片彩铅标注」以及 Windows 端「4 页签指挥中心」。详见 [FUTURE_VISION.md](FUTURE_VISION.md)。

---

## 一、核心组成与功能

### 1. Android 移动端（`mobile_flutter/` · 小华实施）

内置 4 个同级现场实施核心模块与统一设置中心，首页支持多项目隔离切换与拖拽排序：

1. **拍照归档（彩铅绿 `#4E8C6F`）**
   - **实拍取景器**：暖深炭灰单屏取景，支持画幅裁切（全屏 / 4:3 / 16:9 / 1:1）、点击对焦、双指缩放与一键复原、闪光灯/常亮补光、九宫格参考线、前后镜头切换，以及实拍自动烧录中文信息水印（标签、项目、时间、自定义附注）。
   - **树状多级标签**：每个项目独立隔离标签模板，支持任意层级、跨分支通用/树状归属模式、批量逗号新增、长按重命名不丢子树，以及 `.json` 模板导入导出。
   - **归档浏览与导出**：支持**列表 / 网格 / 目录**三种视图、标签与日期搜索、从相册导入、拍后改标签、批量多选导出或删除；后台 Isolate 打包扁平命名或层级目录 `.zip`，支持系统分享、局域网直发电脑或一键存入文件管理。
2. **便签（彩铅橙 `#D97E3A`）**
   - 极简现场速记与待办清单，支持标题/内容/项目实时搜索与筛选（全部 / 待办 / 未完成 / 置顶 / 仅当前项目）。
   - 支持点击卡片直接编辑、置顶、删除二次确认与撤销、一键复制，以及通过局域网直接发送至电脑端。
3. **局域网传输（彩铅蓝 `#3B6EA5`）**
   - 无外网 / 弱网现场下与 Windows 终端双向收发多选文件与多行配置文本（支持上传/下载进度提示、下载直存文件管理与打开分享、删除远程记录）。
   - 支持 **SSE 实时同步**、**UDP 探测（`:8766`）+ 定时广播信标（`:8767`）+ 网段 HTTP 探测兜底**，并支持手动 IP / 一键粘贴地址直连。
4. **文件管理（彩铅红 `#C45B56`）**
   - 按项目与跨项目全局分组管理，导入文件自动复制至应用持久目录，避免系统缓存清理导致实体丢失。
   - 每个文件自带 Git 式多版本时间轴：支持提交新版本、重命名/迁移项目、切换 `HEAD`、编辑版本备注、打开/分享与一键局域网发送。
5. **设置与备份**
   - 支持自定义本机设备名、局域网默认端口、JPEG 压缩画质（75% / 85% / 95%）、水印日期与自定义附注、本地存储占用统计、一键清理临时导出包，以及全量配置 `.json` 备份与恢复。

### 2. Windows 局域网收发终端（`windows_lan_hub/`）

- 使用 Go 纯标准库构建，**零外部依赖单文件 `.exe`**。
- 内嵌暖米素描本彩铅风 Web 操作台与公司徽标，启动后自动侦测物理局域网网卡（自动过滤虚拟网卡/代理网段）、支持端口占用自动顺延，并自动打开浏览器控制台。
- 支持多文件拖拽上传（含实时上传进度）、多行文本收发、SSE 实时刷新、单条删除/清空全部（二次确认）、一键打包下载全部 `.zip`、**离线纯本地生成的直连二维码 SVG**、历史记录磁盘持久化与一键打开保存目录。

---

## 二、设计风格与动效规范

- **界面风格（暖米素描本）**：暖米色横线素描纸底（`#FAF6EE`）、暖象牙卡片（`#FFFDF8`）、炭灰手绘描边（`#3F3932`）与暖偏移阴影，配合四大模块彩铅主题色，在强光户外与室内机房均具备清晰层次与高对比度。
- **加载动效（双框交错）**：Android 端自定义 `NestedSquareLoader` 与 Windows Web 端内嵌 SVG 动效保持一致，在应用启动、摄像头初始化、相册/文件导入、ZIP 打包、局域网扫描/探测/刷新/收发/删除及备份统计等所有异步节点提供流畅反馈。
- **应用图标**：采用公司 HS 图形徽标暖米彩铅重绘版，完整适配 Android 自适应图标（Adaptive Icon）与 Windows Web 终端角标 / Favicon。

---

## 三、云端自动打包与发布（推荐）

仓库已配置 [`.github/workflows/build-release.yml`](.github/workflows/build-release.yml) 自动化流水线：

1. 推送代码到 `main` 分支，或在 **Actions** 页面手动触发 **Build FieldKit Release**，即可自动运行双端单元测试并构建产物：
   - Android 正式签名安装包：`FieldKit-Android-release.apk`（工作流产物 `fieldkit-android-apk`，保留固定包名 `com.fieldkit.toolbox` 与持久正式签名，可直接覆盖升级安装）
   - Windows 单文件可执行程序：`FieldKit-LAN-Hub-windows-amd64.exe`（工作流产物 `fieldkit-windows-exe`）
2. 推送 `v*` 标签（如 `git tag v0.1.4 && git push origin v0.1.4`）时，流水线在测试与构建完成后会自动创建/更新对应的 **GitHub Release** 并上传双端安装包。

---

## 四、本地构建与测试

### 1. Windows 局域网收发终端（Go 1.22+，零外部依赖）

```bash
cd windows_lan_hub
# 运行单元测试、竞态检查与静态检查
go test -v -race ./...
go vet ./...

# Windows 本机一键打包单文件 .exe
build_windows.bat

# 或在 Linux / macOS 上交叉编译 Windows .exe
GOOS=windows GOARCH=amd64 CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o FieldKit-LAN-Hub-windows-amd64.exe .
```

运行 `FieldKit-LAN-Hub-windows-amd64.exe` 后：
- 自动侦测本机局域网 IP（默认端口 `8765`，被占用时自动顺延；UDP 发现端口 `8766` / 广播信标 `8767`）。
- 自动打开浏览器管理台，也可通过命令行自定义参数：
  ```bash
  FieldKit-LAN-Hub-windows-amd64.exe -port 8765 -dir ./received_files -name 小华实施终端
  ```

### 2. Android 移动端（Flutter 3.24+ / 推荐 3.50+）

```bash
cd mobile_flutter

# 首次补齐原生 Android Gradle 脚手架时，先保留自定义清单与公司图标资源
cp android/app/src/main/AndroidManifest.xml /tmp/AndroidManifest.xml
cp -r android/app/src/main/res /tmp/custom_android_res
flutter create . --platforms=android --org com.fieldkit.toolbox --project-name fieldkit_toolbox
cp /tmp/AndroidManifest.xml android/app/src/main/AndroidManifest.xml
cp -rf /tmp/custom_android_res/* android/app/src/main/res/

# 获取依赖并运行静态分析与完整测试
flutter pub get
flutter analyze --no-fatal-infos
flutter test

# 构建 Android Release APK
flutter build apk --release
# 产物位置: build/app/outputs/flutter-apk/app-release.apk
```

---

## 五、局域网通信协议（移动端 ↔ Windows 端）

所有通信均在局域网内完成，无需连接互联网：

| 接口 | 方法 | 说明 |
| --- | --- | --- |
| `/` | `GET` | 暖米素描本风格 Web 局域网收发操作台 |
| `/icon.png` | `GET` | 嵌入的公司徽标 PNG 资源 |
| `/api/info` | `GET` | 返回设备名、优选局域网 IP、候选网卡 IP 列表、端口、版本号与保存目录 |
| `/api/items` | `GET` / `DELETE` | 获取当前会话全部文件与文本记录 / 清空全部记录与磁盘文件 |
| `/api/text` | `POST` | 发送文本字段 JSON：`{"sender":"小华手机端","text":"..."}` |
| `/api/upload` | `POST` | `multipart/form-data` 上传文件（字段：`file`, `sender`, `project`, `version`，上限 512 MB） |
| `/api/download/{id}` | `GET` | 下载指定文件 |
| `/api/download-all` | `GET` | 将当前全部文件打包为 `小华实施_收发文件_<时间戳>.zip` 下载 |
| `/api/items/{id}` | `DELETE` | 删除单条记录及对应磁盘文件 |
| `/api/qr` | `GET` | 纯本地生成局域网连接二维码 SVG |
| `/api/open-dir` | `POST` | 仅限本机回环调用，在文件管理器中打开接收目录 |
| `/api/events` | `GET` | SSE 实时推送流（桌面端与手机端即时刷新） |
| UDP `:8766` / `:8767` | 发现 | 手机向各网卡广播 `FIELDKIT_DISCOVER` 至 `:8766`、监听 Windows 端 `:8767` 定时信标，并自动启用网段 HTTP 探测兜底 |
