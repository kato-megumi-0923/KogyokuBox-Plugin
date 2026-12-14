# KogyokuBox-Plugin · 插件开发与发版必读

## 1. 语言与版本控制
- 所有回复、注释、commit message 均使用**简体中文**。
- 未经用户明确要求，只做本地 `git commit`，**不要执行 `git push`**，也不要创建/推送 GitHub Release。

## 2. 正式版本号与打包规范（必读）
当前基线版本为 `0.1.1`。采用**纯数字三段 / 四段式**版本号，从版本号段数即可直接判断本次发布类型：

- **功能更新版本（3 段数字：`主.次.功能`）**：在当前功能位（第 3 位）**`+1`**，不带第 4 位。
  - 示例：`0.1.1` → `0.1.2` → `0.1.3`
  - 若当前处于修复版本（如 `0.1.1.2`），下次新增功能时回到前 3 位并让第 3 位 `+1`（即 `0.1.2`）。
- **修复版本（4 段数字：`主.次.功能.修复`）**：在当前 3 段版本后追加第 4 位数字，从 **`1`** 开始递增。
  - 示例：`0.1.1` 的第 1 次修复为 `0.1.1.1`，第 2 次修复为 `0.1.1.2`。
- **快速判断规则（供 Agent 识别）**：
  - 看到 **3 段**（`x.y.z`）→ **功能更新版本**。
  - 看到 **4 段**（`x.y.z.p`）→ **修复（Patch）版本**。
- **打包前同步清单**：
  1. 更新 `manifest.json` 中的 `"version"` 字段为目标版本号。
  2. 在 `CHANGELOG.md` 顶部新增对应版本条目（格式：`## <版本号> · <YYYYMMDD>`）。
  3. 打包脚本 `build.ps1` 会将 `manifest.json` 的 `version` 写入 `release.json`，并支持 `## x.y.z · YYYYMMDD` 与 `## x.y.z.p · YYYYMMDD` 两种格式的 `CHANGELOG.md` 标题日期替换与历史折叠。
  4. 执行 `.\build.ps1` 生成 `build\KogyokuPetPlugin-<version>-windows-amd64.zip`。

## 3. 测试与热重载
- 修改 Go 或 Lua 代码后，至少运行 `go test ./...` 确认全量测试通过。
- 日常开发调试无需重启游戏，可将更新后的 Lua 文件同步至 `%LOCALAPPDATA%\KogyokuBox\plugins\pets\live\runtime\mods\<mod_id>\`，再把 `live\runtime\enabled.ini` 对应项暂改为 `0` 等待 `>0.5s` 后改回 `1`，即可触发 `bootstrap.lua` 热重载。
