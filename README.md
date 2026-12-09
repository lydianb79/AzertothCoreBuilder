# AzerothCore Builder

A native macOS app for building content for **AzerothCore** (World of Warcraft 3.3.5a private servers): create, edit and place creatures, items, quests and game objects — with 3D previews, a 3D world view for placing spawns, SmartAI, dialogs, trainers, patrol paths and more. No more hand-written SQL.

![Dashboard](docs/screenshots/dashboard.png)

## Highlights

| | |
|---|---|
| ![Creature editor](docs/screenshots/creature-editor.png) | ![Item editor](docs/screenshots/item-editor.png) |
| **Editors for every template** — friendly fields, flags, money, references with names, every related table (loot, vendor, models, texts, equipment …), filters and sorting | **Live previews** — in-game style tooltips, quest log pages, nameplates and 3D models |
| ![3D world](docs/screenshots/world-3d.png) | ![Models](docs/screenshots/models.png) |
| **Place spawns in 3D** — terrain with the game's textures, water, buildings, props and the spawns already there; click to place | **3D models** with animations, NPC gear, armor on a mannequin and whole buildings |
| ![SmartAI](docs/screenshots/smartai.png) | ![Quest chain](docs/screenshots/quest-chain.png) |
| **SmartAI editor** — rules as *When → Do → On*, every event, action and target, validation | **Quest chains** as a graph with givers and turn-ins |
| ![World Check](docs/screenshots/world-check.png) | ![Model picker](docs/screenshots/model-picker.png) |
| **World Check** — finds broken references, unreachable quests, stacked spawns and spawns under the ground, with one-click fixes | **Visual pickers** for creature, object and item looks |

## Download & install

1. Download **AzerothCore-Builder.zip** from the [latest release](../../releases/latest) and unzip it.
2. Move **AzerothCore Builder.app** to *Applications*.
3. The app isn't notarized by Apple, so the first time **right-click it → Open → Open**. (If macOS says the app is damaged, run `xattr -dr com.apple.quarantine "/Applications/AzerothCore Builder.app"` once.)

Requires **macOS 15** or newer on an **Apple Silicon** Mac, and an AzerothCore database (MySQL 8). Works with current AzerothCore and older schemas — the editors follow whatever the database contains.

![Connect](docs/screenshots/connect.png)

### Connecting (Docker install)

Host `127.0.0.1`, port `3306`, user `root`, password = `DOCKER_DB_ROOT_PASSWORD` from your `.env` (default `password`). World DB `acore_world`, characters DB `acore_characters`. Passwords are saved with the connection profile in the app's preferences.

### Recommended: your WoW client (Settings → Client Data)

Point the app at your 3.3.5a client folder. It reads the game files directly (read-only, nothing is copied or shared) for icons, spell/zone/faction names, minimaps, 3D models and the 3D world. Without it the editors still work, just without pictures.

### Optional

- **SOAP** (worldserver console) for live `.reload` after saving, the server console and the teleport button:
  ```
  SOAP.Enabled = 1
  SOAP.IP = "0.0.0.0"   # needed inside Docker
  SOAP.Port = 7878
  ```
  Use an account with GM level 3.
- **Server maps folder** (`docker cp ac-worldserver:/azerothcore/env/dist/data/maps ~/Documents/AzerothCore-Maps`) for ground heights in the 2D map.

## Features

### Editing
- **Schema-driven editors**: the app reads the table definitions at runtime, so it works across AzerothCore versions. Unknown columns still appear under *Other Columns*.
- Friendly fields: enum pickers, flag checkboxes, gold/silver/copper, subclass that follows the class, game object `Data0–23` labeled per type, references with names and search.
- Related tables as grids: models, loot, vendor items, quest starters/enders, texts, equipment, spells, resistances, item contents, "dropped by", "sold by", quest texts.
- **SmartAI** editor with all events / actions / targets of current AzerothCore, linked chains, timed action lists, templates and validation.
- **Dialogs** (gossip menus, NPC texts) with an in-game style preview, and **trainers** (current trainer system).
- **Quest Chain** tab: the chain as a graph; edit the current quest's links.
- **Guided wizards** (the + button; Blank is ⌘N): NPCs by role, items by type/quality/item level (stats and prices worked out), quests with giver, objective and rewards.
- **Undo / Redo** (⌘Z / ⇧⌘Z), **Bulk Edit** across filtered records, **quick search ⌘K**.
- Saves run in one transaction with minimal `UPDATE`s; every save goes to the **Change Log** (exportable as SQL).

### Browsing
- Sort by any column; filters per type — creatures by **zone**, level, type, rank, role and script; items by quality, class, subclass, slot and levels; quests by zone, level, type and repeatability; objects by zone and type. Zones are computed from the client's terrain (AzerothCore leaves most spawns' zone empty).

### The world
- **Spawns** on the zone minimap (drag to move), from `.gps` paste, teleport locations or your character's position.
- **3D placement**: move a spawn or add several by clicking the ground or a building floor; facing, height nudges, holiday decorations optional. Heights match the server (median 0.08 yd under existing spawns).
- **Patrol paths** (`waypoint_data` and SmartAI escorts `waypoints`) in 2D or 3D.
- **Teleport** one of your characters to a spawn or 3D spot (SOAP; works for offline characters too).

### Previews
- 3D creatures with all animations, NPC gear (weapons, helmets, shoulders, armor shapes), armor items on a mannequin (race/gender), game objects and buildings with their furniture. Tested against every display in the database.

### Safety & sharing
- **World Check** with one-click fixes (SQL shown first).
- **Stock Diff**: builds a pristine copy of the world database from your `azerothcore-wotlk` source and shows what you changed, per field, with revert.
- **Backups**: world / characters / accounts to `.sql`, restore with a safety backup first (verified: 2.9 million rows come back identical).
- **Module Export**: turns your custom content into a drop-in AzerothCore module (`modules/mod-…/` with idempotent SQL and the required loader stub).

## Build from source

```bash
brew install xcodegen
xcodegen generate
xcodebuild -project AzerothCoreBuilder.xcodeproj -scheme AzerothCoreBuilder -configuration Release -derivedDataPath build/DerivedData build
open "build/DerivedData/Build/Products/Release/AzerothCore Builder.app"
```

No third-party dependencies — the app includes its own MySQL protocol client and readers for the client's MPQ, DBC, BLP, M2, WMO and ADT files.

### Updating the SmartAI tables

`AzerothCoreBuilder/Metadata/SmartGenerated.swift` is generated from AzerothCore's `src/server/game/AI/SmartScripts/SmartScriptMgr.h` with `tools/gen_smart.py` (see its header). Friendly names and parameter types live in `SmartMeta.swift`.

## Notes

World of Warcraft and its assets are © Blizzard Entertainment. This app ships no game files; it reads your own client locally. Not affiliated with Blizzard or the AzerothCore project.
