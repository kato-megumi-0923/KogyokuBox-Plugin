# KogyokuBox-Plugin · 插件开发与发版必读

## 1. 语言与版本控制
- 所有回复、注释、commit message 均使用**简体中文**。
- 未经用户明确要求，只做本地 `git commit`，**不要执行 `git push`**，也不要创建/推送 GitHub Release。

## 2. 正式版本号与打包规范（必读）
当前已发布版本为 `0.1.1.1`（历史四段修复版），后续统一采用**标准三段纯数字（`主.次.修`）**版本号（下次发版从 `0.1.2` 起递增），与小玉工具箱本体保持一致：

- **大型更新（第 2 位 `+1`，末位归零：`0.1.1` → `0.2.0`）**：插件底层架构/宿主运行时大改版、新增独立重量级模组或协议升级等里程碑改动。
- **日常发版（第 3 位 `+1`：`0.1.1` → `0.1.2` → `0.1.3`）**：无论新增功能还是修复问题，只要发版就 **`+0.0.1`**。
- **更新触发规则**：小玉通过 `release.json` 的 `version` 严格按版本号递增判断是否需要更新，同版本号不触发更新；因此每次需要推给用户升级的发版都必须递增版本号。
- **打包前同步清单**：
  1. 更新 `manifest.json` 中的 `"version"` 字段为目标版本号。
  2. 在 `CHANGELOG.md` 顶部新增对应版本条目（格式：`## <版本号> · <YYYYMMDD>`）。
  3. 打包脚本 `build.ps1` 会将 `manifest.json` 的 `version` 写入 `release.json`，并自动更新 `CHANGELOG.md` 顶部日期及折叠历史版本。
  4. 执行 `.\build.ps1` 生成 `build\KogyokuPetPlugin-<version>-windows-amd64.zip`。

## 3. 测试与热重载
- 修改 Go 或 Lua 代码后，至少运行 `go test ./...` 确认全量测试通过。
- 日常开发调试无需重启游戏，可将更新后的 Lua 文件同步至 `%LOCALAPPDATA%\KogyokuBox\plugins\pets\live\runtime\mods\<mod_id>\`，再把 `live\runtime\enabled.ini` 对应项暂改为 `0` 等待 `>0.5s` 后改回 `1`，即可触发 `bootstrap.lua` 热重载。
