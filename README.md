# AsrCloner

[English](README.en.md) | **简体中文**

免费开源的 macOS 原生可启动系统克隆工具，底层直接调用 macOS 自带免费的 `/usr/sbin/asr`（Apple Software Restore），提供**共享核心引擎 + 多版本兼容原生图形界面 + 命令行工具**三位一体架构。

- **开源协议**：MIT License（[LICENSE](LICENSE)）
- **Bundle ID**：`com.folderv.asrcloner`（特权辅助服务：`com.folderv.asrcloner.helper`）
- **最低系统要求**：macOS 11.0 (Big Sur) 及以上（已验证支持 macOS 11 / 12 / 13 / 14 / 15 / 26+）
- **架构支持**：Intel (`x86_64`) 与 Apple Silicon (`arm64`)，支持 `--universal` 构建通用二进制
- **多语言支持（10 国语言 + 跟随系统）**：English / 简体中文 / 繁體中文 / 日本語 / 한국어 / Deutsch / Français / Español / Italiano / Nederlands，设置页点击免重启实时切换
- **零第三方依赖**：纯 Swift + macOS 系统原生框架（Foundation / SwiftUI / AppKit / IOKit）

> 📖 完整配置步骤、四种模式实战、可启动副本引导验证与故障排查，请参阅 **[用户手册（docs/USER_MANUAL.md）](docs/USER_MANUAL.md)**。

---

## 核心特性

### 1. 四种克隆与同步模式
| 模式 | 底层引擎 | 是否抹盘 | 适用场景 |
| :--- | :--- | :---: | :--- |
| **可启动系统克隆 (`bootable`)** | `/usr/sbin/asr` (APFS Replication) | 是 | 完整复制 macOS ROSV（System + Data）卷组及 Preboot / Recovery 引导数据，生成应急可启动副本 |
| **APFS 快照恢复 (`snapshot`)** | `/usr/sbin/asr --toSnapshot` | 是 | 基于源卷指定 APFS 快照执行一致性恢复，并在目标卷保留同名同 UUID 基准快照 |
| **APFS 快照增量 (`delta`)** | `/usr/sbin/asr --fromSnapshot --toSnapshot` | 是（仅传增量块） | 仅复制两个快照间的块级差异，极速更新已有副本 |
| **数据卷增量同步 (`sync`)** | `/usr/bin/rsync` | 否 | 日常增量同步用户数据或指定目录，支持排除列表与可选 `--delete` |

### 2. 权限分离 Root 特权辅助服务（`com.folderv.asrcloner.helper` LaunchDaemon）
- UI 进程始终以普通用户态安全运行，避免 root GUI 导致的目录错位与系统兼容性问题；
- GUI 内置一键「**授权 Root 辅助服务**」与「**一键彻底卸载**」，输入一次管理员密码安装后台 LaunchDaemon 后，后续克隆、删除 APFS 快照及安装系统级定时备份均可**免密直达**；
- 本地 Unix Domain Socket（`/Library/Application Support/AsrCloner/helper.sock`）+ `getpeereid` 管理员 UID 校验，仅接受白名单结构化操作，不支持任意 Shell 执行；
- 若不想安装后台服务，也可选择「暂不安装」，每次执行克隆时自动降级为单次管理员密码弹窗。

### 3. 全链路权限与运行安全保护
- **完全磁盘访问权限 (Full Disk Access, FDA) 检测**：使用底层 `open(2)` 静默探测，无多余弹窗；未授权时默认阻塞拦截，并提供一键跳转系统设置与在访达中定位应用/辅助程序；
- **多重防误删预检**：硬拦截覆盖当前启动盘（`/`）、源/目标同卷组、Preboot/Recovery/VM 系统保留卷、加密锁定卷及容量不足；抹盘前强制输入 `ERASE`（或目标卷名）二次确认；
- **防休眠双重保护**：GUI 与执行引擎同时启用原生 **IOKit Power Assertion**（`PreventUserIdleSystemSleep`）与 `/usr/bin/caffeinate -imsu`，克隆期间防止系统与磁盘空闲休眠；
- **供电与低电量检测**：实时检测外接电源、笔记本电池电量与低电量模式，克隆完成自动发送 macOS 桌面通知；
- **100% 命令透明**：实时预览将执行的完整 `asr` / `rsync` 命令，支持一键复制与 `--dry-run` 零写入预演。

### 4. 状态栏常驻与卷/快照管理
- **状态栏常驻（Menu Bar）**：采用 AppKit 原生 `NSStatusBar`（完整兼容 macOS 11+），克隆时实时在状态栏显示进度百分比；关闭主窗口自动隐藏到状态栏不中断后台任务，可选隐藏 Dock 图标，克隆中按 `⌘Q` 具备防误退拦截；
- **卷与快照面板**：自动聚合并隐藏 Xcode 模拟器 / Cryptex 虚拟镜像，内置可启动性 5 项结构体检（APFS / System / Data / Preboot / Recovery），支持一键创建本地快照与直接删除非 SSV 快照；
- **定时计划与历史日志**：支持 `launchd` 每小时 / 每天 / 每周定时任务，任务与运行日志在 GUI 与 CLI 间实时共享。

---

## 项目结构

```text
AsrCloner/
├── Package.swift                             # SwiftPM 配置（macOS 11.0+，零外部依赖）
├── Sources/
│   ├── AsrClonerCore/                          # 核心引擎库（GUI 与 CLI 共享）
│   │   ├── Models.swift                      # 卷、容器、快照、任务、预检与日志模型
│   │   ├── DiskDiscoveryService.swift        # diskutil plist 解析、卷组聚合、可启动性体检
│   │   ├── ASRCommandBuilder.swift           # asr/rsync 命令构建与 --puppetstrings 进度解析
│   │   ├── PermissionService.swift           # TCC 完全磁盘访问权限与工具依赖探测
│   │   ├── PowerAssertionService.swift       # IOKit 防休眠断言与电池/电源/低电量检测
│   │   ├── PreflightChecker.swift            # 权限、容量、防误删与供电综合预检
│   │   ├── PrivilegedHelperService.swift     # Root LaunchDaemon Unix Socket 服务端/客户端/安装器（断线保活与重连）
│   │   ├── CloneEngine.swift                 # Dry-Run、直跑、Root Daemon 自动路由与单次提权回退
│   │   ├── TaskStore.swift                   # 任务与历史日志 JSON 持久化
│   │   └── SchedulerService.swift            # launchd 定时任务 plist 生成与管理
│   ├── AsrClonerCLI/
│   │   └── main.swift                        # asrcloner 命令行工具与 helper-daemon 入口
│   └── AsrClonerApp/                           # 原生 SwiftUI + AppKit 图形界面（macOS 11+）
│       ├── AsrClonerApp.swift                  # 应用入口、窗口隐藏/唤起与防误退生命周期
│       ├── AppState.swift                    # 全局状态管理与后台任务协调
│       ├── StatusBarController.swift         # macOS 11+ 原生状态栏常驻菜单与实时进度
│       ├── TaskEditorView.swift              # 三栏任务编辑、权限引导、预检与实时控制台
│       ├── PrivilegedHelperSheet.swift       # Root 特权辅助服务管理与一键卸载面板
│       ├── VolumesSnapshotsView.swift        # APFS 卷详情、可启动性体检与快照增删
│       ├── HistoryView.swift                 # 历史运行记录与完整日志查看器
│       └── CompatComponents.swift            # macOS 11+ 兼容毛玻璃与控件组件
├── Tests/AsrClonerCoreTests/                   # 核心引擎单元测试（10 项全覆盖）
├── scripts/build_app.sh                      # Release 构建与 AsrCloner.app 打包脚本
├── docs/USER_MANUAL.md                       # 完整中文用户手册
└── dist/                                     # 构建输出（AsrCloner.app 与 asrcloner）
```

---

## 快速开始

### 1. 编译与打包

```bash
# 运行全部单元测试
swift test

# 构建当前本机架构的 AsrCloner.app 与 asrcloner CLI
chmod +x scripts/build_app.sh
./scripts/build_app.sh

# （可选）构建 Apple Silicon + Intel 通用二进制（Universal Binary）
./scripts/build_app.sh --universal
```

构建产物位于：
- 图形界面应用：`dist/AsrCloner.app`（内嵌 `Contents/Helpers/asrcloner`）
- 命令行工具：`dist/asrcloner`

### 2. 启动图形界面与安装命令行

```bash
# 打开图形界面应用
open dist/AsrCloner.app

# （可选）将 CLI 安装到系统全局路径
sudo cp dist/asrcloner /usr/local/bin/asrcloner
```

### 3. CLI 常用命令速查

```bash
# 1. 检查完全磁盘访问权限、供电状态、防休眠能力与 Root 辅助服务状态
asrcloner permissions
asrcloner permissions --open-settings

# 2. 列出 APFS 容器与 macOS System+Data 卷组（加 --all 显示系统辅助卷与镜像）
asrcloner list

# 3. 检查指定卷是否具备完整可启动结构
asrcloner check-boot /

# 4. 查看、创建或删除 APFS 快照
asrcloner snapshots /
asrcloner snapshots --create
sudo asrcloner snapshots disk2s1 --delete <快照名或UUID>

# 5. 安全预检 + Dry-Run 预览完整 asr 命令（绝不写入磁盘）
asrcloner clone --source / --target /Volumes/BackupSSD --dry-run

# 6. 执行真实可启动克隆（需 sudo，执行前要求输入 ERASE 确认）
sudo asrcloner clone --source / --target /Volumes/BackupSSD

# 7. APFS 快照差分增量更新
sudo asrcloner clone --source / --target /Volumes/BackupSSD \
  --mode delta --from-snapshot <基准快照> --to-snapshot <最新快照>

# 8. 管理 Root 特权辅助服务 (LaunchDaemon)
asrcloner helper status
asrcloner helper install
asrcloner helper uninstall
```

---

## 许可与免责声明

`asr --erase` 会永久覆盖目标卷数据。尽管 AsrCloner 内置了多重安全预检、启动盘硬拦截与二次确认机制，执行任何磁盘克隆操作前请务必核对目标卷标识与卷名，并确保重要数据已有独立备份。
