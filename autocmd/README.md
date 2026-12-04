# autocmd — 进目录自动执行命令

给终端目录绑定命令：进入某个目录（或在那个目录新开窗口）时，自动在该终端里执行一条命令。典型用法是切 node 版本：

```json
{ "path": "~/person/A", "command": "nvm use 20" }
```

之后 `cd ~/person/A`，或者直接在这个目录新开一个 Rex 窗口，命令会写进那个终端的 prompt 并回车执行。

## 安装

1. 在 `~/.config/rex/init.lua` 里加载动作和存储：

   ```lua
   dofile(os.getenv("HOME") .. "/person/rex-plugins/autocmd/autocmd.lua")
   ```

2. 启动常驻 watcher，并在登录时自动拉起：

   ```sh
   ~/person/rex-plugins/autocmd/install.sh
   ```

   Rex 当前版本（1.0.0-preview.2）只在脚本里跑 `rex.on`，`init.lua` 里注册的 handler 会被忽略，所以监听放在 `watch.lua`，由 launchd 常驻。升级到支持配置内 handler 的版本后，可以改回 `init.lua`。
   watcher 日志在 `~/Library/Logs/rex-autocmd.log`，卸载用 `uninstall.sh`。

3. 改完规则即生效，不需要 `rex config reload`（每次事件都会重新读规则文件）。

## 规则

`~/.config/rex/autocmd.json`：

```json
{
  "enabled": true,
  "rules": [
    { "path": "~/person/A", "command": "nvm use 20" },
    { "path": "~/work/client-*", "command": "nvm use 18", "on": "enter" },
    { "path": "~/person/B", "command": "echo 从这里开始", "on": "open" }
  ]
}
```

| 字段 | 说明 |
| --- | --- |
| `path` | 必填。目录或 glob。`~` 展开；不带通配符时同时匹配它下面的所有子目录；`*` 只匹配一层，`**` 跨层，`?` 匹配一个字符 |
| `command` | 必填。写进该终端并回车执行的命令 |
| `on` | `enter`（默认）：进入这个目录时执行，含窗口第一次落在这个目录；`open`：只在新窗口第一次落在这个目录时执行 |

- 多条规则同时匹配时按文件里的顺序执行。
- 同一个终端停在同一个目录、prompt 反复刷新时不会重复执行；离开再回来会重新执行。
- 顶层 `"enabled": false` 可以整体停用。
- 用手编辑这个文件也可以，watcher 每次读取最新的内容。

## 添加与删除

- 命令面板：`Autocmd: Add a Rule for This Directory`（目录默认填当前终端 cwd）、`Autocmd: Manage…`
- CLI：`rex do autocmd`、`rex do autocmd_manage`

存储写入和 snips 一样先写 `.tmp` 再 `rename`；文件坏掉时按空规则处理并记日志，不会覆盖原文件。

## 注意

- 命令是写到终端里执行的，所以 `nvm use` 这类 shell 函数能生效；不能用它改 Rex 服务进程自己的环境。
- 事件来自 shell 上报的 OSC 7。zsh 默认配置里由 Rex 的 shell 集成负责；如果换 shell 后目录不再自动更新，先检查该 shell 有没有上报 pwd。
- watcher 只连本机 Rex server；远程 host 上的终端不处理。
