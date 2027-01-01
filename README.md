# Redbox · 红框截图

在截图上圈出你想问的地方，按回车选对话。也可以直接复制图片或保存成 PNG。

**[下载 Mac 安装包（DMG）](https://github.com/Wlj2002/Redbox/releases/download/v1.0.0/Redbox-1.0.0-macOS-universal.dmg)**　·　[下载免安装离线版（HTML）](https://github.com/Wlj2002/Redbox/releases/download/v1.0.0/Redbox-Offline.html)　·　[全部下载与版本说明](https://github.com/Wlj2002/Redbox/releases/tag/v1.0.0)

**macOS 14 或更高版本**，支持 Apple 芯片和 Intel。独立运行，无需安装 Hammerspoon、Karabiner 或命令行工具。

## 画出第一个红框

1. 双击 DMG，把 **Redbox** 拖到「应用程序」，从那里打开。点「用示例试一试」即可体验，无需授权。
2. 点「选择窗口」，或打开、粘贴一张图片。拖动画框，也可以悬停后点选自动识别的区域，滚轮切换范围。拖动边角调整大小，按住 Option 暂停吸附。
3. 按 **⌘C** 复制、**⌘S** 保存，或按 **回车** 搜索 Codex、ChatGPT 和 Claude Code 对话。选中后核对目标，再按 **⌘V** 粘贴。Redbox 不会替你发送消息。

<img src="https://raw.githubusercontent.com/Wlj2002/Redbox/v1.0.0/docs/Redbox.png" width="440" alt="Redbox 启动窗口，含示例、选择窗口、打开图片、粘贴图片和三个可选开关">

## 首次打开

此版本使用临时签名，尚未通过 Apple 公证。如果 macOS 提示无法验证开发者，请核对下载来源和[文件校验值](https://github.com/Wlj2002/Redbox/releases/download/v1.0.0/SHA256SUMS.txt)，确认可信且完整后参阅 [Apple 首次打开说明](https://support.apple.com/zh-cn/102445)。如提示恶意软件或文件已损坏，请停止安装。

只想标注图片？下载 **Redbox-Offline.html**，用浏览器打开，拖入图片即可画框、裁剪和导出 PNG。离线版不含系统快捷键、对话选择、OCR 和眼动辅助。

## 可选功能与隐私

- 关闭主窗口后，点菜单栏的虚线框图标即可重新打开。直接截取当前窗口或整屏需要屏幕录制权限。
- **双 Option + 空格** 默认关闭。开启后需要辅助功能权限。如果与输入法冲突，直接用菜单栏即可。
- **对话选择** 读取本机兼容桌面客户端当前账号的会话目录。客户端版本、登录状态和权限会影响结果。图片会复制到系统剪贴板，可手动粘贴到任何应用。自动粘贴默认关闭，开启后需要辅助功能权限，并会先检查目标对话和输入框。
- **眼动辅助** 是实验功能，默认关闭。需要内建屏幕和内置摄像头。主动开启并校准后，看向目标，按 Tab 切换候选，按 G 确认。收起面板不会关闭摄像头，请从菜单栏停止眼动或退出 Redbox。
- 标注、文字识别和眼动计算在本机完成。Redbox 不上传画面，也不保存摄像头视频。粘贴后，图片由目标应用处理。

## 从源码构建

在 Mac 上安装 Xcode 命令行工具和 Python 3。测试还需要 Node.js。在仓库根目录运行以下命令。

```sh
Tools/build-standalone.sh
Tools/disk-image.sh
REDBOX_UI_TESTS=1 Tools/test-standalone.sh
```

生成的通用 ZIP、DMG、离线 HTML 和校验文件在 `.build/standalone/`。默认使用临时签名。分发构建可设置 `REDBOX_SIGNING_IDENTITY` 和 `REDBOX_NOTARY_PROFILE`，分别指定 Developer ID Application 身份和已配置的公证钥匙串配置名称。

独立应用代码在 `Standalone/`，复用 `plugin/` 中的编辑器与 `Sources/` 中的眼动模块。只需生成浏览器版时，运行 `python3 Tools/portable.py Redbox-Offline.html`。旧的插件实验版说明保存在 [GazePrototype.md](docs/GazePrototype.md)。
