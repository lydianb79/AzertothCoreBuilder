# AzerothCore Builder

A native macOS app for building content for **AzerothCore** (World of Warcraft 3.3.5a private servers): create, edit and place creatures, items, quests and game objects — with 3D previews, a 3D world view for placing spawns, SmartAI, dialogs, conditions, spells, talents, professions, races & classes, events, dungeons, achievements, mounts and pets, flight paths, factions, sounds, a questline planner, a live server dashboard and server log reader, and a builder for the client patch your players need for custom icons, looks, spells, mounts and achievements. Keep it all in a git project and deploy it from your test server to your live one. No more hand-written SQL.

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
| **World Check** — finds broken references, unreachable quests, broken quest chains, unknown spells, stacked spawns and spawns under the ground, with one-click fixes | **Visual pickers** for creature, object and item looks |
| ![Spells](docs/screenshots/spells.png) | ![Talents](docs/screenshots/talents.png) |
| **Spells** — every spell from your client with its tooltip, effects and where it's used; edit the server tables (procs, scaling, linked spells …) or make **custom spells** | **Talent trees** of every class and hunter pet, like the in-game frame |
| ![Skills & professions](docs/screenshots/skills.png) | ![Races & classes](docs/screenshots/races-classes.png) |
| **Professions** — recipes with skill colours, reagents and trainers; edit trainer lists and create recipe items | **Races & classes** — start locations, outfits, action bars, stats, XP, and new race/class combinations |
| ![Conditions](docs/screenshots/conditions.png) | ![Loot simulator](docs/screenshots/loot-simulator.png) |
| **Conditions** in plain sentences ("The player has turned in …"), with OR alternatives and pickers | **Loot simulator** — real drop rates (shared loot included), setup warnings and target rates |
| ![Quest map](docs/screenshots/quest-map.png) | ![Abilities](docs/screenshots/abilities.png) |
| **Quest map** — givers, turn-ins, objectives, drop sources and quest areas | **Creature abilities** — what an NPC casts and when, with a combat timeline |
| ![Events](docs/screenshots/events.png) | ![Area triggers](docs/screenshots/area-triggers.png) |
| **Events & holidays** — a 90-day calendar, schedules, and the spawns and quests that come with each event | **Area triggers on the map** — portals, inns, quest spots and scripts; drag to move, or add new ones |
| ![Dungeons & raids](docs/screenshots/instances.png) | ![Achievements](docs/screenshots/achievements.png) |
| **Dungeons & raids** — entrances, bosses, heroic versions and entry requirements on one page | **Achievements & titles** — criteria, rewards, and your own achievements and titles |
| ![Characters](docs/screenshots/characters.png) | ![Live server](docs/screenshots/live-server.png) |
| **Character inspector** — gear, bags, quests and mail; revive, mail items or gold, rename, kick | **Server dashboard** — who is online, announcements, mail to everyone, save and restart |
| ![Questline planner](docs/screenshots/questline-planner.png) | ![Flight paths](docs/screenshots/flight-paths.png) |
| **Questline planner** — put the NPCs on the map, add the quests in order, and create NPCs, spawns, quests, quest items and the chain in one step | **Flight paths** — new flight points, routes flown above the terrain, and flight masters |
| ![Factions](docs/screenshots/factions.png) | ![Sounds](docs/screenshots/sounds.png) |
| **Factions & reputation** — who gives reputation (kills, quests), rates, spillover and new factions | **Sounds** — every game sound, playable, with a picker in NPC texts and scripts |
| ![Server log](docs/screenshots/server-log.png) | |
| **Server log** — the worldserver's complaints about your data, grouped and linked to the records | |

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

- **SOAP** (worldserver console) for live `.reload` after saving, the server console, teleporting and **Test in Game** (mail an item to your character, go to a spawn or quest giver):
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
- **Undo / Redo** (⌘Z / ⇧⌘Z), **Bulk Edit** across filtered records, **quick search ⌘K**, **Compare with…** (two records field by field).
- Item references everywhere show the **icon, quality colour and in-game tooltip**; creatures and quests show tooltips too.
- **Item Sources** tab: drops (also through shared loot), vendors, quests, containers, gathering, processing, fishing and recipes.
- **Vendor** tab with gold prices and extended costs (honor, arena points, tokens) and a picker for them.
- **Loot simulator** on every loot table, with warnings for groups over 100 % and items that can never drop, and a target-rate helper.
- **Abilities** tab for creatures (SmartAI casts with a combat timeline), **Map** tab for quests, **Translations** tab (all `*_locale` tables, English side by side).
- **Conditions** page and tab: every condition set as sentences, guided "only if…" shortcuts.
- Saves run in one transaction with minimal `UPDATE`s; every save goes to the **Change Log** (exportable as SQL) and **can be undone later** — the log keeps the data as it was before.

### Browsing
- Sort by any column; filters per type — creatures by **zone**, level, type, rank, role and script; items by quality, class, subclass, slot and levels; quests by zone, level, type and repeatability; objects by zone and type. Zones are computed from the client's terrain (AzerothCore leaves most spawns' zone empty).

### Spells, skills, races & classes
- **Spells** read from your client: search ~50,000 spells, tooltips with the real numbers, effects, ranks, trainers, items, creatures and quests using them, and the server-side tables (`spell_proc`, `spell_bonus_data`, `spell_linked_spell`, cooldown overrides, …).
- **Custom spells**: copy any spell and change texts, icon, school, cast time, cooldown, range, duration, cost and effects with a live tooltip — saved to `spell_dbc` and the client patch. A spell picker with icons replaces raw spell IDs everywhere.
- **Talents** of every class and pet family; **skills & professions** with recipes, trainers (edit what a trainer teaches) and recipe items.
- **Races & classes**: which combinations the server and client allow, start location on the map, start outfit, action bars, starting skills and spells, base stats and XP tables — and **new race/class combinations** (like Orc Paladin) set up on the server and in the client patch.
- **Item sets**: pieces and set bonuses, new sets included.
- **Mounts & pets wizard**: start from any mount or companion, give it a name, speed, quality and price, optionally recolour its skin — the app makes the creature, the spell, the item that teaches it and the spellbook entry (Mounts / Companions tab).
- **Achievements & titles**: browse the game's achievements with their criteria, give rewards (titles, items by mail), and create your own achievements (kill, quest, explore, loot, reputation …) and titles.

### Questlines, flight paths, factions & sounds
- **Questline planner**: sketch a storyline on the zone map — quest givers, where to kill, collect or go, who to talk to — and create everything in one undoable step: new NPCs and their spawns, the quests linked in order, new quest items with drop chances, and explore spots (area triggers in the client patch). Running it again creates nothing twice.
- **Flight paths**: flight points and routes on the continent map; add a point (Alliance, Horde or both), connect it to another point and the route is flown above the terrain with a price by distance; drag waypoints around mountains; create a flight master next to it. Saved to the server and the client patch.
- **Factions & reputation**: factions grouped like the in-game reputation window; which creatures give reputation on kill and which quests reward it (add or remove them), reputation rates and spillover; new factions with name, description, starting rank and how their creatures treat players.
- **Sounds**: search and play all of the client's sounds, see which NPC texts and scripts use one; sound fields in creature texts and SmartAI "Play Sound" get a play button and a picker.

### Events, dungeons & the live server
- **Events & holidays**: every `game_event` on a 90-day calendar; schedules, start/stop now, the creatures and objects that appear (or vanish) during an event, and seasonal quests.
- **Dungeons & raids**: entrances, bosses in order with their kill credit, elites and their heroic versions (one click creates a heroic copy), instance settings and entry requirements (level, item level, quests, items, achievements).
- **Area triggers**: shown on the zone map by kind (teleport, inn, quest, script), dragged to move, created new; sent to the server and the client patch.
- **Global text search** across creature, item, quest, gossip and broadcast texts (and more), with replace.
- **Server dashboard** (SOAP): online players, announcements and notifications, mail to all, save and restart.
- **Server log**: reads the worldserver's log (or pasted text) and lists what it complains about — spawns of creatures that don't exist, quests that can't be done, unknown spells — grouped and linked to the records, with one-click removal of broken spawns.
- **Character inspector**: equipment, bags, quest log, mail and home location of any character, with revive, teleport home, mail an item or gold, rename at login, reset talents and kick.

### The client patch
New icons, item looks, spells, item sets, start outfits, race/class combinations, area triggers, creature looks, mounts, achievements, titles, flight paths and factions need files in the players' game client. The **Client Patch** page builds them into one `patch-X.MPQ`:
- import your own images as icons; create item looks by recolouring or replacing the textures of an existing look, with a 3D preview rendered from the patch itself;
- **Install in My Client** to try it, **Build Patch…** to share it (players copy it into `World of Warcraft/Data`);
- existing custom patches are respected (their looks are kept; new IDs start above theirs);
- **versions**: every build that changes something becomes a new version with your "what's new" notes; the app warns when the patch has changes your players don't have yet, and exports the notes for players.

The app writes MPQ archives, DBC tables and BLP textures itself and checks them by reading them back.

### The world
- **Spawns** on the zone minimap (drag to move), from `.gps` paste, teleport locations or your character's position.
- **Placement**: pick the rough spot on the zone map, then the exact one in 3D — move a spawn or add several by clicking the ground or a building floor; fly around with **WASD** (R / F up and down, Shift faster); facing, height nudges, holiday decorations optional. Heights match the server (median 0.08 yd under existing spawns).
- **Patrol paths** (`waypoint_data` and SmartAI escorts `waypoints`) in 2D or 3D.
- **Teleport** one of your characters to a spawn or 3D spot (SOAP; works for offline characters too).

### Previews
- 3D creatures with all animations, NPC gear (weapons, helmets, shoulders, armor shapes), armor items on a mannequin (race/gender), game objects and buildings with their furniture. Tested against every display in the database.

### Safety & sharing
- **World Check** with one-click fixes (SQL shown first): broken references, empty shared loot, loot groups over 100 %, broken quest chains, missing quest givers, spells unknown to the client, conditions about missing quests or items, stacked spawns, spawns under the ground.
- **Undo saved changes** from the Change Log, days later.
- **Stock Diff**: builds a pristine copy of the world database from your `azerothcore-wotlk` source and shows what you changed, per field, with revert.
- **Backups**: world / characters / accounts to `.sql`, restore with a safety backup first (verified: 2.9 million rows come back identical).
- **Module Export**: turns your custom content into a drop-in AzerothCore module (`modules/mod-…/` with idempotent SQL and the required loader stub).
- **Project mode**: keeps your work in a folder with a git history — every saved change as SQL, the module and the client patch project — with snapshots and a history view. **Deploy** sends the changes another server doesn't have yet (for example from test to live), in order, and remembers what each server got. Snapshots need git (Xcode Command Line Tools).

## Build from source

```bash
brew install xcodegen
xcodegen generate
xcodebuild -project AzerothCoreBuilder.xcodeproj -scheme AzerothCoreBuilder -configuration Release -derivedDataPath build/DerivedData build
open "build/DerivedData/Build/Products/Release/AzerothCore Builder.app"
```

No third-party dependencies — the app includes its own MySQL protocol client, readers for the client's MPQ, DBC, BLP, M2, WMO and ADT files, and writers for MPQ, DBC and BLP (client patches).

### Updating the SmartAI tables

`AzerothCoreBuilder/Metadata/SmartGenerated.swift` is generated from AzerothCore's `src/server/game/AI/SmartScripts/SmartScriptMgr.h` with `tools/gen_smart.py` (see its header). Friendly names and parameter types live in `SmartMeta.swift`.

## Notes

World of Warcraft and its assets are © Blizzard Entertainment. This app ships no game files; it reads your own client locally. Not affiliated with Blizzard or the AzerothCore project.
