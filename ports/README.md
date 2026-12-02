# rex-ports

在 Rex 里按快捷键弹出所有正在 LISTEN 的 TCP 端口，选中就直接结束占用它的进程。解决「端口被占用 / EADDRINUSE」时来回 `lsof -i` + `kill -9` 的循环。

```
Option+Cmd+P
  3000 · node                    ~/proj/web · node vite dev --port 3000 · pid 76142 · 12m      *:3000
  5432 · postgres                /opt/homebrew/var/postgresql@18 · postgres -D . · pid 1277      [::1]:5432 127.0.0.1:5432
  8899 · node                    / · node --tls-min-v1.0 … · pid 3061 · 06d02h                    *:8899
```

- 第一列：端口 · 进程名
- 副标题：工作目录 · 完整命令行（重复的目录缩成 `.`）· pid · 运行时长
- 右侧：绑定的地址（`*` / `0.0.0.0` 表示对外，纯 loopback 是本地）
- 图标：`server` 只在本地可见，`globe` 表示局域网/全部网卡可达

↑↓ 选、输入过滤（端口 / 进程名 / 目录 / pid 都匹配）、Tab/⌘ 多选，回车结束进程；SIGTERM 两秒内没退出会再问一次要不要 SIGKILL。

## 先说明：Rex 没有插件机制

Rex 的文档里没有 plugin / extension API（只有一个 `init.lua`）。官方的扩展方式是：

- `rex.action{}` 定义自定义 action，出现在命令面板、可绑键、可被 `rex do` 调用；
- `rex.ui.pick` / `rex.ui.input` 在命令面板里弹出可搜索列表；
- `rex.exec` 跑子进程（`io.popen`、`os.execute` 是被禁用的）。

所以这个「插件」就是 `ports/ports.lua` 这一个文件：加载时注册 action，不常驻、不占资源、没有后台进程。Rex 侧边栏那种常驻面板做不了，交互只能走命令面板。

## 安装

已经装好了：`~/.config/rex/init.lua` 末尾有一行

```lua
dofile(os.getenv("HOME") .. "/person/rex-plugins/ports/ports.lua")
```

改完配置后 `rex config reload`（或在 Rex 里执行 **Reload Configuration**）。文件里的 action 注册和 `Option+Cmd+P` 绑定只在配置文件里生效，用 `rex do` 跑脚本时不会重复绑定。

CLI 不在 PATH 里时用完整路径：

```sh
alias rex='/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex'
```

## 用法

| 入口 | 操作 |
| --- | --- |
| 快捷键 | `Option+Cmd+P` |
| 命令面板 | 搜 `Ports` 或 `port` |
| CLI 交互 | `rex do ports`（弹出面板） |
| CLI 直接关 | `rex do ports port=3000` / `rex do ports pid=1234` |
| CLI 强杀 | `rex do ports port=3000 force=true` |

返回值（CLI 会打印成 JSON）：

```json
{"closed":[{"pid":76142,"cmd":"node","ports":[3000],"cwd":"/Users/me/proj/web","command":"node vite dev"}],"failed":[],"skipped":[]}
```

## 行为细节

- **数据源**：macOS/BSD 用 `/usr/sbin/lsof -nP -iTCP -sTCP:LISTEN -FpcPnu`（机器可读格式，不解析列宽）；Linux 上找不到 lsof 时回退 `ss -lntp`。补充信息来自 `ps -ww -o pid,etime,pcpu,pmem,user,command` 和 `lsof -a -p … -d cwd`。
- **等待不能用 `rex.sleep`**：它在配置文件定义的 action 里是 `nil`（只有脚本里才有），所以轮询退避改为 spawn `sleep`。这也是之前「关闭端口时报 `attempt to call a non-function object`」的原因。
- **只列出自己进程**：按 uid 过滤，root 的守护进程（`ControlCenter` 占 5000/7000、`rapportd` 等）不会出现，也杀不掉。想看全部把 `ports.lua` 顶部 `M.all_users` 改成 `true`。
- **去重**：同一进程同一端口绑了 `127.0.0.1` 和 `[::1]` 只显示一条，地址合并展示。
- **结束策略**：先 `kill -TERM`，轮询 2 秒；还活着就弹第二次确认，选中的发 `kill -KILL`。
- **保护**：命令行是 `Rex`/`rex` 的进程一律跳过（杀掉会连 Rex 一起没）。`skipped` 里会列出来。
- **权限**：别的用户的进程会以 `failed` 返回，`error` 里是 `Operation not permitted`。

## 测试

逻辑可以脱离 Rex 跑（用 luajit 桩掉 `rex` 表，真实执行 lsof/kill）：

```sh
cd ports
python3 -m http.server 8912 --bind 127.0.0.1 &
python3 fixtures/stubborn_server.py 8914 &   # 忽略 SIGTERM，用来测强杀分支
TEST_PORT=8912 TEST_PORT2=8914 luajit test.lua
```

覆盖：扫描能列出 fixture 端口及其 cwd/命令行/运行时长、TERM 关闭、忽略 TERM 时走 SIGKILL 关闭、关闭后端口不再出现。测试里刻意不提供 `rex.sleep`，与真实的 action 运行环境一致。

## 已知边界

- 端口列表是快照，不自动刷新；关完想再看一次就再按一次。
- 只能看/杀有权限的进程（同 uid），sudo 启动的服务需要你自己 sudo kill。
- 命令面板最多 2000 条，端口数量远达不到。
- Rex 自带 `com.superlogical.terminal.ports` 块方法，能精确告诉你「这个端口是哪个 Rex 标签页里的程序开的」，还会发 `ports_changed` 事件。要做「只看 Rex 里跑的服务 / 实时刷新」可以从它取值，但那样会漏掉 Rex 之外的进程（比如 IDE、Docker、别的终端），所以这版用系统级 lsof 做全量。
