# rex-req

在 Rex 里保存几条接口请求，按快捷键挑一条发出去，响应直接在分屏里打开。省掉「离开终端 → 打开 Postman → 找收藏 → 复制 curl」的往返。

| 动作 | 快捷键 | 说明 |
| --- | --- | --- |
| `HTTP: Send a Saved Request` | `⌥⌘R` | 选一条请求（或先新建），用 curl 发出，响应开在右侧分屏 |
| `HTTP: Manage Saved Requests…` | 命令面板 | 新建 / 编辑 / 复制 / 删除 / 发送 |

```
⌥⌘R
  ＋ 新建请求                                        方法、URL、请求头、body
  查用户                     GET https://api.example.com/users          api.example.com
  建用户                    POST https://api.example.com/users          api.example.com
  带参数                    GET https://api.example.com/users/{id}      api.example.com
```

选中后如果 URL / 请求头 / body 里有 `{名字}`，会逐个弹出输入框（和 snips 的占位符规则一致），例如 `{id}`、`{token}`。

## 请求存在哪

`~/.config/rex/requests.json`，可以直接手改，格式：

```json
{
  "requests": [
    {
      "name": "查用户",
      "method": "GET",
      "url": "https://api.example.com/users/{id}",
      "headers": ["Authorization: Bearer {token}", "Accept: application/json"],
      "body": ""
    }
  ]
}
```

最近发过的那条会自动挪到列表最前。

## 怎么发、怎么看

- 走系统 `curl`（`/usr/bin/curl`，找不到时查 `PATH`），参数：`-sS -L -X METHOD -H … --data-raw …`，请求头每个 `-H`，body 为空就不带。
- 硬超时 30 秒（`--max-time 30`），`rex.exec` 再兜 35 秒；超时或 DNS/连接失败也会把 curl 的报错写进响应面板。
- 响应头写临时文件、body 单独写文件，`http_code` 和 `time_total` 由 curl 的 `-w` 回传；有跳转时只展示最后一跳的状态行和响应头。
- body 是 JSON 且不超过 512 KB 时用 `rex.json` 重新缩进；超过就原样展示，并在底部注明完整 body 的路径。
- 响应面板：右侧 50% 分屏，`less -R` 打开渲染后的文本（没有 less 退回 `cat`），面板标签是 `API 200 · 请求名`。
- 临时文件在 `$TMPDIR/rex-req/`，每发一次写一组 `headers-*.txt`、`body-*.txt`、`response-*.txt`，不自动清理。

## 新建 / 编辑

命令面板里走 `HTTP: Manage Saved Requests…`，或在发送列表顶部选「＋ 新建请求」。字段依次是：名称（留空自动用 `方法 + host + path`）、方法（GET/POST/PUT/PATCH/DELETE/OPTIONS）、URL、请求头、body。

- 请求头一行一个，或用 `;` 分隔多个：`Authorization: Bearer {token}; Accept: application/json`。
- body 单行输入，JSON、`a=1&b=2`、纯文本都行；留空则不带 body。
- Rex 的 `rex.ui.input` 没有多行输入，所以多行 body 建议直接手改 `requests.json`。

## CLI

```sh
rex do req name=查用户            # 按名字发（精确 → 忽略大小写 → 子串），不发就用 picker
rex do req_manage                # 管理面板
```

```json
{"name":"查用户","method":"GET","url":"https://api.example.com/users/42","status":"200","seconds":0.123,"body_bytes":21,"response_file":"/var/folders/…/response-….txt","block_id":"…"}
```

## 安装

在 `~/.config/rex/init.lua` 末尾加：

```lua
dofile(os.getenv("HOME") .. "/person/rex-plugins/req/req.lua")
```

然后 `rex config reload`（或在 Rex 里执行 **Reload Configuration**）。action 注册和 `⌥⌘R` 绑定只在配置文件里生效，用 `rex do` 跑脚本时不会重复绑定。

## 已知边界

- 只支持一种认证方式：手写请求头。没有 cookie 罐、没有环境变量文件、没有 OAuth 刷新。
- body 单行输入；复杂 JSON 建议手改 `requests.json`。
- 不支持文件上传（multipart）、流式响应、WebSocket。
- 响应是一次性的静态文本，要重发就再按一次 `⌥⌘R`。
- 请求里出现 `{名字}` 就会被当占位符，想发字面量花括号请直接手改 curl 或用 `%%7B` 这类编码。

## 测试

```sh
cd req
luajit test.lua
```

64 项：占位符解析、请求头解析、curl argv 拼装（方法/头/body/空 body）、状态行与跳转解析、渲染、JSON 缩进、存储增删改查与置顶、发送流程（picker / CLI 名 / 占位符取消）、curl 失败仍出面版、管理动作新建/编辑/复制/删除/发送。
