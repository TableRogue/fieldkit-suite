@echo off
chcp 65001 >nul
echo [FieldKit] 正在运行单元测试...
go test -v ./...
if errorlevel 1 (
  echo [错误] 测试未通过，已终止打包。
  pause
  exit /b 1
)
echo [FieldKit] 正在编译 Windows 单文件可执行程序...
set GOOS=windows
set GOARCH=amd64
set CGO_ENABLED=0
go build -trimpath -ldflags="-s -w" -o FieldKit-LAN-Hub.exe .
if errorlevel 1 (
  echo [错误] 编译失败，请确认已安装 Go 1.22+。
  pause
  exit /b 1
)
echo [完成] 已生成 FieldKit-LAN-Hub.exe
pause
