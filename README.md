# Sabeeer

原生 Swift（SwiftUI + AppKit）开发的 macOS 瑞士军刀式效率工具箱，采用插件化模块架构，无需安装完整 Xcode 即可通过 Swift 命令行工具一键编译打包。

## 已内置模块

### 1. 超级右键 (`ModuleSuperRightClick` + `MacSaberFinderSync.appex`)
- **复制路径**（支持多选、可选自动转义空格）
- **新建指定类型文件**（内置 `txt / md / sh / py / json / yaml / docx / xlsx`，支持自定义后缀与模板目录）
- **在终端中打开**（自动检测已安装的 Terminal / iTerm2 / Warp / Ghostty / Kitty / Alacritty / Tabby / WezTerm，支持自定义添加任意 `.app`）
- **隔空投送 (AirDrop)**
- **隐藏 / 显示选中文件** & **切换访达全局显示隐藏文件**
- **剪切 / 粘贴到此处（移动）**
- **直接彻底删除**（跳过废纸篓，可配置二次确认）
- **其他应用打开**（自动检测常用编辑器，支持自定义任意 `.app`）

### 2. 快捷文件小窗 (`ModuleQuickShelf`)
- 默认全局快捷键：**`⌥ + ⌘ + ↑`**（可在设置中自由修改）
- 跟随鼠标位置弹出毛玻璃多级分栏浮窗（Miller Columns），即使在全屏 SSH 工具上也能弹出
- 支持在设置中自由添加、排序、自定义别名常用文件夹
- 支持 **鼠标悬停/点击展开多级目录**、**`Cmd` / `Shift` 多选原生拖拽**到任意目标应用（FinalShell、Termius、iTerm2、Tabby、浏览器等）
- 呼出后直接敲键盘即可 **实时筛选当前列文件**，支持方向键导航与 `Esc` 关闭

## 编译与安装

```zsh
# 1. 仅编译打包到 dist/Sabeeer.app
./scripts/build.sh release

# 2. 编译、安装到 /Applications、注册 Finder 扩展并启动
./scripts/install.sh
```

> 首次启用「超级右键」若未立即在访达右键中出现，可在设置页点击 **「启用扩展」** 与 **「重启 Finder」**，或前往 **系统设置 → 通用 → 登录项与扩展 → Finder 扩展** 勾选 `Sabeeer 超级右键`。

## 如何扩展新模块（瑞士军刀架构）

1. 在 `Sources/` 下新建模块目录（例如 `ModuleClipboard`）并在 `Package.swift` 中添加 target。
2. 实现 `MacSaberCore.ToolModule` 协议（`start()`, `stop()`, `makeSettingsView()`, 可选 `makeMenuBarItems()`）。
3. 在 `Sources/MacSaberApp/AppDelegate.swift` 中调用 `registry.register(YourNewModule())`，设置侧边栏与菜单栏开关将自动装配。
