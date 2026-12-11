# KogyokuBox Game Plugin

**English** | [简体中文](README.zh-CN.md)

The official companion plugin bundle for [KogyokuBox](https://github.com/kato-megumi-0923/KogyokuBox), providing real-time game data sync and optional in-game utility mods.

> [!IMPORTANT]
> **No manual file copying or extraction required!**  
> Installation, updates, per-mod toggles, and clean uninstallation are all handled directly inside KogyokuBox under **Settings → Plugins (Experimental)**.

---

## Screenshots

KogyokuBox overview:

![KogyokuBox Overview](docs/screenshots/1-overview.png)

Settings → Plugins:

![Settings → Plugins](docs/screenshots/2-settings-plugins.png)

---

## Included Mods & Features

All mods are bundled in a single package and can be toggled independently at runtime (changes take effect within ~0.5s without restarting the game):

### 1. Live Data Collector `kogyoku.petbridge`

Syncs live in-game data to KogyokuBox for browsing and loadout analysis:

- **Kibos**: Full Kibo list, 6-stat IVs, traits, talents, work skills, and cabin/storage locations
- **Characters**: Owned character IDs, levels, star ranks, and ascension stages (for **My Characters**)
- **Homestead & Items**: Bag items, seed storage, homestead buildings, dry/fertile field counts, and item details
- **Equipment & Fruit Trees**: Gear instances (quality, level, stars, wearer) and planted fruit tree stars, maturity timers, water levels, and DNA fruit drops

> Collection is frame-budgeted to avoid stuttering and runs only when requested. Both CN and JP clients are automatically supported.

### 2. Long-Range Special Kibo Radar `kibo.hudrange`

Keeps the default view distance untouched during idle play and uses pulse scans to detect special Kibos (Shiny / Variant / Star-Colored) across the map, showing the nearest target's type, direction, and distance:

- **Auto & Hotkeys**:
  - Auto-scans for **3 seconds** upon entering the open world
  - Press **`V`** for a **5-second** pulse scan (automatically restores default distance afterward)
  - Press **`F9`** to toggle persistent radar display (auto-restores when disabled or leaving the world)
- **Settings** (adjustable directly inside KogyokuBox):
  - `range_m`: Detection range in meters (default `5000`)
  - `pulse_sec`: Pulse duration when pressing `V` (default `5`)
  - `always_on`: Start with persistent display enabled (default `false`)

### 3. Entity Load Range Expansion `kibo.aoi` (Optional, Off by Default)

Works alongside the 5000m radar by loading distant Kibos and monsters earlier. The scale multiplier can be adjusted live in KogyokuBox without restarting the game:

- **Scale Range**: `1.0` – `10.0` (default `3.0`)
- **Note**: Higher multipliers increase memory and CPU/GPU usage; default range is restored automatically when disabled or leaving the world.

---

## Installation & Usage

### Online One-Click Install (Recommended)

1. Open **KogyokuBox** and go to **Settings → Plugins (Experimental)**.
2. Click to download and install the plugin bundle.
3. Select your *Azur Promilia* game installation folder.
4. Turn on the plugin master switch, enable the mods you want, and launch the game into the open world.

### Local ZIP Import (If GitHub Is Slow)

1. Download `KogyokuPetPlugin-xxx-windows-amd64.zip` from [Releases](https://github.com/kato-megumi-0923/KogyokuBox-Plugin/releases/latest) (do not extract it).
2. In KogyokuBox under **Settings → Plugins (Experimental)**, choose **Local Import** and select the `.zip` file to install or upgrade.

---

## FAQ

<details>
<summary>1. Does it support the JP client? Do I need to rename xinput1_4.dll manually?</summary>

- **Yes, JP is fully supported**, and **no manual DLL renaming is needed**.
- Once you select your JP client directory in KogyokuBox, it automatically installs the appropriate loader (`xinput1_3.dll` for JP, `xinput1_4.dll` for CN).

</details>

<details>
<summary>2. What if I restart KogyokuBox while the game is already running?</summary>

- As long as the plugin is installed and enabled, you can open or restart KogyokuBox anytime and re-enable the switch in **Settings → Plugins (Experimental)** to reconnect without restarting the game.

</details>

<details>
<summary>3. How do I uninstall cleanly without leaving files in the game folder?</summary>

- Click Uninstall in KogyokuBox under **Settings → Plugins (Experimental)**. KogyokuBox automatically removes the injected loader files and restores your game folder based on its install record.

</details>

---

## Credits & License

- **Data Collector**: Original implementation evolved from [home.inventory](https://github.com/kato-megumi-0923/AzurLua-Mods).
- **Long-Range Radar**: Behavior modeled after the community `kibo.hudrange` mod, cleanly re-implemented in this repository.
- **Third-Party Runtime**: `AzurLuaHost.dll` and `xinput1_4.dll` are from [AzurLua](https://github.com/horizon8964/AzurLua) (MIT License, Copyright (c) 2026 horizon8964). See [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md) for the full notice.
