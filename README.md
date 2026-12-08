# disk-cleanup

Windows 磁盘清理，覆盖本机所有常驻 AI 客户端（WorkBuddy / 豆包 / 豆包工作 / Clash 系）。

## 先记住一件事

**清理必须在 agent 进程之外跑。**

在 WorkBuddy 会话里删任何"不是本会话新建"的文件，都会被 1:1 复制进
`workspace\sessions\<id>\modify_backup`。删 2.46 GB，可用空间就少 2.46 GB。
删别人的文件也一样——不是"只有自己的目录才有问题"。

所以：脚本检测到自己在 agent 沙箱里，会**直接拒绝**，并指向桌面 bat。
这不是保守，是拒绝空转。

## 怎么用

三条路，按场景选：

| 场景 | 命令 |
|---|---|
| 关掉客户端后彻底清 | 双击桌面 `Clean-All-Agents-Junk.bat` |
| 只想看会删什么 | `-Mode peer -List` |
| 任何清理请求的第一步 | `-Mode preflight -Yes` |

```powershell
# 跨程序清理：谁关着清谁，谁在跑跳过谁
powershell -File disk-cleanup.ps1 -Mode peer -List
powershell -File disk-cleanup.ps1 -Mode peer -Yes            # 会话内会被拦，改派 bat
powershell -File disk-cleanup.ps1 -Mode peer -Yes -Exclude doubao

# 前置盲清：回收站 → 快照 → 日志 → clash → 豆包 → 回收站
powershell -File disk-cleanup.ps1 -Mode preflight -Yes

# 体检（只读）
powershell -File disk-cleanup.ps1 -Mode status

# 还缺空间时的后续阶梯
powershell -File disk-cleanup.ps1 -Mode hot -Yes     # 本机缓存
powershell -File disk-cleanup.ps1 -Mode big -MinGB 2 # 巨型文件
powershell -File disk-cleanup.ps1 -Mode scan -Drive C -ScanDepth 3
```

## 四个 peer

| peer | 进程 | 主要垃圾 |
|---|---|---|
| workbuddy | `WorkBuddy` / `sandbox-center` | `modify_backup` 套娃、沙盒日志 |
| doubao | `Doubao` | `sdk_storage\log`、`profile_explorer` 缓存 |
| doubaowork | `DoubaoWork` | `sdk_storage\log`、`sandbox_runtime` 缓存 |
| clash | `clash-verge` 等 | EBWebView 缓存、日志 |

运行中的 peer 会被跳过并排队到下一次——不是失败。

## 文件

| 文件 | 内容 |
|---|---|
| `SKILL.md` | 行为规则、阶梯、铁律、模式表 |
| `ARCHITECTURE.md` | 文件地图、现象→查哪里、改动影响面 |
| `references/targets.md` | 白名单、禁区、豆包系实测布局 |
| `references/pitfalls.md` | 踩过的坑与排查表 |
| `scripts/disk-cleanup.ps1` | 入口：参数 + 模块加载 + 分派 |
| `scripts/lib/*.ps1` | 按职责拆分的模块，每个 ≤ 300 行 |

## 已知限制

- `schtasks` 计划任务路线 2026-12-08 复测可用（`/Create /Run` 成功，链外实测有效）；仅当 `/Create` 再次被拒时回退桌面 bat。
- 豆包运行中的"回填"行为未逐项实测，按保守假设处理（运行即跳过）。
- 回收站清理不区分盘符来源，`-IncludeRecycle` 对大文件猎杀有影响。
