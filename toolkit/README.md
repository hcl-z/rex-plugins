# toolkit — 任务启动器 + 历史命令

两件每天都会重复的事：找 `package.json` 里的脚本、翻回上一条命令。

| 动作 | 快捷键 | 说明 |
| --- | --- | --- |
| `Tasks: Run a package.json Script` | `⌥⌘T` | 列出当前终端目录下的 scripts，选中后在右侧分屏运行 |
| `History: Insert a Recent Command` | `⌥⌘H` | 从最近的 shell 命令里挑一条，写进 prompt（不自动回车） |

## 任务启动器

- **目录**：跟随当前聚焦终端的工作目录（`terminal.pwd`），不需要手填。
- **包管理器**：`package.json` 的 `packageManager` 字段优先，其次看 lock 文件（`bun.lockb`/`bun.lock` → `pnpm-lock.yaml` → `yarn.lock`），都没有就 `npm`。
- **执行方式**：新分屏里跑 `zsh -lic "pnpm run 'dev'"`。用登录交互 shell 是为了让 `.zshrc` 里的 nvm/pnpm/volta PATH 生效；脚本名统一单引号转义。
- **分屏**：右侧 50%，焦点切过去，日志直接可见。
- **失败兜底**：分屏建不出来会报错，不会静默。
- **CLI**：`rex do task dir=/path/to/project`（不传 `dir` 时用当前终端目录）。

只看 `scripts`，不会自动装依赖、不会改 `package.json`。

## 历史命令

- 读 `~/.zsh_history`，兼容 zsh 扩展格式（`: 1700000000:0;` 前缀），退到 `.zhistory` / `.bash_history`。
- 新的在前，完全相同的命令去重，最多 500 条。
- 选中后**只写入、不回车**，可以改完再执行。
- 多行命令会原样写入，shell 的行为由它自己决定。

## 已知边界

- 只读当前目录的 `package.json`；monorepo 子包里的 scripts 需要先进到子包目录。
- 历史只解析纯文本行，zsh 里被折行转义的超长命令会按多行显示。
- 没有「上次跑的脚本」记忆（列表按名称排序）。

## 测试

```sh
cd toolkit
luajit test.lua
```

覆盖：scripts 排序与字段、包管理器检测（pnpm/bun/npm）、缺失 package.json、zsh 历史解析与去重、执行命令的 argv 拼装、历史插入不带回车。
