# 数据采集插件

独立插件工程：提供小玉工具箱「设置 → 插件」里安装的采集组件，以及游戏内使用的 Lua 采集器。

小玉每次点击「刷新」时启动一次插件，并向 stdin 写入一行 JSON。

```json
{"protocol_version":1,"command":"read_pets"}
```

插件在 stdout 返回一行 JSON 并退出。成功时，`pets_export` 沿用小玉的奇波快照结构。失败时返回 `error` 字段；采集端尚未接入时返回 `state: "waiting_runtime"`，小玉据此回退读取本地 JSON。

```json
{"protocol_version":1,"pets_export":{"total_pets":0,"pets":[]}}
```

## 构建与发布

运行 `./build.ps1` 构建 Windows x64 ZIP。ZIP 顶层只包含 `manifest.json` 和 `KogyokuPetPlugin.exe`，小玉的安装器按这两个文件名校验。

发布时在插件仓库上传 ZIP，再上传包含 ZIP 下载地址 `url` 和包 `sha256` 的 `release.json`，供小玉应用内安装使用。`build.ps1` 最后一行会打印 ZIP 的 SHA-256，`release.json` 里填这个值。

## 运行链路

1. 插件 EXE 从 `%LOCALAPPDATA%\KogyokuBox\plugins\pets\runtime.json` 读取本机桥的 `port` 和 `token`。
2. 向 `POST /v1/pets` 发送上述请求，通过 `Authorization: Bearer <token>` 传递会话凭据。
3. 桥把请求交给游戏侧采集端；采集端通过 `POST /v1/collector/next` 领任务（空闲返回 204，有任务返回 `{"id":1}`），完成后向 `POST /v1/collector/result` 提交同 ID 的结果。过期或未知 ID 的回包会被拒绝。
4. 采集端失败或超时（15 秒）时，桥回传错误，小玉保留上一次的数据。

桥只监听 `127.0.0.1`，每次会话生成随机 32 字节并表示为 64 位十六进制字符串作为 token；配置文件的权限是 0600。

### 采集桥的生命周期

小玉启用插件后会自己启动采集桥，不需要用户手动运行：

```text
KogyokuPetPlugin.exe --runtime-bridge
```

小玉持有桥的 stdin 管道，关闭它（停用插件或退出小玉）时桥会自行关闭监听、删除 `runtime.json` 并退出。桥被强制结束时 `runtime.json` 会残留，小玉下次启动会先探测端口，确认无人监听后清掉再启动。

开发时也可以自己启动：`--runtime-bridge` 会在正常退出时移除配置文件。若提示「上次退出后留下了运行时配置」，说明有残留文件或已有一个桥在运行。

## 游戏侧采集器

游戏侧模组源码统一放在 `mods/<模组 id>/`，采集模组是 `mods/kogyoku.petbridge/`，沿用 `home.inventory` 的奇波初始化、分批采集（每帧 60 只）和快照组装，保留该部分的 MIT 许可。

`mod.lua` 接入 AzurLua 模组的启动、tick 和停止回调，从 `ctx.pet_bridge` 领取请求并回传结果。本地 AzurLua 原型（`runtime/bootstrap.lua`、`native/pet_bridge.hpp`）已经提供这个接口；发布版 AzurLua 尚未包含，因此 `mod.ini` 默认 `enabled=false`，模组在缺少接口时报告 `waiting_bridge` 而不执行采集。

采集期间切换角色或场景会取消本次请求；失败时会执行一次清理脚本并把错误回传给小玉。

## 测试

```bash
go test ./...            # 协议、桥、客户端与采集器契约
cd mods/kogyoku.petbridge && lua test.lua   # 采集器阶段流转、空牧场/空图鉴
```

仓库不附带 Lua 解释器。`go test` 中涉及采集器的用例在找不到 `lua` 时会跳过，设置 `LUA_BIN` 指向解释器即可启用：

```bash
LUA_BIN=/path/to/lua go test ./...
```

`mods/kogyoku.petbridge/contract.lua` 会输出一份所有集合字段为空的快照，Go 侧据此确认数组字段输出 `[]` 而不是 `{}`——后者会让 `encoding/json` 拒绝整包快照。
