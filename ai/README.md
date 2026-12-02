# ai — Rex 里的 Claude

| 动作 | 快捷键 | 说明 |
| --- | --- | --- |
| `AI: Ask About This Terminal` | `⌥⌘A` | 在右侧分屏直接开一个 **Claude Code 会话**，第一条消息带着终端内容、目录和你的问题，之后就在原生 TUI 里继续聊 |
| `AI: Natural Language to Command` | `⌥⌘G` | 一句话生成一条命令：不离开当前终端，tab 上显示工作状态，完成后弹出命令确认，回车插入（不执行） |
| `AI: Choose Model` | `⌥⌘M` | 选择模型与推理强度（默认 / opus / sonnet / haiku / 自定义 + low/medium/high），保存在 `~/.config/rex/ai.json` |
| `AI: Open a Claude Session Here` | 命令面板 | 在当前目录开一个空的 Claude Code 会话 |

## 问问题：直接开 Claude Code

`⌥⌘A` 不再自己画面板，而是在分屏里启动真正的 `claude`，第一条消息就是：

- 当前工作目录
- 终端最近 160 行纯文本（≤24KB，尾部截取）
- 你的问题

之后你就在 Claude Code 自己的界面里继续：工具、MCP、斜杠命令、`/resume`、会话记录全都在。分屏标签会变成 `Claude · 你的问题`。

第一条消息比较长（包含终端快照），会原样出现在会话记录里；后面追问只发新内容，Claude 自己记得上下文。

## 生成命令：不离开当前终端

1. `⌥⌘G`，输入需求。
2. 不打开任何分屏。通过 `terminal.process` + `ps` 找到当前终端的 tty，把 OSC 7501 的 `working` 状态写进去，Rex 会在 tab 上显示转圈/圆点。
3. 完成后发 `state=clear`，弹出命令确认列表。
4. 回车 → 命令写进当前终端，不自动执行；取消则什么都不做。
5. 同步等待上限 26 秒，超时直接报错。

拿不到 tty 时退回改 pane 标签（`describe_block` 读原值，完成后恢复）。

### 关于限制

按你的要求，`--tools` 和 `--max-turns` 都去掉了：Claude 可以正常调用内置工具和 MCP 工具，也不会再出现 `Reached max turns`。代价是：

- 生成命令可能比原来慢（会启动 MCP、可能先调用工具）；
- 工具是否放行仍由你本机 Claude Code 的权限设置决定；
- 同步路径 26 秒是硬上限，需要更长思考的任务用 `⌥⌘A` 的会话。

## 模型与推理强度

`⌥⌘M` 选一次，之后所有 AI 动作都用它，写入 `~/.config/rex/ai.json`：

```json
{"model": "opus", "effort": "low"}
```

当前环境实测：

| 设置 | 首字 | 总计 |
| --- | --- | --- |
| 环境默认 / opus | ~8.5s | ~11.5s |
| sonnet | ~11.7s | ~14.7s |
| haiku | ~12.5s | ~18s |
| `--effort low` | ~8.3s | ~11.3s |

默认 `effort = low`，模型交给环境；面板/会话启动参数里会带上。

## 数据流与隐私

`⌥⌘A` 会把这些作为 Claude Code 的第一条消息发出去：工作目录、终端最近 160 行、你的问题。只有按键时才发送。

`⌥⌘G` 只发送需求描述和目录，不带屏幕内容。

## 依赖

- `claude`（Claude Code），自动在 `PATH`、`~/.local/bin`、Homebrew 路径里查找。
- `ps` 用来定位终端 tty；拿不到时退回 pane 标签。

## 已知边界

- `⌥⌘A` 的第一条消息包含整段终端快照，会话记录里会看到；敏感输出注意一下。
- 生成命令是同步的（≤26s），带工具调用时可能顶到上限。
- 工具/MCP 不再禁用，模型可能读写文件或调用外部服务，具体以 Claude Code 的权限设置为准。

## 测试

```sh
cd ai
luajit test.lua    # 51 项：prompt 组装、Claude Code 启动、OSC 状态与兜底、模型/强度、绑定
```
