# Sabeeer

原生 Swift（SwiftUI + AppKit）打造的 macOS 瑞士军刀式效率工具箱。采用零第三方依赖的模块化插件架构，无需安装完整 Xcode，通过 Swift 命令行工具即可一键编译打包为原生 `.app` 应用（含 Finder 扩展与电池特权 Helper）。

> 系统要求：**macOS 13.0 (Ventura) 及以上** · 支持 Apple Silicon 与 Intel · Swift 5.10+

## 功能总览

| 模块 | 目录 | 默认快捷键 | 核心能力 |
| :--- | :--- | :---: | :--- |
| **超级右键** | `ModuleSuperRightClick` | 访达右键菜单 | 新建文件、终端打开、复制路径、剪切移动、彻底删除、其他应用打开、AirDrop、显隐文件 |
| **快捷文件小窗** | `ModuleQuickShelf` | `⌥⌘↑` | 跟随鼠标弹出多级分栏浮窗、多工作区、实时键入筛选、原生多选拖拽 |
| **粘贴板历史** | `ModuleClipboard` | `⇧⌘V` | Paste 风格贴边卡片 / 鼠标浮动长条、收藏夹、纯文本粘贴、图片预览与 OCR |
| **菜单栏收纳** | `ModuleMenuBar` | 可自定义 | 常显 / 隐藏 / 永久隐藏三区拖拽管理、本行展开与下方面板、悬停展开 |
| **截图与录屏** | `ModuleScreenshot` | `⌃⌘A` | 窗口自动吸附、丰富批注、贴图 Pin、滚动长截图、OCR、MP4/MOV/GIF 录屏与历史记录 |
| **充电限制与电量** | `ModuleBattery` | 菜单栏图标 | 充电上下限（航行模式）、高温保护、休眠/超限策略、MagSafe 指示灯与菜单栏电量显示 |
| **经典启动台** | `ModuleLaunchpad` | `⌘↩` / 四指捏合 | 复刻经典启动台、文件夹分组、多场景、导入旧版布局、可自由拖动与自定义点击 App 的毛玻璃小组件 |
| **菜单栏日历** | `ModuleMenuBarCalendar` | `⌥⌘C`（可清除） | 菜单栏日期与月历弹窗、当月轮廓 / 周数列 / 事件圆点、EventKit 日程与提醒事项、新建事件 |

---

## 模块详解

### 1. 超级右键 (`ModuleSuperRightClick` + `MacSaberFinderSync.appex`)
- **新建指定类型文件**：内置 `txt / md / sh / py / json / yaml / docx / xlsx`，支持自定义后缀与模板内容
- **在终端中打开**：自动检测 Terminal / iTerm2 / Warp / Ghostty / Kitty / Alacritty / Tabby / WezTerm，支持添加任意终端 App
- **复制路径**：支持多选文件与自动转义空格
- **其他应用打开**：自动检测 VS Code / Cursor / Sublime Text / Zed / Xcode 等常用编辑器，可自由增删任意 `.app`
- **文件增强操作**：剪切 / 粘贴移动、隔空投送 (AirDrop)、隐藏/显示选中文件、切换访达全局隐藏文件、跳过废纸篓直接彻底删除（支持二次确认）
- 支持自定义右键菜单项显示开关与排列顺序

### 2. 快捷文件小窗 (`ModuleQuickShelf`)
- 默认快捷键 `⌥⌘↑`，在当前鼠标位置弹出毛玻璃多级分栏浮窗（Miller Columns），兼容全屏终端/应用
- **多工作区管理**：支持自定义多个工作区（支持自定义文件夹列表或单根目录子文件夹模式）、自定义别名与图标
- **高效交互**：悬停展开多级目录、实时键入过滤当前列文件、支持按名称/修改日期/创建日期/大小/类型排序、`⌘` / `⇧` 原生多选拖拽到任意目标应用

### 3. 粘贴板历史 (`ModuleClipboard`)
- 默认快捷键 `⇧⌘V`，自动记录文本、图片、链接与文件历史（可配 50 ~ 500 条上限）
- **双展示模式**：Paste 风格四向贴边卡片条（支持选中缩放动效）与跟随鼠标浮动小长条
- **快捷粘贴**：支持直接自动粘贴、默认纯文本或 `⇧↩` 粘贴纯文本、`⌘1 ~ ⌘9` 序号直贴、空格快速预览
- **收藏夹与右键菜单**：自定义多色收藏夹，支持对条目进行编辑、重命名、图片旋转、OCR 提取文字与删除

### 4. 菜单栏收纳 (`ModuleMenuBar`)
- **三分区拖拽管理**：在设置页通过拖拽将菜单栏图标分配到「常显」「隐藏」「永久隐藏」分区并调整顺序
- **双展开模式**：支持在菜单栏「本行展开」或「下方面板」弹出收纳的图标，可自定义图标尺寸与触发样式（圆点/箭头/竖线/省略号）
- 支持悬停展开、自定义全局呼出快捷键以及自动收起延时配置

### 5. 截图与录屏 (`ModuleScreenshot`)
- 默认快捷键 `⌃⌘A`，支持智能窗口检测与放大镜像素级选区
- **内置批注工具**：矩形、椭圆、直线、箭头、自由画笔、马赛克（矩形/涂抹、像素/纯色）、文字与序号标注
- **高级截图能力**：悬浮贴图（Pin，也支持直接将剪贴板图片贴图）、滚动长截图、区域 OCR 文字识别、截图历史归档与自动清理
- **区域录屏**：支持输出 `MP4 / MOV / GIF`，可配置帧率与录制系统音频

### 6. 充电限制与电量 (`ModuleBattery` + `SabeeerBatteryHelper`)
- **电池健康保护**：设置充电上限（40% ~ 100%）与回充下限（航行模式），支持「临时充满至 100%」
- **安全与电源策略**：支持高温热保护阈值、休眠时充电策略、超限主动放电至上限、可选 MagSafe 指示灯联动
- **菜单栏实时状态**：支持多种菜单栏显示样式（仅电池 / 电池+百分比 / 仅百分比 / 电池+功率）与彩色状态图标，弹出面板展示健康度、温度与实时功率

### 7. 经典启动台 (`ModuleLaunchpad`)
- **多种呼出方式**：快捷键（默认 `⌘↩`）、触控板四指/五指捏合展开、屏幕触发角（Hot Corner）与可选菜单栏入口
- **原生级布局体验**：文件夹分组（支持 Option 分组模式）、自由布局网格、多场景独立布局、布局备份/恢复与**一键导入 macOS 旧版启动台数据库**，内置支持中英文与拼音首字母的极速搜索
- **高度可定制外观**：系统壁纸模糊、实时毛玻璃、纯色背景、自定义图片，自定义行列数、图标缩放、网格边距与文件夹宽度
- **毛玻璃小组件（自由拖动 + 点击自定义 App）**：
  - 内置 **时钟与日期（含农历）、实时天气、磁盘使用量、电池信息、CPU 与内存、实时网速（含本机 IP）** 六类小组件，仅在启动台打开时刷新，后台零消耗
  - 支持 **顶部 / 底部 / 自由悬浮（不占网格空间）** 三种默认布局，且在任意模式下均可**按住小组件随意拖动到屏幕任意位置**（自动磁吸对齐参考线，按住 `Option` 可精细微调，跨显示器归一化保存位置）
  - 支持为每个小组件单独**设置点击打开的 App**（在设置页支持中英文/拼音搜索已安装应用或浏览选择 `.app`，也可在启动台中直接右键小组件快捷设置、复位位置或隐藏）

### 8. 菜单栏日历 (`ModuleMenuBarCalendar`)
- **菜单栏显示**：独立状态栏项，支持自定义日期格式（默认 `M/d E` → `12/23 周三`）、4 种图标样式（实心日期 / 描边日期 / 日历网格 / 简约日历）、在图标中显示月份或星期几、隐藏图标仅显示文本；跨分钟 / 跨天 / 时区与时钟变更自动刷新
- **月历弹窗**：顶部年月与上下月 / 回到今天按钮、动态星期表头、高亮星期整列底色、复刻 Itsycal 的当月连续圆角轮廓、左侧日历周、今天蓝色边框与选中灰色边框、事件圆点（可彩色）
- **事件与提醒事项（EventKit）**：按来源分组勾选日历 / 提醒事项列表，可配置事件列表显示天数（不显示 / 1 / 2 / 3 / 5 / 7 / 14 / 31 天）、事件位置、无活动日、已完成与过期提醒事项；支持直接勾选完成提醒事项、点击查看详情与底部 `+` 快速新建事件
- **底部工具栏**：图钉固定弹窗、打开系统「日历」(`⌘O`)、齿轮直达菜单栏日历设置页
- **快捷键**：全局呼出 / 收起快捷键可记录或清除；弹窗内支持方向键切换日期 / 周、`⌥←/⌥→` 或 PageUp/PageDown 切换月份、`⌘T` 回到今天、`Esc` 关闭

---

## 编译与安装

```zsh
# 1. 仅编译打包到 dist/Sabeeer.app（release / debug）
./scripts/build.sh release

# 2. 编译、安装到 /Applications/Sabeeer.app、注册 Finder 扩展并启动
./scripts/install.sh
```

直接运行编译产物：

```zsh
open dist/Sabeeer.app
```

运行单元测试（Swift Testing，覆盖月历网格、起始星期偏移、当月轮廓、日期格式化、设置持久化与 EventKit 数据映射 / 过滤逻辑）：

```zsh
swift test
```

### 自动编译与发布（GitHub Actions）

- **CI**（`.github/workflows/ci.yml`）：推送或 PR 到 `main` 时自动编译 `Sabeeer.app` 验证构建。
- **发布**（`.github/workflows/release.yml`）：推送 `v*` 标签（如 `v1.0.1`）后，自动编译 Apple Silicon + Intel 通用包，生成 `.dmg`、`.zip` 与 `SHA256SUMS.txt`，并创建 GitHub Release；也可在 Actions 页手动触发并选择版本与架构。

```zsh
git tag v1.0.1 && git push origin v1.0.1
```

本地打包同样的发布产物（输出到 `dist/release/`）：

```zsh
./scripts/package-release.sh               # 默认 universal，可用 ARCH_MODE=arm64|x86_64 指定
```

> 发布包使用项目内置自签名证书（`Resources/Signing`）签名，更新后系统权限可保留；首次打开若提示"已损坏"，执行 `xattr -cr /Applications/Sabeeer.app` 即可。

### 权限说明

按实际使用的模块授予对应系统权限即可：
- **访达扩展（超级右键）**：若右键菜单未立即出现，前往「系统设置 → 通用 → 登录项与扩展 → Finder 扩展」勾选 `Sabeeer 超级右键`，或在设置页点击启用扩展 / 重启 Finder。
- **辅助功能**：用于粘贴板自动粘贴（模拟 `⌘V`）、菜单栏收纳图标控制与部分全局交互。
- **屏幕录制**：用于截图与录屏模块（`ModuleScreenshot`）。
- **日历与提醒事项**：用于菜单栏日历模块（`ModuleMenuBarCalendar`）显示日程、勾选提醒事项与新建事件，可按需授予其中一项。
- **充电控制 Helper**：如需在充电限制模块进行硬件级充放电控制，可在设置页按引导安装 `SabeeerBatteryHelper`。

---

## 项目结构

```text
.
├── Package.swift                 # SwiftPM 清单（macOS 13+，零外部依赖）
├── Resources/                    # AppIcon、Info.plist 与 FinderSync entitlements
├── scripts/
│   ├── build.sh                  # 一键编译打包并用项目内置自签证书签名 Sabeeer.app
│   └── install.sh                # 安装到 /Applications、注册 Finder 扩展并启动
├── Sources/
    ├── MacSaberApp/              # 宿主应用入口、菜单栏托盘与主设置窗口
    ├── MacSaberCore/             # ToolModule 协议、ConfigStore、HotkeyManager、开机自启
    ├── MacSaberShared/           # 跨进程共享配置模型、常量与 IPC 协议
    ├── MacSaberFinderSync/       # Finder Sync 扩展（超级右键菜单宿主）
    ├── SabeeerBatteryHelper/     # 电池充放电控制 Helper
    ├── ModuleSuperRightClick/    # 超级右键模块
    ├── ModuleQuickShelf/         # 快捷文件小窗模块
    ├── ModuleClipboard/          # 粘贴板历史模块
    ├── ModuleMenuBar/            # 菜单栏收纳模块
    ├── ModuleScreenshot/         # 截图与录屏模块
    ├── ModuleBattery/            # 充电限制与电量模块
    ├── ModuleLaunchpad/          # 经典启动台与小组件模块
    └── ModuleMenuBarCalendar/    # 菜单栏日历模块（EventKit 日程与提醒事项）
└── Tests/
    └── ModuleMenuBarCalendarTests/  # 菜单栏日历核心逻辑单元测试（Swift Testing）
```

## 扩展新模块（瑞士军刀架构）

1. 在 `Sources/` 下新建模块目录并在 [Package.swift](Package.swift) 中添加对应 `library` target 及依赖。
2. 实现 `MacSaberCore.ToolModule` 协议（`start()`、`stop()`、`makeSettingsView()`，可选 `makeMenuBarItems()`）。
3. 在 [AppDelegate.swift](Sources/MacSaberApp/AppDelegate.swift) 中调用 `registry.register(YourNewModule())`，主设置侧边栏与菜单栏开关将自动完成装配。
