<div align="center">

# antigravity-keep-awake

**Antigravity 的 agent 干活时不让 Mac 闲置睡眠，干完立刻恢复正常睡眠。**

一个给 Antigravity 用的小型命令 hook，基于 macOS 自带的 `caffeinate`。

[![适用于 Antigravity](https://img.shields.io/badge/for-Antigravity-4285F4)](#运行要求)
[![macOS](https://img.shields.io/badge/macOS-Apple%20silicon-1f2328?logo=apple&logoColor=white)](#运行要求)
[![POSIX sh](https://img.shields.io/badge/POSIX-sh-4EAA25?logo=gnubash&logoColor=white)](prevent-idle-sleep.sh)
[![许可证：MIT](https://img.shields.io/badge/license-MIT-2da44e)](LICENSE)

[English](README.md) · **简体中文**

[问题](#问题) · [工作原理](#工作原理) · [安装](#安装) · [验证](#确认它在工作) · [局限](#局限)

</div>

> [!NOTE]
> 本项目与 Google 无关，也未获其认可。Antigravity 是 Google 的产品。本仓库只包含一个 hook 脚本及其安装工具。

## 问题

Antigravity 的 agent 在跑长任务时，如果你离开电脑，过一阵 macOS 就可能进入闲置睡眠，任务会停在半路，直到你回来唤醒电脑。

让 Mac 一直不睡能解决这个问题，但没有任务时也白白耗电。这个 hook 只在 agent 干活期间保持唤醒。

| | 不装 hook | 装了 hook |
| :-- | :-- | :-- |
| agent 在跑，没人操作电脑 | 闲置睡眠可能打断任务 | 阻止闲置睡眠；屏幕照常熄灭 |
| 同时开多个会话 | 不适用 | 共用一个 `caffeinate`，直到最后一个结束 |
| 这一轮结束，但后台任务还在跑 | 不适用 | 保持唤醒，直到后台任务结束 |
| 没有 agent 在跑 | 正常睡眠 | 正常睡眠；本 hook 不留任何常驻进程 |
| 每次 hook 调用的开销 | 不适用 | 实测 11–24 ms，含进程启动 |

## 工作原理

<p align="center"><img src="docs/assets/how-it-works_zh.svg" alt="流程：一轮任务开始时 PreInvocation hook 启动一个共用的 caffeinate -i；这一轮结束时 Stop hook 在后台任务还在运行时保持唤醒，最后一个会话结束后释放；caffeinate 也会随 Antigravity 退出，最长存活 1 小时" width="100%"></p>

Antigravity 会在 agent 一轮任务的特定时机，运行 `~/.gemini/config/hooks.json` 里登记的命令，并通过标准输入传入描述当前会话的 JSON。本项目在其中添加一项，调用 `prevent-idle-sleep.sh`：

- **`PreInvocation`：** 把会话记为活跃，并确保当前 Antigravity 进程有一个 `caffeinate -i` 在运行。如果已经在运行且未到续期时间，就不写文件，也不启动新进程。
- **`Stop`：** 把会话记为结束；但如果 Antigravity 报告后台任务还在运行（`fullyIdle: false`），就继续保留。你手动取消的那一轮总会立即释放。没有活跃会话时，hook 关掉它启动的 `caffeinate`。
- **兜底：** `caffeinate` 启动时带 `-w`（盯着 Antigravity 进程）和 `-t 3600`，所以 Antigravity 退出时它跟着退出，最长也只活 1 小时。只要还有新的一轮任务开始，它每 30 分钟换新一次。
- **AgentHub：** 在 [AgentHub](https://github.com/jerrymaxxx8/AgentHub) 里运行的 `agy` 命令行会话会被跳过，因为 AgentHub 自己会在会话运行期间保持唤醒。

`caffeinate -i` 只阻止系统闲置睡眠：屏幕照常熄灭，合上盖子也照样会睡。

运行状态保存在 `/tmp/agy-prevent-idle-sleep-<uid>/`，每个 Antigravity 进程一个文件夹。已退出的 Antigravity 进程留下的文件夹，会在之后某一轮结束时被清理。

## 运行要求

- macOS，且有 `/usr/bin/jq`（较新的 macOS 系统自带）。没有它时 hook 什么也不做。
- 支持在 `~/.gemini/config/hooks.json` 中配置命令 hook 的 Antigravity。
- 已在 macOS 27.2.1（Apple 芯片）和 Antigravity 应用 2.39.0 上确认可用。脚本也处理了 Antigravity IDE 和 `agy` 命令行，但这两者没有单独验证。

## 安装

```sh
git clone https://github.com/jerrymaxxx8/antigravity-keep-awake.git
cd antigravity-keep-awake
./install.sh
```

`install.sh` 会：

1. 把 `prevent-idle-sleep.sh` 复制到 `~/.gemini/config/scripts/`；
2. 用 `jq` 在 `~/.gemini/config/hooks.json` 中添加 `prevent-idle-sleep` 一项，其他 hook 保持不变；
3. 修改任何文件前，先备份为 `<文件名>.bak-<时间>`。

可以重复运行：没有变化时它会说明，且不改动任何文件。新会话会自动使用这个 hook；如果已有会话开着，重启 Antigravity 即可。

想手动编辑 `hooks.json` 的话，要添加的内容见 [`hooks.example.json`](hooks.example.json)。

## 确认它在工作

在 Antigravity 里开始一个任务，然后运行：

```sh
pmset -g assertions | grep -A1 caffeinate
```

agent 工作期间，应能看到 `caffeinate` 持有 `PreventUserIdleSystemSleep`；最后一轮结束后，这一项就会消失。

## 卸载

```sh
./uninstall.sh
```

它会先备份 `hooks.json` 再删除其中的 `prevent-idle-sleep` 一项，关掉本 hook 启动的 `caffeinate`，并删除已安装的脚本。

## 测试

```sh
sh tests/test.sh
```

请在普通终端里运行，不要在 AgentHub 里运行，因为 hook 按设计会跳过 AgentHub 里的 `agy` 会话。测试覆盖：冷启动、不写文件的快速路径、两个会话共用、`fullyIdle`、手动取消、异常输入、独立运行的 `agy` 会话，以及 AgentHub 跳过逻辑。它只启动和关闭自己的 `caffeinate`，最后输出 `ALL_TESTS_PASSED`。

## 局限

- **只防闲置睡眠。** 合上盖子仍会睡眠。合盖使用请看 [amphetamine-guard](https://github.com/jerrymaxxx8/amphetamine-guard)。
- **没有新一轮时最长 1 小时。** `caffeinate` 只在一轮任务开始时续期。如果最后一轮开始后，后台任务又跑了超过 1 小时，它会到期，之后按系统正常规则睡眠。
- **依赖 Antigravity 传入的字段。** 它读取 `conversationId`、`fullyIdle`、`terminationReason` 和会话记录路径。如果 Antigravity 改了这些字段，hook 会退回安全的默认行为，但可能提前释放。
- **AgentHub 识别方式：** 在 hook 往上最多 5 层父进程中，匹配进程名 `AgentHub.app` 或 `JustSessions`。

## 文件

```
prevent-idle-sleep.sh   hook 脚本
install.sh              复制脚本并添加到 hooks.json
uninstall.sh            删除两者并关掉它启动的 caffeinate
hooks.example.json      hooks.json 中要添加的内容，供手动配置
tests/test.sh           行为测试
docs/assets/            README 用的示意图
```

## 许可证

[MIT](LICENSE)
