# AsrCloner 用户手册

> 版本：v1.0.0  
> 适用系统：macOS 11.0 (Big Sur) 至 macOS 26+（支持 Intel 与 Apple Silicon）

---

## 目录

1. [产品简介与准备工作](#1-产品简介与准备工作)
2. [安装与权限配置（必读）](#2-安装与权限配置必读)
3. [图形界面 (AsrCloner.app) 使用指南](#3-图形界面-asrclonerapp-使用指南)
4. [四种克隆模式详解与选型](#4-四种克隆模式详解与选型)
5. [状态栏常驻与后台运行](#5-状态栏常驻与后台运行)
6. [卷体检、APFS 快照与定时备份](#6-卷体检apfs-快照与定时备份)
7. [命令行工具 (`asrcloner`) 完整参考](#7-命令行工具-asrcloner-完整参考)
8. [如何从克隆副本启动 Mac](#8-如何从克隆副本启动-mac)
9. [常见问题排查 (FAQ) 与完全卸载](#9-常见问题排查-faq-与完全卸载)

---

## 1. 产品简介与准备工作

### 1.1 AsrCloner 的底层原理
自 macOS 11 (Big Sur) 起，macOS 引入了**签名系统卷（Signed System Volume, SSV）**与 **ROSV（System + Data 双卷组）**机制，传统文件级拷贝工具（如 `rsync`）已无法复制系统签名快照生成可启动磁盘。

macOS 自身内置了免费的系统恢复引擎 **`/usr/sbin/asr`（Apple Software Restore）**，能够以 APFS Replication 方式生成完整的可启动系统副本。AsrCloner 将 `asr` 的 APFS Replication、快照差分、`diskutil` 卷组解析、`tmutil` 快照、`IOKit` 防休眠保护以及 `launchd` 调度封装为一套安全、透明、可审计的图形界面与命令行工具。

### 1.2 克隆前的目标磁盘准备
若要创建**可启动 macOS 副本**，请先用 macOS 自带的「磁盘工具（Disk Utility）」确认目标外置 SSD/硬盘满足以下条件：
1. 在「磁盘工具」左上角选择 **「显示 → 显示所有设备」**；
2. 选中目标外置磁盘的**最顶层物理设备**，点击「抹掉」：
   - **方案（Scheme）**：必须选择 **`GUID 分区图`（GUID Partition Map）**；
   - **格式（Format）**：必须选择 **`APFS`**（不要选 ExFAT、FAT32 或 HFS+）；
3. **容量要求**：目标容器可用空间应大于源盘已用空间至少 2% 以上（建议预留 10% 余量，以便存放 Preboot、Recovery 与后续快照）。

> **重要提醒**：`asr` 克隆可启动副本时会**永久抹掉目标卷原有数据**，请勿使用存有其他重要文件的未分区卷作为目标。若想在一块大硬盘上既放系统副本又放普通文件，可先在 APFS 容器中用「磁盘工具」新建一个专用 APFS 卷，但更推荐使用独立分区/独立硬盘。

---

## 2. 安装与权限配置（必读）

### 2.1 编译与安装
在项目根目录运行：

```bash
# 编译当前架构版本
./scripts/build_app.sh

# 若需要拷贝到其他架构 Mac（Intel + Apple Silicon 通用），使用：
./scripts/build_app.sh --universal
```

打包完成后：
- 可将 `dist/AsrCloner.app` 拖入 `/Applications`（应用程序文件夹）；
- 可将命令行工具安装到全局路径：
  ```bash
  sudo cp dist/asrcloner /usr/local/bin/asrcloner
  ```

### 2.2 授予「完全磁盘访问权限 (Full Disk Access)」

在 macOS 11+ 中，TCC 权限是按「负责进程（宿主应用）」校验的。**即使提权到 `root` 或使用 `sudo`，如果宿主应用没有完全磁盘访问权限，`asr`、`tmutil` 与 `rsync` 仍可能报 `Operation not permitted`。**

#### 配置步骤（图形界面）
1. 打开 `AsrCloner.app`；若未授权，顶部会显示红色横幅 **「未授予完全磁盘访问权限」**；
2. 点击 **「打开完全磁盘访问权限设置」**，系统会自动跳转到「系统设置 → 隐私与安全性 → 完全磁盘访问权限」；
3. 点击 **「在访达中显示 AsrCloner.app」**，将 `AsrCloner.app` 直接拖入系统设置的完全磁盘访问权限列表并开启开关；
4. 切回 `AsrCloner.app` 窗口，程序会自动重新检测，红色横幅消失且侧边栏左下角变为绿色 **「完全磁盘权限正常」**。

#### 配置步骤（终端 CLI 与后台服务）
- **终端运行 `asrcloner`**：需将你使用的终端应用（如 `终端 / Terminal.app`、`iTerm2`）加入完全磁盘访问权限列表；可运行 `asrcloner permissions` 验证。
- **安装了 Root 特权辅助服务或定时任务**：建议同时点击界面提示中的「在访达中定位 `com.folderv.asrcloner.helper`」，将 `/Library/PrivilegedHelperTools/com.folderv.asrcloner.helper` 也加入完全磁盘访问权限列表，确保无人值守后台任务畅通无阻。

### 2.3 授权安装 Root 特权辅助服务（LaunchDaemon）

AsrCloner 提供两种提权方式：
- **推荐：安装持久化 Root 辅助服务（`com.folderv.asrcloner.helper`）**
  - 打开 App 顶部引导卡片或点击侧边栏左下角 **「授权 Root 辅助服务...」**；
  - 输入一次管理员密码完成安装后，后台以 `root` 运行受限守护进程，后续点击**开始克隆、删除 APFS 快照、安装系统级定时备份均无需重复输密码**；
  - 随时可在左下角打开管理面板点击 **「一键彻底卸载」**，干净清理所有系统文件。
- **可选：不安装后台服务（按需授权）**
  - 点击顶部引导卡片的 **「暂不安装（每次克隆时授权）」**，每次点击开始克隆时会弹出一次 macOS 原生管理员密码框。

---

## 3. 图形界面 (`AsrCloner.app`) 使用指南

### 3.1 主界面布局
- **左侧边栏**：
  - 导航切换：**备份任务**、**卷与快照**、**历史日志**；
  - **已保存任务列表**：支持 `+` 新建多个备份任务、点击切换或删除，左侧圆点指示上次运行结果（绿=成功、红=失败、橙=取消、蓝=运行中）；
  - **底部状态区**：一键管理 **Root 辅助服务**与查看 **完全磁盘权限**状态。

### 3.2 创建与配置备份任务
在 **「备份任务」** 视图中采用直观的三栏流程：
1. **源卷 (Source)**：点击下拉菜单选择「当前启动盘 (/)」或其他 APFS 卷组（数据同步模式下还支持选择任意自定义文件夹）；
2. **克隆模式**：选择所需模式（详见第 4 章）；
3. **目标卷 (Destination)**：选择外置或备用目标卷（当前运行启动盘会被自动隐藏并在底层预检中硬拦截，防止误选）；
4. **安全预检卡片**：实时显示所有检查项：
   - **绿色 `[INFO]`**：通过项（如 FDA 已授予、已识别 macOS ROSV 卷组、容量充足）；
   - **黄色 `[WARN]`**：重要提醒（如将抹掉目标卷、目标为内置卷、笔记本电池供电或开启低电量模式）；
   - **红色 `[BLOCK]`**：硬拦截项（如目标为当前启动盘、空间不足、未授 FDA、目标加密未解锁）；存在阻塞项时「开始克隆」按钮将自动禁用；
5. **高级选项与定时计划**（可折叠）：
   - 克隆后校验目标完整性（默认开启；取消则会追加 `--noverify`，不推荐关闭）；
   - 强制 SHA-256 校验（`--SHA256`）；
   - APFS Replication 引擎开关（默认开启，ROSV 与快照必备）；
   - 克隆前自动创建本地快照（`tmutil localsnapshot`）；
   - 克隆期间阻止 Mac 休眠（默认开启，IOKit + `caffeinate` 双重保护）；
   - `launchd` 定时频率设置与「应用定时计划」按钮；
6. **底层命令预览**：完整展示将要执行的 `/usr/sbin/asr` 或 `/usr/bin/rsync` 命令，支持一键复制到终端核对或运行。

### 3.3 安全预览（Dry-Run）与开始克隆
- 点击 **「安全预览 (Dry Run)」**：执行完整预检与命令组装并写入历史记录，**不会对任何磁盘写入数据**；
- 点击 **「开始克隆」**：
  - 对于会抹掉目标卷的模式，会弹出**强确认对话框**，必须手动输入 **`ERASE`** 或**目标卷名称**后才能解锁确认按钮；
  - 开始后底部会展开**实时进度条与控制台日志**，状态栏也会同步显示百分比进度；
  - 任务进行中底栏会显示蓝色 **「防休眠已激活 (IOKit)」** 标识，随时可点击红色 **「停止任务」** 安全中止；
  - 克隆结束（成功或失败）会自动发送 macOS 桌面通知。

---

## 4. 四种克隆模式详解与选型

### 模式一：可启动系统克隆（`bootable` — 推荐首次备份）
- **命令原型**：
  ```bash
  sudo /usr/sbin/asr restore --source / --target /Volumes/Backup --erase --noprompt --puppetstrings --useReplication
  ```
- **特点**：完整复制 macOS System + Data 卷组以及 Preboot / Recovery 引导数据，支持直接从当前正在运行的系统 `/` 热克隆（`asr` 内部自动基于 APFS 快照复制）。
- **注意**：每次执行都会完整覆盖目标卷。

### 模式二：APFS 快照恢复（`snapshot` — 建立快照差分基准）
- **命令原型**：
  ```bash
  sudo /usr/sbin/asr restore --source / --target /Volumes/Backup --erase --noprompt --puppetstrings --useReplication --toSnapshot <快照名>
  ```
- **特点**：将源卷某个时间点的 APFS 快照原样复制到目标卷，并在目标卷保留**同名且同 UUID** 的快照。这是后续使用「模式三：快照增量」的前提。

### 模式三：APFS 快照增量（`delta` — 极速块级增量更新）
- **命令原型**：
  ```bash
  sudo /usr/sbin/asr restore --source <源卷> --target <目标卷> --erase --noprompt --puppetstrings --useReplication --fromSnapshot <基准快照> --toSnapshot <最新快照>
  ```
- **工作原理与前提**：
  1. 源卷和目标卷必须已经存在**同一个基准快照（同 UUID）**（通常由前一次「快照恢复」或前一次「快照增量」建立）；
  2. 在源卷创建新的本地快照作为 `--toSnapshot`；
  3. `asr` 仅传输两个快照之间的块级变化，大幅节省时间与磁盘写入寿命。
- **提示**：按 `man asr` 规范，快照差分每次针对单个卷执行，且必须启用 `--useReplication`。

### 模式四：数据卷增量同步（`sync` — 日常不抹盘数据备份）
- **命令原型**：
  ```bash
  sudo /usr/bin/rsync -aE --human-readable --progress --delete --exclude ... <源目录>/ <目标目录>/
  ```
- **特点**：**不抹掉目标卷**，仅增量同步变更文件，自动排除缓存与索引目录（`.Spotlight-V100`、`.Trashes`、`Library/Caches` 等）。适合只备份用户数据目录或外置数据盘，**不会**生成现代 macOS 可启动系统盘。

---

## 5. 状态栏常驻与后台运行

AsrCloner 启动后会自动在 macOS 顶部菜单栏显示常驻图标：
- **实时状态图标**：
  - 正常就绪：磁盘勾选图标；
  - 缺少完全磁盘权限：磁盘感叹号提醒图标；
  - 正在克隆：同步图标 + **实时百分比文字（如 `58%`）**。
- **关闭主窗口不退出**：默认开启「关闭窗口时保持状态栏常驻」，点击窗口左上角红色关闭按钮仅隐藏窗口，后台克隆不会中断；点击状态栏图标或 Dock 图标可随时唤回主窗口。
- **纯状态栏模式**：可在状态栏菜单中勾选 **「隐藏窗口时同时隐藏 Dock 图标」**，关闭主窗口后仅保留顶部状态栏图标。
- **防误退保护**：克隆进行中按 `⌘Q` 或点击退出时，会弹窗提醒并默认提供「隐藏到状态栏继续运行」选项，防止误中断长时间复制。

---

## 6. 卷体检、APFS 快照与定时备份

### 6.1 卷与快照面板
切换到左侧 **「卷与快照」**：
- **可启动性结构体检**：选中任意卷即可查看 5 项核心启动指标是否齐全：
  `APFS` / `System 卷` / `Data 卷` / `Preboot` / `Recovery`，并自动区分 Intel 与 Apple Silicon 的启动指引。
- **创建本地快照**：选中当前启动盘，点击 **「创建本地快照」** 即可调用 `tmutil localsnapshot` 生成当前时间点快照。
- **删除快照**：每条非 SSV 快照右侧均提供复制名称与红色垃圾桶删除按钮（已安装 Root 辅助服务时免密直接删除；系统密封启动快照 `com.apple.os.update-*` 受保护不可删除）。

### 6.2 定时备份（`launchd`）
在任务编辑页展开 **「高级选项与定时计划」**：
- 支持 **仅手动运行 / 每小时 / 每天定时 / 每周定时**；
- 点击 **「应用定时计划」**：
  - 若已安装 **Root 辅助服务**，AsrCloner 会直接写入系统级 `/Library/LaunchDaemons/com.folderv.asrcloner.task.<UUID>.plist`，到期后由 macOS 自动以 `root` 身份在后台无人值守运行；
  - 若未安装 Root 辅助服务，则写入用户级 `~/Library/LaunchAgents/`（适合普通数据同步；若需无人值守 `asr` 系统克隆，建议先安装 Root 辅助服务或使用 `sudo asrcloner schedule install <任务ID>`）。

---

## 7. 命令行工具 (`asrcloner`) 完整参考

所有命令行子命令与图形界面共用 `AsrClonerCore` 引擎与 `~/Library/Application Support/AsrCloner/` 下的任务/历史数据。

### 7.1 权限与环境检测
```bash
asrcloner permissions                 # 查看 FDA、Root、asr/diskutil/tmutil/rsync、防休眠、供电与 Daemon 状态
asrcloner permissions --json          # JSON 格式输出（便于脚本监控）
asrcloner permissions --open-settings # 直接打开系统设置 → 完全磁盘访问权限
```

### 7.2 磁盘与可启动性检查
```bash
asrcloner list                        # 列出真实 APFS 容器与 System+Data 卷组
asrcloner list --all                  # 显示所有卷（含 Preboot/Recovery/模拟器/Cryptex）
asrcloner list --json                 # JSON 格式输出
asrcloner check-boot /                # 检查当前系统盘可启动结构
asrcloner check-boot /Volumes/Backup  # 检查克隆目标盘是否具备完整可启动结构
```

### 7.3 APFS 快照管理
```bash
asrcloner snapshots /                                   # 列出当前系统卷快照
asrcloner snapshots /Volumes/Backup --json              # JSON 列出指定卷快照
asrcloner snapshots --create                            # 调用 tmutil 创建本地快照
sudo asrcloner snapshots disk2s1 --delete <名称或UUID>  # 删除指定快照
```

### 7.4 安全预检与克隆执行
```bash
# 仅执行预检并打印将要运行的底层命令（不写入磁盘）
asrcloner preflight --source / --target /Volumes/Backup [--mode bootable|snapshot|delta|sync]

# Dry-Run 全流程预演（不写入磁盘，并记录一条 Dry-Run 历史）
asrcloner clone --source / --target /Volumes/Backup --dry-run

# 执行真实可启动克隆（需要 sudo，交互输入 ERASE 确认）
sudo asrcloner clone --source / --target /Volumes/Backup

# 常用参数组合
sudo asrcloner clone \
  --source / \
  --target /Volumes/Backup \
  --mode bootable \
  --sha256 \
  --auto-snapshot \
  --buffers 4 --buffer-size 16 \
  --yes
```

**`clone` 全部选项说明**：
| 参数 | 说明 |
| :--- | :--- |
| `--source`, `-s` | 源卷路径或设备标识（如 `/`、`disk2s2`、`/Volumes/Data`） |
| `--target`, `-t` | 目标卷路径或设备标识（如 `/Volumes/Backup`、`disk4s2`） |
| `--mode`, `-m` | 克隆模式：`bootable`（默认）/ `snapshot` / `delta` / `sync` |
| `--to-snapshot` | 指定目标快照名或 UUID（`snapshot` / `delta` 模式必填） |
| `--from-snapshot` | 指定基准快照名或 UUID（`delta` 模式必填） |
| `--no-verify` | 跳过克隆后完整性校验（追加 `--noverify`，不推荐） |
| `--sha256` | 强制使用 SHA-256 校验（追加 `--SHA256`） |
| `--use-inverter` | 使用传统 APFS inverter 引擎（默认使用现代 `--useReplication`） |
| `--auto-snapshot` | 全量克隆前自动执行 `tmutil localsnapshot` |
| `--buffers <n>` / `--buffer-size <MB>` | 自定义 `asr` 块复制缓冲区数量与单块大小（MB） |
| `--allow-sleep` | 允许克隆期间系统休眠（默认自动阻止休眠） |
| `--no-delete` | `sync` 模式下不删除目标多余文件 |
| `--exclude <pattern>` | `sync` 模式追加排除规则（可多次指定） |
| `--ignore-fda` | 忽略 FDA 阻塞检查（仅限恢复模式等特殊环境） |
| `--dry-run`, `-n` | 仅预检与演练，不写入磁盘 |
| `--yes`, `-y` | 跳过交互式 `ERASE` 确认（仅用于自动化脚本） |

### 7.5 任务、定时计划与 Root 辅助服务管理
```bash
# 已保存任务管理（与 GUI 同步）
asrcloner task list
asrcloner task add --name "每周系统备份" --source / --target /Volumes/Backup --mode bootable
asrcloner task run "每周系统备份" --dry-run
sudo asrcloner task run "每周系统备份" --yes
asrcloner task remove "每周系统备份"

# launchd 定时任务管理
asrcloner schedule preview "每周系统备份"
sudo asrcloner schedule install "每周系统备份"
sudo asrcloner schedule remove "每周系统备份"
asrcloner schedule status "每周系统备份"

# Root 特权辅助服务 (LaunchDaemon) 管理
asrcloner helper status
asrcloner helper install
asrcloner helper uninstall
```

---

## 8. 如何从克隆副本启动 Mac

克隆完成后，建议先运行 `asrcloner check-boot /Volumes/你的目标卷`（或在 GUI「卷与快照」页）确认 5 项可启动结构全部通过，再按机型测试启动：

### 8.1 Intel Mac
1. 重启 Mac，开机听到提示音（或黑屏刚亮）时立即**长按 `Option (⌥)` 键**；
2. 在启动管理器中选择你的外置克隆卷回车即可进入系统；
3. **搭载 T2 安全芯片的 Intel Mac（2018–2020 款）**：若提示不允许从外部启动，需开机按住 `Command + R` 进入恢复模式，在菜单栏打开「实用工具 → 启动安全性实用工具」，开启 **「允许从外部介质或可移动介质启动」**。

### 8.2 Apple Silicon Mac（M1 / M2 / M3 / M4 系列）
1. 完全关机后，**长按电源键不放**，直到屏幕出现「正在载入启动选项」；
2. 选中克隆的外置启动卷并点击「继续」；
3. 首次从外置卷启动时，Apple Silicon 安全机制可能会提示选择管理员账号并验证密码以授予该外置磁盘所有权（Ownership）；
4. **Apple Silicon 实用建议**：Apple Silicon Mac 的内置 SSD 仍承担底层引导固件角色；除直接应急启动外，通过 `asr` 创建的完整副本也可以随时作为 **「迁移助理（Migration Assistant）」** 的完整恢复源，在重装系统或更换新 Mac 时 100% 还原全部应用与数据。

---

## 9. 常见问题排查 (FAQ) 与完全卸载

### Q1：执行克隆时报错 `Operation not permitted`？
绝大多数情况是 **完全磁盘访问权限（FDA）** 未授齐：
- GUI 直接跑：检查 `AsrCloner.app` 是否已在「系统设置 → 隐私与安全性 → 完全磁盘访问权限」中勾选；
- 已安装 Root 辅助服务：检查 `/Library/PrivilegedHelperTools/com.folderv.asrcloner.helper` 是否也已加入完全磁盘访问权限；
- 终端运行：检查当前终端（Terminal / iTerm2）是否已勾选完全磁盘访问权限。

### Q2：`asr` 提示目标卷繁忙 / 无法卸载（Resource busy）？
- 确认访达（Finder）、终端当前目录（`cd`）、Spotlight 索引或磁盘工具没有正在占用目标卷；
- 可先尝试关闭访问目标卷的终端窗口，或在磁盘工具中对目标卷执行一次「卸载（Unmount）」后再使用设备节点 `/dev/diskXsY` 作为目标。

### Q3：快照增量模式 (`delta`) 提示「目标卷缺少基准快照」？
`asr --fromSnapshot` 要求源卷和目标卷存在**同一个 UUID 的快照**。请先使用「**模式二：APFS 快照恢复 (`snapshot`)**」将源卷某个快照完整克隆到目标卷一次建立基准，之后新建快照即可使用 `delta` 模式极速增量更新。

### Q4：查看 Root 辅助服务日志与完全卸载
- 后台服务日志位置：`/Library/Logs/AsrCloner/helper.out.log` 与 `/Library/Logs/AsrCloner/helper.err.log`；
- 任务配置与运行历史目录：`~/Library/Application Support/AsrCloner/`；
- **完全卸载步骤**：
  1. 在 `AsrCloner.app` 左下角点击 Root 辅助服务 → **「一键彻底卸载」**（或终端执行 `asrcloner helper uninstall`）；
  2. 移除所有定时任务（`asrcloner schedule remove <任务名>`）；
  3. 退出并删除 `AsrCloner.app`、`/usr/local/bin/asrcloner` 及 `~/Library/Application Support/AsrCloner/` 即可清理干净。
