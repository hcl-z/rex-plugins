# snips — 可搜索的快捷命令

在 Rex 里按 `⌥⌘K` 弹出所有保存过的命令片段，输入几个字就能过滤，回车写进当前终端；要执行就再加一个回车。`⌥⌘L` 打开管理界面，新增、修改、删除都在 Rex 里完成，不用改配置文件。

## 用法

| 入口 | 操作 |
| --- | --- |
| `⌥⌘K` | 搜索并插入（列表第一项是「＋ 新建片段」） |
| `⌥⌘L` | 管理：选中片段后可插入 / 执行 / 编辑 / 删除 |
| 命令面板 | 搜 `Snippets` |
| CLI | `rex do snip`、`rex do snip_manage` |

### 插入与执行

- **插入**（默认）：命令写进 prompt，不自动回车，你确认后再跑。
- **执行**：选中即附带回车，适合 `ll`、`git status` 这种确定安全的。

### 占位符

命令里写 `{name}`，使用时会依次问你填什么：

```
git checkout {branch}
→ 参数 {branch}: feature/x
→ 写成 git checkout feature/x
```

同名占位符只问一次，未填的保持原样。`{` `}` 里的名字限字母、数字、`_`、`-`。

## 存储

`~/.config/rex/snippets.json`，首次保存时创建：

```json
{
  "snippets": [
    { "name": "看端口", "command": "lsof -nP -iTCP -sTCP:LISTEN | grep LISTEN", "mode": "insert" },
    { "name": "最近提交", "command": "git log --oneline -15", "mode": "insert" },
    { "name": "跑 dev", "command": "pnpm dev", "mode": "run" }
  ]
}
```

- `mode` 只有 `insert` 和 `run`，缺省按 `insert` 处理。
- 每次保存先写 `.tmp` 再 `rename`，不会写坏原文件。
- 文件坏了（不是合法 JSON）不会覆盖，日志里给警告，列表按空处理。
- 用手编辑这个文件也可以，Rex 下次读取即生效。

## 行为细节

- **最近使用置顶**：用过的片段会挪到列表最前并落盘，常用命令自然浮上来。
- **过滤**：命令面板的过滤框同时匹配名称和命令全文。
- **写入目标**：当前聚焦的终端；没有终端时会报错提示，不会静默失败。
- **失败可见**：写入失败会让 action 报错（Rex 顶部会显示 could not be completed），不会假装成功。
- **新建即用**：从搜索列表里新建片段后，会立刻接着插入，不用再搜一次。

## 已知边界

- 只支持纯文本，不做选中文本替换、不做变量补全（`$HOME` 由 shell 在执行时展开）。
- 还没有「按项目分组」：所有片段是一个全局列表。
- 不支持多行命令的交互确认；多行命令会原样写入（shell 可能执行第一行后等待）。
- 跨机器共享需要自己同步 `snippets.json`。

## 测试

```sh
cd snips
luajit test.lua                                  # 纯逻辑 + 交互流程（存储打桩）
rex do /Users/clhong/person/rex-plugins/snips/selftest.lua   # 真实 rex.json 的存取往返
```

离线用例覆盖：占位符解析与填充、插入/执行两种模式、取消不写入、新建/编辑/删除、写失败报错、键位绑定。
