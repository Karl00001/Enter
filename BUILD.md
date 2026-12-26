# 构建 Mac 版

在装有 Apple 命令行开发工具的 Apple 芯片 Mac 上，从仓库根目录运行 `bash src/universal.sh`。产物为 Enter.app，包含 arm64 和 x86_64 两种架构。脚本使用临时签名，未办理 Apple 公证。

用 `bash src/build.sh --test` 构建测试版，需要 Python 3。进入 build 目录后运行 `./Check "$(mktemp -d)/Enter" --test-focus`，测试会打开隔离窗口并在临时目录保存对照图。
