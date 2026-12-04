# rex-plugins

Rex 没有插件 API，这里的「插件」是加载进 `~/.config/rex/init.lua` 的 Lua 文件：注册自定义 action、命令面板 UI、可绑键。

| 插件 | 作用 |
| --- | --- |
| [ports](ports/) | 列出正在监听的 TCP 端口，选中即结束占用进程（`Option+Cmd+P`） |
| [snips](snips/) | 可搜索的快捷命令库，可在 Rex 内新增/编辑/删除（`Option+Cmd+K` 使用，`Option+Cmd+L` 管理） |
| [ai](ai/) | Claude 面板：解释当前终端（`Option+Cmd+A`）、自然语言生成命令并插回（`Option+Cmd+G`，兜底 `Option+Cmd+V`）、交互会话 |
| [toolkit](toolkit/) | 任务启动器（`Option+Cmd+T` 跑 package.json 脚本）+ 历史命令回插（`Option+Cmd+H`） |
| [req](req/) | 简易 HTTP 客户端：保存请求、`Option+Cmd+R` 发送、响应开在分屏 |
| [autocmd](autocmd/) | 进入目录或在该目录新开窗口时自动执行命令（如切 node 版本）；由 launchd 常驻 watcher 驱动 |

安装方式：在 `~/.config/rex/init.lua` 里 `dofile` 对应文件，然后 `rex config reload`。
