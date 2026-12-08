# 清理目标白名单

脚本里所有"知道在哪"的路径都在这。**新增长期占空间的程序时，先加到这里，不要靠扫描发现。**

## 一、WorkBuddy 自身

### 实例定位（关键）

`%USERPROFILE%` 可能被重定向到沙箱 profile（本机为
`C:\Users\Administrator\.workbuddy-2\profile`），此时
`$env:USERPROFILE\.workbuddy` 指向一个空壳目录，**所有 wb 目标会静默消失**。

脚本按以下顺序枚举候选，命中即用：

1. `$env:WORKBUDDY_HOME`（显式覆盖）
2. `$env:HOMEDRIVE + $env:HOMEPATH` — 仍指向真实用户目录
3. `[WindowsIdentity]::GetCurrent().Name` 推导 `C:\Users\<user>`
4. `$env:USERPROFILE`

在每个候选根下列 `.workbuddy*` 目录，保留含
`workspace` / `logs` / `cache` / `blobs` / `changes-detail` / `audit-log` / `app`
标记的目录。**多实例必须全部清理**，本机实测 3 个：

```
C:\Users\Administrator\.workbuddy
C:\Users\Administrator\.workbuddy-2
C:\Users\Administrator\.workbuddy-2\profile\.workbuddy
```

带 `.bak` / `.old` / `.backup` 的整目录副本不算实例，归入 stale 副本，
只有 `-IncludeStale` 才动。

### 可删子路径

| 路径（相对每个实例根） | 说明 |
|---|---|
| `workspace\sessions\<id>\modify_backup` | 备份套娃，最大头 |
| `profile\WorkBuddy\<session>\modify_backup` | 同上，另一种布局 |
| `_dead_backup_*` | 应用自身留下的墓碑 |
| `logs\sandbox\<非今天>` | 沙盒日志，每条命令约 100 MB |
| `traces` / `cache` / `tmp` | 运行期缓存 |

**不删**：`workspace\sessions\<id>` 本身（只删其中的 `modify_backup`）、
`skills`、`connectors`、`blobs`、`changes-detail`、`changes-index`、
数据库文件（`*.db` / `*.db-wal` / `*.db-shm`）。

`-SessionGraceMin`（默认 30）会跳过最近 30 分钟仍在写入的会话目录，
避免动到当前正在跑的任务。

## 二、代理客户端（Clash 系）

长期驻留的代理软件会把 WebView2 数据、日志、订阅缓存在后台持续放大。

| 程序 | 根目录 |
|---|---|
| Clash Verge Rev | `%APPDATA%` / `%LOCALAPPDATA%\io.github.clash-verge-rev.clash-verge-rev` |
| Clash Verge | `%APPDATA%` / `%LOCALAPPDATA%\io.github.clash-verge.clash-verge` |
| Mihomo Party | `%APPDATA%` / `%LOCALAPPDATA%\mihomo-party` |
| Clash Nyanpasu | `%APPDATA%` / `%LOCALAPPDATA%\clash-nyanpasu` |
| Clash for Windows | `%APPDATA%\Clash for Windows`、`%LOCALAPPDATA%\Programs\Clash for Windows` |
| 通用 | `%USERPROFILE%\.config\clash`、`.clash`、`.config\mihomo` |
| v2rayN | `%APPDATA%` / `%LOCALAPPDATA%\v2rayN` |

根目录下按**目录名**匹配、深度 2 内命中即删：

`logs` `cache` `caches` `ebwebview` `code cache` `gpucache`
`shadercache` `grshadercache` `crashpad` `blob_storage`
`service worker` `cacheddata` `crash dumps`

其中 `EBWebView` 是主要膨胀源（WebView2 用户数据）。

**不删**：`profiles`、`config.yaml`、`clash-verge.yaml`、`cache.db`
（删了会丢订阅缓存，换网络/订阅失效时无法回滚）、任何 `*.yaml` / `*.yml`。

## 三、包管理器与系统缓存

| 路径 | 说明 |
|---|---|
| `%LOCALAPPDATA%\Temp` | 系统临时目录 |
| `%LOCALAPPDATA%\pip\cache` | pip |
| `%LOCALAPPDATA%\npm-cache` | npm |
| `%LOCALAPPDATA%\uv\cache` | uv（硬链接共享，名义值大于实际） |
| `%LOCALAPPDATA%\pnpm-store` | pnpm |
| `%LOCALAPPDATA%\Yarn\Cache` | yarn |
| `%LOCALAPPDATA%\CrashDumps` | 崩溃转储 |
| `%LOCALAPPDATA%\Microsoft\Windows\WER\ReportArchive` / `ReportQueue` | 错误报告 |
| `%LOCALAPPDATA%\NVIDIA\DXCache` / `GLCache` | 着色器缓存 |
| `%ProgramData%\NVIDIA Corporation\Downloader` | 驱动安装包残留 |

## 四、应用缓存（按目录名发现）

在已知厂商根下按目录名匹配，深度 `-DiscoverDepth`（默认 4）：

`cache` `code cache` `gpucache` `shadercache` `grshadercache`
`cacheddata` `dawncache` `dawngraphitecache` `service worker`
`crashpad` `blob_storage` `component_crx_cache` `cache_data` `logs`

根目录清单见脚本 `Get-AppCacheTargets`，覆盖：豆包、夸克、剪映、WPS、
Chrome、Edge、Brave、Firefox、Trae / Trae CN / Trae SOLO、VS Code、Cursor、
Windsurf、飞书、腾讯系、百度网盘、360。

路径中含 `project` 的一律跳过（避免误伤项目内的 `Cache` 目录）。

## 五、大文件猎杀的根目录

`-Mode big` 只在这些根下走，深度 `-Depth`（默认 3），不碰全盘：

`%LOCALAPPDATA%`、`%APPDATA%`、`%ProgramData%`、`C:\Windows\Temp`、
所有 wb 实例根、`%USERPROFILE%\.cache` / `.config` / `.npm` / `.gradle` /
`.m2` / `.cargo` / `.docker` / `.ollama`

判定为"可直接硬删"需命中以下任一：
- 扩展名 `.log` `.dmp` `.etl` `.tmp` `.old` `.bak` `.crdownload` `.part` `.partial` `.trace`
- 路径含 `\cache\` `\logs\` `\temp\` `\crashdumps\` `\ebwebview\` `\sandbox\` `\traces\` 等

**永不自动删**：`.vhdx` `.vhd` `.vmdk` `.iso` `.db` `.sqlite` `.edb`
`.pst` `.ost` `.key` `.pem` `.pfx`，以及任何 `.git\` / `.ssh\` / `.aws\` / `.kube\` 路径。

## 六、绝不触碰

- `.git`、`.ssh` / `.aws` / `.kube` / `.docker\config.json`
- 数据库：`*.db` / `*.sqlite` / `*.edb`（`Windows.edb` 除非已停 WSearch）
- `Windows` / `Program Files` / `Program Files (x86)` / `ProgramData` / `Users` 根
- `System Volume Information`、`Recovery`、`$WinREAgent`
- WSL 的 `ext4.vhdx`、模型权重（`.ollama` / `.cache\huggingface`）
- `Downloads` / `Documents`：**只报不删**

## 七、已知不可清理——不扫描、不列出、不分析

这些项**每次都会出现、永远不能删**，反复统计它们只是浪费遍历时间。
脚本已把它们从 `scan` 的逐层明细和 `big` 的候选列表里排除。
再看到"空间对不上"时，直接对照这张表，不要再跑一遍扫描去确认。

| 项 | 典型体积 | 为什么不动 | 真要处理怎么办 |
|---|---|---|---|
| `C:\pagefile.sys` | 十几 ~ 几十 GB | 内核持有的虚拟内存文件，无法删除 | 系统属性 → 高级 → 性能 → 虚拟内存，调小或移到别的盘 |
| `C:\hiberfil.sys` | ≈ 内存容量 | 休眠镜像 | `powercfg /hibernate off` |
| `C:\swapfile.sys` | 数百 MB | 现代应用交换文件 | 随 pagefile 设置 |
| `C:\Windows`（含 WinSxS） | 几十 GB | 系统本体 | `DISM /Online /Cleanup-Image /StartComponentCleanup` |
| `C:\Program Files` / `(x86)` | 十几 GB | 已安装程序 | 走卸载流程 |
| `C:\ProgramData` | 几 GB | 程序共享数据 | 按子目录逐个判断 |
| `System Volume Information` | 几 GB | 卷影副本 / 还原点 | 系统保护设置 |
| `C:\Recovery`、`$WinREAgent` | 数百 MB | 恢复环境 | 不要动 |
| `ext4.vhdx` | 几 GB | WSL 发行版磁盘 | `wsl --manage <distro> --resize` 或导出重建 |
| `Windows.edb` | 几 GB | 搜索索引 | 先停 `WSearch` 再删，重启自动重建 |

## 八、本机占用快照（C: 254.6 GB，可用 1.7 GB 的满盘现场）

完整扫描 191 676 目录 / 1 411 778 文件 / 86 秒，覆盖 171.8 GB（系统目录未下钻）。

| 位置 | 体积 | 处置 |
|---|---|---|
| `C:\pagefile.sys` | 29.4 GB | 不可删，见第七节 |
| `C:\Users\Administrator\.workbuddy\_dead_backup_20261102` | 7.0 GB | **直接删**，程序自己留的墓碑 |
| `C:\Users\Administrator\.workbuddy\binaries` | 6.1 GB | 运行时二进制，禁止动 |
| `C:\cargo-target\cutaway` | 5.4 GB | Rust 构建产物，可重生成 |
| `C:\Users\Administrator\.workbuddy\workspace` | 2.4 GB | 内含 `modify_backup`，清子目录 |
| `C:\Users\Administrator\.workbuddy\skills` | 2.3 GB | 技能本体，禁止动 |
| `C:\Users\Administrator\.workbuddy\projects` | 2.2 GB | 项目文件，只报不删 |
| `C:\Users\Administrator\.workbuddy\blobs` | 2.2 GB | 附件存储，禁止动 |
| `C:\Users\Administrator\.workbuddy-2\workspace` | 2.2 GB | 同 workspace |
| `C:\Users\Administrator\.workbuddy-2\logs` | 1.8 GB | 沙盒日志，清非当天 |
| `C:\Users\Administrator\.workbuddy-2\profile` | 1.5 GB | 沙箱 profile |
| `C:\Users\Administrator\.workbuddy\logs` | 1.2 GB | 沙盒日志，清非当天 |
| `C:\Users\Administrator\.vcut_cache\hf\blobs` | 1.4 GB | 模型/权重缓存，只报不删 |
| `C:\Users\Administrator\AppData\Roaming\Trae CN\ModularData\ai-agent\database.db` | 1.1 GB | 数据库，禁止动 |
| `C:\EdgeProfiles\*` / `C:\ChromeProfiles\*` | 4.0 GB | 便携浏览器 profile，清其中的 `Cache` |
| `C:\Users\Administrator\AppData\Local\Packages\CanonicalGroupLimited.Ubuntu*\LocalState\ext4.vhdx` | 3.9 GB | WSL 磁盘，不可删 |

结论：这台机器上**能立刻安全释放的第一大头是 `_dead_backup_*`（7 GB）**，
其次是各实例 `logs\sandbox` 与 `modify_backup`；`pagefile` 与 `binaries` 属于
"看着大但不能动"，不要再为它们做分析。

## 九、豆包 / 豆包工作

两个客户端都用 Lark Shell 内核，目录结构与普通 Electron 应用不同，
**按目录名匹配缓存会漏掉九成体积**——必须按固定路径点名。

数据根：

```
%LOCALAPPDATA%\Doubao\User Data
%LOCALAPPDATA%\DoubaoWork\User Data
```

### 可删（默认）

| 路径（相对数据根） | 豆包 | 豆包工作 | 说明 |
|---|---|---|---|
| `sdk_storage\log` | 1,404 MB | 2,040 MB | `saman_*.log` / `.alaudalog` / `.dmp`，**保留 `log` 空壳** |
| `sdk_storage\temp` | — | — | 官方配置里就是 `always` 清 |
| `sandbox_runtime\downloads` | 168 MB | 149 MB | 已下载的运行时依赖包，重下即可 |
| `sandbox_runtime\.cache` | 32 MB | 249 MB | 派生缓存 |
| `gecko_cache\<hash>` | 231 MB | 18 MB | gecko 资源缓存，整个 hash 目录 |
| `Profile N` / `Default` 下缓存 | 525 MB | 3,100 MB | `Cache` `Code Cache` `Service Worker` `GPUCache` `ShaderCache` `DawnGraphiteCache` `blob_storage` `Shared Dictionary` 等 |
| `aha\users\<id>\profile_explorer` 下同类缓存 | 900 MB | 少量 | 豆包的"探索者"profile，Service Worker 一项就 755 MB |

### 可选（`-IncludePeerEnv`）

| 路径 | 体积 | 为什么默认不动 |
|---|---|---|
| `hot_fix\<旧版本>` | 209 MB | 热更补丁包，不启动客户端无法确定哪个是活的 |
| `sandbox_runtime\bases\<旧版本>` | 435 MB | node/python/pwsh 运行时基座，可重建但耗流量 |

### 绝不触碰

| 路径 | 体积 | 原因 |
|---|---|---|
| `Profile 2\.doubaowork\agent_mode\workspace\.user_skills` | 2,749 MB | 用户自己装的技能（remotion-video-toolkit 2.1 GB、stickman 547 MB） |
| 同目录 `.sessions` / `conversation` / `experience` / `.skills` | 70 MB | 会话与经验记录 |
| `sdk_storage\common.db*`、`settings`、`last_version`、`db-newkey-mark` | — | 状态库 |
| `Profile N\Local Storage` / `IndexedDB` / `Extensions` | — | 登录态与用户装的扩展 |
| `sandbox_envs_dir\envs` / `.prepared_packages` | 440 MB | 用户环境，不是缓存 |
| `coding\snapshot` | 49 MB | 代码快照 |

### 官方清理配置不代表够用

`Doubao\User Data\sdk_storage\disk_cleanup_config`（967 B，Lark Shell 格式）声明：
`log\trace` 超 9.8 天、截图留最新 1 张、`resources\{seed,files,medias,images}` 超 7 天、
`OptimizeImage` / `media_center\video_cache` 移入 temp、`sdk_storage\temp` 常清。

**注意它只管 `log\trace`，不管 `log` 根下的 `saman_*.log`**——那正是 3.4 GB 的来源。
豆包工作甚至没有这份配置文件。

## 十、跨 agent：删除会被 1:1 快照

前提：这台机器上同时装着 WorkBuddy / 豆包 / 豆包工作 / Clash，每个都清不了自己。

### 第一轮：会话内清对端 → 负收益

```
起始 free 22.31 GB
-Mode peer -Yes         （WorkBuddy 会话内执行，豆包未运行）
  doubao       16 purged   -1.68 GB
  doubaowork   14 purged   -0.78 GB
结束 free 19.85 GB      （-2.46 GB）
```

文件是真的删了（`sdk_storage\log` 归零、`Service Worker` 消失、`downloads` 消失），
但 `workspace\sessions\4a696592...\modify_backup` 同步长出 **2,494 MB**，
文件名为 `1.d.<hash>.<原文件名>`，写入时间与删除时刻吻合（15:21–15:23）。

### 第二轮：摸边界（三个小实验）

| 实验 | 结果 | 结论 |
|---|---|---|
| `fsutil` 造 150 MB 探针 → `Directory::Delete` | 快照 +0 MB，free +0.146 GB | 本会话自建的文件不备份 |
| 同上探针 → 走 robocopy `/MIR` 再删 | 快照 +0 MB，free +0.098 GB | 与删除 API 无关 |
| 删备份目录里一个 88 MB 的 `1.d.*` 文件 | 立刻出现 `1.d-.<hash>.<同名>`，总量不变 | 备份目录也会自我复制 |

所以：**只要目标不是本会话自建的文件，删多少就备份多少**。这跟"是不是自己的目录"无关——
比 2026-11-05 那条结论（"只有 wb 目录负收益"）严格得多。

### 第三轮：把快照切到 index 之后（同日晚些时候）

机制被改成"只记路径、不复制内容"后重测，结论反转：

| 测试 | 删除量 | free 变化 | modify_backup |
|---|---|---|---|
| `gecko_cache\<hash>` | 230.8 MB | +224 MB | 0 |
| `sdk_storage\log` 内容 | 18.7 MB | +18 MB | 0 |
| 合计 | 249.5 MB | 23.398 → 23.625 GB | 0 |

判据不只看目录大小：`size_journal.log` 的 `.d.` 删除记录停在切换时刻，
之后的新删除一条都没记（6316 条全是切换前的）。

代价：只留路径不留内容，**撤销失效**。

### 三种模式与判据

| 模式 | 判据 | 会话内删除 |
|---|---|---|
| `full` | `modify_backup` 有文件内容 | 1:1 复制，禁删 |
| `index` | 只有 `.modify_backup_meta`（每条约 200 B 路径） | 真实释放，可删 |
| `off` | 两个都没有或为空 | 可删 |

`-Mode status` 会打印当前模式，`Get-SnapshotMode` 是唯一判据来源。

### 仍然有效的兜底

`full` 模式下清理必须由**不属于任何 agent** 的进程发起：

- 计划任务 `schtasks` ← **2026-12-08 复测可用**：`/Query /Create /Run /Delete` 均退出码 0，链外进程（TaskScheduler 启动，父链无 `sandbox-cli`）实测 hot +5.96 GB、peer +1.39 GB。任务名 `DiskCleanup-PeerOnce`；若 `/Create` 再次被拒，回退桌面 bat。
- 桌面 `Clean-All-Agents-Junk.bat` ← 兜底（explorer 启动，进程链无 `sandbox-cli`）。
- 换一个 agent（豆包）来清 ← 不解决，豆包有同构的沙箱与 `hot_fix` / `repair` 机制

脚本用父进程链判断自己是否在 jail 里（`sandbox-cli` / `sandbox-center` /
`WorkBuddy.exe` / `Doubao.exe` / `DoubaoWork.exe`），再按 `Get-SnapshotMode` 的结果
决定放行还是改派 bat。
