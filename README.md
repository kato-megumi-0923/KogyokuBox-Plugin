# KogyokuBox 游戏插件

小玉工具箱（KogyokuBox）的游戏内插件包：一个采集桥 + 一套游戏侧运行时 + 若干可独立启停的模组。安装、更新和模组开关都由小玉「设置 → 插件」负责，用户不需要手动往游戏目录放文件。

- 仓库：<https://github.com/kato-megumi-0923/KogyokuBox-Plugin>
- 插件版本：`0.1.1`
- 协议版本：`1`

## 截图

小玉工具箱整体界面：

![小玉工具箱整体界面](docs/screenshots/1-overview.png)

设置 → 插件页：

![设置 → 插件](docs/screenshots/2-settings-plugins.png)

## 包里有什么

```text
KogyokuPetPlugin.exe          采集桥：与小玉通信，按次执行采集请求
manifest.json                 包清单：id、版本、协议版本、入口、模组列表
runtime/
├─ AzurLuaHost.dll            游戏内 Lua 宿主
├─ xinput1_4.dll              代理：游戏加载后拉起宿主
├─ runtime/bootstrap.lua      宿主启动脚本：发现模组、跑生命周期、同步开关
├─ enabled.ini                模组启停状态（一行一个模组）
├─ loader.ini                 宿主加载设置
└─ mods/
   ├─ kogyoku.petbridge/      装备 / 家园 / 奇波数据采集
   ├─ kibo.hudrange/          特殊奇波超视距雷达
   └─ kibo.aoi/               实体加载范围扩大（可选）
```

三个模组共用同一份宿主和代理，所以合在一个包里发布。安装是整包，启停按模组单独控制。

## 模组

### 装备 / 家园 / 奇波数据采集 `kogyoku.petbridge`

按小玉的请求分批采集当前角色数据，回一份快照：

- 奇波：列表、六维资质、词条、天赋、个体工种、小屋与仓库存放
- 家园 / 道具：背包、种子仓、家园建筑、旱田 / 良田块数、道具详情
- 装备：全部装备实例（`accessories`，逐件的 guid / 装备 id / 品质 / 等级 / 星级 / 装备者，schema 4）
- 果树：已种植果树的星级、成熟时间、水量与 DNA 果实掉落明细（`trees`，schema 3）
- 角色：已拥有角色的 id / 等级 / 星级 / 阶数（`heroes`），供小玉「我的角色」使用

采集按每帧 25ms 时间预算分帧（奇波单批最多 19 只、道具 15 个、装备 25 件），不卡帧。切换角色或场景会取消本次请求并回传错误。采集逻辑演化自作者自己的 [home.inventory](https://github.com/kato-megumi-0923/AzurLua-Mods)。

### 特殊奇波超视距雷达 `kibo.hudrange`

行为参照社区流传的 `kibo.hudrange`（原作者已停更），代码为本仓库独立实现。

- 默认安全脉冲：平时内存保持官方原版 `1225`（35 米，零写入）
- 进图自动扫 3 秒，按 `V` 扫 5 秒，结束后自动恢复原值
- 按 `F9` 切换常驻显示；停用或离开世界立即还原
- 可配置探测范围，默认 `5000` 米
- 只统计 `ServerMap` 中确认有效的特殊奇波，普通 HUD 目标不会进入计数
- 上报最近目标的类型（星彩 / 闪光 / 异色 / 闪光星彩 / 闪光异色）、相机相对方位和距离
- 按 `worldId` 缓存同局坐标，目标被捕获、击杀或失效后自动核销
- 待机时发现新的有效目标，可自动触发一次 5 秒脉冲扫描

配置项：

| 配置 | 默认值 | 说明 |
| --- | --- | --- |
| `range_m` | `5000` | 探测范围，单位米 |
| `pulse_sec` | `5` | 按 `V` 单次扫描持续秒数 |
| `always_on` | `false` | 是否默认常驻；游戏中仍可用 `F9` 切换 |

### 实体加载范围扩大 `kibo.aoi`

可选模组，默认关闭。把游戏的 `AOIRangeScale` 乘以指定倍率，让远处的奇波 / 怪物提前加载，适合配合 5000 米雷达使用。

- 倍率范围 `1.0` ～ `10.0`，默认 `3.0`
- 倍率越高越吃内存和性能
- 正常停用或离开世界时恢复启动前倍率

在小玉「设置 → 插件」里开启后可以实时调整倍率，不需要重启游戏。

## 运行链路

1. 小玉启用插件后拉起采集桥：`KogyokuPetPlugin.exe --runtime-bridge`
2. 桥在 `127.0.0.1` 上随机端口监听，把 `port` 和一次性 `token` 写到
   `%LOCALAPPDATA%\KogyokuBox\plugins\pets\runtime.json`（权限 0600）
3. 小玉刷新时启动一次插件进程，向 stdin 写一行请求：

   ```json
   {"protocol_version":1,"command":"read_pets"}
   ```

4. 插件读取 `runtime.json`，带 `Authorization: Bearer <token>` 请求 `POST /v1/pets`
5. 桥把请求转给游戏侧：采集端 `POST /v1/collector/next` 领任务（空闲 204），完成后 `POST /v1/collector/result` 交回同 ID 结果
6. 插件把结果写到 stdout 并退出：

   ```json
   {"protocol_version":1,"pets_export":{...},"inventory":{...}}
   ```

失败时返回 `error`；采集端尚未接入时返回 `state: "waiting_runtime"`，小玉据此回退读本地 JSON。过期或未知的任务 ID 会被桥拒绝；单次采集超时 15 秒。

桥只监听回环地址，每次会话生成 32 字节随机 token（64 位十六进制）。小玉持有桥的 stdin，关闭它（停用插件或退出小玉）时桥会自行关闭监听、删除 `runtime.json` 并退出；桥被强杀时残留的 `runtime.json` 会在下次启动时探测端口后清理。

## 安装与卸载

由小玉负责，安装到 `%LOCALAPPDATA%\KogyokuBox\plugins\pets\<包 sha256>\`，目录名就是包哈希。游戏目录只写两个文件：`xinput1_4.dll`（日服为 `xinput1_3.dll`）和 `azurlua-bootstrap.ini`；卸载时按安装前记录还原。

## 构建与发布

```powershell
./build.ps1 -ReleaseURL https://github.com/kato-megumi-0923/KogyokuBox-Plugin/releases/download/v0.1.1/KogyokuPetPlugin-0.1.1-windows-amd64.zip
```

产物在 `build/`：ZIP 和 `release.json`（记录包 `url` 与 `sha256`）。

- `mods/*/` 会整体拷进包的 `runtime/mods/`
- `test.lua`、`contract.lua`、`LICENSE` 这类只在本地使用的文件会被跳过
- `enabled.ini` 按 `mods/` 下的目录和每个模组的 `mod.ini` 自动生成，新增模组不用改脚本
- 模组 `mod.ini` 里的 `enabled=false` 会生成默认关闭项

发布时把 ZIP 和 `release.json` 传到同一个 tag 的 Release。小玉通过 `releases/latest/download/release.json` 取清单（请求带时间戳绕 CDN 缓存），校验 SHA-256 后安装。

当前插件版本为 `0.1.1`；若同版本覆盖发布，小玉的插件状态行会显示 `0.1.1(<包哈希前 8 位>)` 以区分。

## 模组开关与热加载

```ini
[mods]
kogyoku.petbridge=1
kibo.hudrange=1
kibo.aoi=0
```

运行时每 0.5 秒调一次 `host.registry()`，宿主会重新发现模组并重读 `enabled.ini`，`bootstrap.lua` 的 `sync()` 对差量执行 `on_stop` / `on_start`。因此游戏内改开关约半秒生效，不需要重启游戏。小玉插件卡片里的开关写的就是这个文件。

每个模组有独立的 `ctx.session`：同一局游戏内重载模组或重开小玉不会丢缓存，退出游戏后清空。

## 开发

```bash
go test ./...                                   # 协议、桥、客户端与采集器契约
cd mods/kogyoku.petbridge && lua test.lua       # 采集器阶段流转、空牧场 / 空图鉴
cd mods/kibo.hudrange && lua test.lua           # 雷达状态机与距离还原
```

仓库不附带 Lua 解释器；找不到 `lua` 时相关用例会跳过，用 `LUA_BIN` 指向解释器即可启用。

`mods/kogyoku.petbridge/contract.lua` 输出一份集合字段全空的快照，Go 侧据此确认数组输出 `[]` 而不是 `{}`，后者会让 `encoding/json` 拒绝整包快照。

模组源码统一放在 `mods/<模组 id>/`，`runtime/` 只放二进制与引导文件。

## 来源与许可

- 采集桥、采集模组：作者自研（演化自作者本人的 `home.inventory`）。
- 雷达模组：行为参照社区流传的 `kibo.hudrange`（原包无作者与许可信息，作者已停更），代码为本仓库独立实现，不含原包代码。
- `runtime/AzurLuaHost.dll`、`runtime/xinput1_4.dll`：来自 [AzurLua](https://github.com/horizon8964/AzurLua) 框架，MIT License，Copyright (c) 2026 horizon8964。分发这些二进制时保留其许可声明，全文见 `THIRD-PARTY-NOTICES.md`。
