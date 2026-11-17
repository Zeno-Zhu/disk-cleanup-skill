# 架构

## 一、文件地图

```
disk-cleanup/
├── SKILL.md                      行为规则（AI 读）
├── README.md                     速览（人读）+ 用法
├── ARCHITECTURE.md               本文件
├── references/
│   ├── targets.md                白名单 / 禁区 / 豆包系实测布局 / 跨 agent 实测
│   └── pitfalls.md               踩坑与排查表
└── scripts/
    ├── disk-cleanup.ps1          入口：参数 + 按序 dot-source 模块 + 分派
    └── lib/
        ├── 00-common.ps1         测量、守卫、robocopy/删除原语、日志
        ├── 10-targets-workbuddy.ps1  wb 实例发现 + Clash / 已知缓存 / 应用缓存
        ├── 20-peers.ps1          peer 注册表 + 运行态门禁 + 豆包目标
        ├── 25-snapshot.ps1       快照模式探测（full / index / off）+ 操作日志判据
        ├── 50-big.ps1            大文件猎杀（有界深度）
        ├── 60-scan-rest.ps1      scan / clean / wipe / auto / repair / schedule
        ├── 30-sweep.ps1          status / rescue / hot / peer
        └── 40-preflight.ps1      preflight 盲清
```

加载顺序就是上面 lib 的排列顺序，由入口写死。`00-common` 必须最先，
其余模块只组合它提供的原语。所有模块只含函数定义与少量顶层常量，
缺模块会在分派时以 command-not-found 暴露。

## 二、三层结构

```
目标层（哪里可以删）    10-targets-workbuddy / 20-peers
    ↓  返回路径数组
原语层（怎么删）        00-common: Test-SafeWipeTarget / Invoke-RobWipe
    ↓
模式层（删哪些、什么顺序）30-sweep / 40-preflight / 60-scan-rest
```

判据：

- 路径知识进目标层，删除动作进原语层，编排进模式层。三者不混。
- 目标层只回答"这个路径是不是垃圾"，不回答"现在能不能删"。
- "现在能不能删"属于模式层（运行态门禁、快照门禁）。

## 三、两个门禁

### 1. 运行态门禁（per peer）

`Test-PeerRunning <peer>` 查该 peer 的进程名。运行中就跳过该组，其余照清。
这是跨 agent 模型成立的全部机制——**不需要程序之间互相编排**。

### 2. 快照门禁（整个脚本）

`Test-AgentSandbox` 沿父进程链找 `sandbox-cli` / `sandbox-center` /
`WorkBuddy.exe` / `Doubao.exe` / `DoubaoWork.exe`。命中只说明"我在 jail 里"，
**还要再看 `Get-SnapshotMode`**：

| 模式 | 判据 | 会话内删除 |
|---|---|---|
| `full` | `modify_backup` 有文件内容 | 拒绝，改派 bat |
| `index` | 只有 `.modify_backup_meta`（路径索引） | 放行，提示撤销失效 |
| `off` | 两个都没有 | 放行 |

判据的第二道保险是 `size_journal.log`：`full` 模式下每次删除都写 `.d.` 行，
切到 `index` 后 `.d.` 停止写入而 `.m.`（修改）照写。只看目录大小会被
「删了又被清空」的假象骗过，看日志才准。

## 四、现象 → 查哪里

| 现象 | 先看 |
|---|---|
| 清理后可用空间没变或变少 | `modify_backup` 是否同步增长 → `references/targets.md` §十 |
| 某个 peer 一个目标都没找到 | `20-peers.ps1` 的路径常量；进程是否在跑 |
| 豆包体积对不上 | `Get-DoubaoUserData` 是否定位到 `User Data`；§九 有逐项体积 |
| 删了又回来 | 是否在 agent 内跑的；备份目录会自我复制（§十 第三行） |
| 桌面 bat 双击报错 | 检查 bat 是否被拆成多行（PS 5.1 字符串拼接坑，见 pitfalls） |
| 扫描 PARTIAL / 卡住 | `-MaxSeconds` / `-MaxNodes` / `-ScanDepth` 调小 |
| 回收站清不掉 | `-Mode repair -Drive X` 重建 |
| 中文路径删除失败 | 不能用 `Remove-Item -Recurse`，走 robocopy / `Directory::Delete` |

## 五、改动影响面

| 想改 | 会波及 | 必须同步 |
|---|---|---|
| 新增一个 peer | `Get-PeerProcMap`、`Get-PeerGroups`、`Show-Status` 的 peer 循环 | `SKILL.md` 对端表、`targets.md`、README 四个 peer 表 |
| 新增豆包目标路径 | `Get-DoubaoPeerTargets` | `targets.md` §九；确认不在 `$PeerUserGuards` 里 |
| 放宽 `$PeerUserGuards` | 所有豆包删除 | 极高风险：`.user_skills` 2.7 GB 用户技能会没 |
| 改 `Test-AgentSandbox` | `-Mode peer` 是否放行 | 放行等于允许负收益，先看 §十 |
| 改 `Invoke-RobWipe` | 全部模式 | 它同时承担"不进回收站"和"绕过守卫计数"两个职责 |
| 新增模式 | 入口 `switch`、阶梯表 | `SKILL.md` 模式表、常用命令、README |

## 六、校验与重建

```powershell
# 1. 语法（每个模块单独解析）
$p = "scripts\lib\20-peers.ps1"
[void][System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path $p), [ref]$null, [ref]$errs)

# 2. 只读冒烟：三个模式都要能跑出数
- Mode status            # peer 列表 + 目标计数
- Mode peer -List        # 每条路径可核对
- Mode preflight        # 六步干跑

# 3. 结构校验（需 workflow-skill-builder）
python scripts/validate-skill.py <本目录> --adaptive
```

重建桌面启动器：跑一次 `-Mode peer -Yes`（在会话内会触发 `New-PeerLauncher`），
或 `-Mode preflight`（触发 `New-PreflightLauncher`）。
生成的 bat 必须**每条命令一行**——PS 5.1 用 `'a' + $var + 'b'` 在数组里拼接会断成三行。
