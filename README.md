# AzerothCore Builder

A native macOS (SwiftUI) editor for AzerothCore 3.3.5a content: creatures, items, quests and game objects, plus placing them in the world.

## Build & run

```bash
xcodegen generate          # only needed after adding/removing files
open AzerothCoreBuilder.xcodeproj
```

Or from the command line:

```bash
xcodebuild -project AzerothCoreBuilder.xcodeproj -scheme AzerothCoreBuilder -configuration Release -derivedDataPath build/DerivedData build
open "build/DerivedData/Build/Products/Release/AzerothCore Builder.app"
```

Requires macOS 15+. No third-party dependencies (the app includes its own MySQL protocol client).

## Connecting (Docker install)

Host `127.0.0.1`, port `3306`, user `root`, password = `DOCKER_DB_ROOT_PASSWORD` from your `.env` (default `password`).
World DB `acore_world`, characters DB `acore_characters`. Passwords are saved with the connection profile in the app's preferences (no Keychain prompts).

## Features

- **Schema-driven editors**: the app reads `information_schema` at runtime, so it follows schema changes across AzerothCore versions. Columns it doesn't know about still appear under *Other Columns*. Related tables missing from the database are simply hidden.
- Friendly fields: enum pickers, flag checkboxes (NPC flags, unit flags, item flags…), gold/silver/copper money fields, item subclass that follows the class, game object `Data0–23` labeled per type.
- **Browsing**: every list can be sorted by clicking a column header and narrowed with filters: creatures by zone, level, type, rank, role (vendor, trainer, quest giver …) and script; items by quality, class, subclass, slot, item level and required level; quests by zone, level, type and repeatable/daily/weekly; game objects by zone and type. Zones come from the WoW client's terrain, because AzerothCore leaves most spawns' zone empty (needs the client folder; the index builds in a few seconds after connecting).
- Reference fields show the linked name, jump to it on click, and have a search picker.
- Related tables edited as grids: models, loot, vendor items, quest starters/enders, equipment, spells, resistances, item containers, "dropped by", "sold by", quest addon/offer/request text.
- Live previews: an in-game-style item tooltip, a creature nameplate card, and a quest-log page.
- **Placing spawns**: paste `.gps` output, choose a `game_tele` location, use your character's last saved position (optionally runs `.saveall` over SOAP first), or type coordinates. Game object rotations are computed from the orientation.
- New records get the first free ID in your custom range (Settings → Custom IDs). Defaults sit above the highest stock IDs: creatures 200000, items/quests 100000, game objects 500000.
- Saves run in one transaction and use minimal `UPDATE`s. Each save is written to the **Change Log**, which you can export as a `.sql` file for `data/sql/custom/db_world/` or a module's `data/sql/db-world/`.
- **SmartAI editor** (creatures and game objects): rules shown as readable *When → Do → On* cards, linked chains indented, timed action lists, searchable pickers for all 93 events / 179 actions / 37 targets (generated from the current `SmartScriptMgr.h`), typed parameters (spells, creatures, ms timers, flags), quick-start templates, validation with one-click fixes (AIName, missing `creature_text`, broken links), and auto-generated comments. A **Texts** tab edits `creature_text` for the Say action.
- **Dialog editor** (`gossip_menu`, `gossip_menu_option`, `npc_text`): an in-game-style preview you can click through, greeting and option editing, sub-dialogs, vendor/trainer/bank/inn options, costs and confirm boxes, a "SmartAI reaction" button that wires an option to the SmartAI editor, broadcast-text fallback, and "Make Private Copy" for menus shared with other NPCs. New menus start at 100000, new texts at 1000000.
- **Trainer editor** (current system: `creature_default_trainer` → `trainer` → `trainer_spell`; the legacy `npc_trainer` table is no longer read by the core): create a trainer or link an existing one, set type, class and greeting, and edit spells with level, cost, skill and prerequisite spell. Shared trainers are flagged and can be copied. Missing Trainer NPC flags or a missing "Train me" option are detected and can be fixed in one click.
- **Waypoint editor** for both path tables: `waypoint_data` (spawn patrols via `creature_addon.path_id` + Movement = Waypoint, and SmartAI action 232) and `waypoints` (SmartAI escorts, action 53). A top-down canvas draws the path to scale with direction arrows, waits, facing and spawn markers. Drag points to move them, double-click to add one, or add from `.gps` output or a character position. Points can be reordered, inserted, reversed and are always numbered 1…n. Spawns get a **Movement Path** card (Create/Edit Path assigns it and sets Movement = Waypoint), SmartAI path actions get an **Edit Path** button, and the **Paths** sidebar lists every path with what uses it.
- **Safe ID ranges** above all stock data: new spawns from GUID 10,000,000; movement paths use GUID × 10 (else from 60,000,000); escort paths use the creature entry (else from 20,000,000).
- **Module export** (Tools → Module Export): turns your custom content into a drop-in AzerothCore module (`modules/mod-…/`) with idempotent SQL in `data/sql/db-world/` (items, creatures, objects, quests, spawns, paths — including SmartAI, dialogs, trainers, texts, loot and vendor rows), the `src/<name>_loader.cpp` stub AzerothCore needs to load a module, and a README. Shared stock data (stock loot tables, gossip menus, trainers, paths) is referenced but never copied. Re-exporting updates the SQL files, removes stale ones and keeps any code you added to `src/`. Install: copy into `azerothcore-wotlk/modules/`, rebuild (`docker compose up -d --build`), and the DB updater applies the SQL on the next start.
- Optional **SOAP** connection: runs `.reload …` after saving, and gives you a GM console.
- **WoW client lookup** (Settings → Client Data → Choose WoW Folder): reads your 3.3.5a client's MPQ archives directly (read-only, in the client's real load order including custom patches). It shows the **real zone minimap** under waypoint paths and in the Spawns tab (where you can drag spawns on the map), **item and spell icons**, and spell, zone, map and faction names — no DBC export needed.
- **3D model previews** (needs the client), drag to orbit, scroll or pinch to zoom:
  - **Creatures with animations** — every animation the model has (Stand, Walk, Run, attacks, emotes, deaths …) with play/pause, including animations stored in separate `.anim` files. Worn and held items follow the bones.
  - **NPC gear** — weapons and shields from `creature_equip_template` (any model with hands), and for humanoid NPCs the helmet (race/gender model), shoulders, cape and armor shapes (gloves, boots, sleeves, robes, tabard).
  - **Armor items** on a mannequin with a race/gender picker: the armor's texture pieces are composed onto the character skin the way the client does it (works with standard and HD skins); helmets and shoulders attach as models. Weapons and shields show on their own.
  - **Game objects including buildings** (WMO: towers, ships, zeppelins, whole cities) with their decorations (furniture, lamps, crates …: the default set plus the first furnished set).
  - Tested against every display in the database: 21,380 of 21,381 creature displays (all with animations) and 3,026 of 3,028 game object displays that exist in the client render.
- **Stock diff** (sidebar → Stock Diff): the app builds a pristine copy of the world database from your `azerothcore-wotlk` source folder (base SQL plus the updates the core's updater would apply, locale tables skipped) into a separate schema, `acore_world_stock`. It takes about half a minute and never touches your real databases. Then:
  - The **overview** lists changed, deleted and added records for creatures, items, quests, game objects and both spawn tables, and can revert selected ones (recorded in the Change Log).
  - In the editor, changed fields get an orange dot with the stock value in the tooltip (right-click → revert). The header shows "N changed vs stock", and the **Stock Diff** tab lists the field and related-table differences (loot, vendor, …) with per-item revert, *Revert All to Stock* and *Copy Restore SQL*.
  - Works with both the current `creature.id` and the older `creature.id1/id2/id3` spawn schema.
- **3D placement** (Spawns tab → *Place in 3D…*, needs the client): the spot in 3D with the terrain (textured with the minimap), buildings, trees and props from the client's map files, and the creatures and objects already spawned there. Click the ground or a building floor to place, turn with Q/E or the slider, nudge the height, then *Apply Position* and save. Invisible trigger NPCs, collision helpers and holiday-only spawns are hidden (holiday decorations can be switched on). Heights match the server: under 180 existing creature spawns in Goldshire, Stormwind and Ironforge the clicked surface is within 0.08 yards (median).
- **More 3D**: *Add in 3D…* places several new spawns by clicking; the waypoint editor has a **2D map / 3D** switch (points sit on the real ground or building floors); the ground is painted with the game's own terrain textures, with water, lava and slime.
- **Teleport** (needs SOAP): moves one of your characters to a spawn or a 3D spot — via a teleport entry named "ACBuilder" in `game_tele` and `.tele name`, so it also works for offline characters.
- **World Check** (Tools): finds spawns under the ground or floating, stacked spawns, spawns of missing templates, loot/vendor rows for missing items, quests nobody can start or finish, SmartAI without scripts, missing dialogs and creatures without a model — for your custom content or everything — with one-click fixes (SQL shown first, recorded in the Change Log).
- **Visual pickers**: every Display ID field has *Browse…* — a searchable gallery of all creature and object models (rendered) or item icons.
- **Quest Chain** tab: the quests before and after a quest as a graph, with givers and turn-ins; edit the links in place.
- **Bulk Edit…** (above every list): set, add, change by % or switch flags for every record matching the search and filters, with a before/after preview; stock records only when ticked.
- **Quick search ⌘K**: jump to any creature, item, quest, object or page.
- **Guided wizards** (the + button; Blank is ⌘N) for NPCs (role, level, faction, model), items (type, quality, item level — stats and prices worked out) and quests (giver, objective, texts, rewards).
- **Undo / Redo** (⌘Z / ⇧⌘Z) in the record editor, including table rows; typing in a field is one step.
- **Backups** (Tools): back up the world and characters databases (and accounts if you like) to .sql files in a folder you choose — one statement per line, readable and restorable with any MySQL client; the server can keep running. **Restore** replaces the tables from a backup (ours or a mysqldump file), makes a safety backup of the current state first and asks you to type the database name to confirm — stop the worldserver before restoring. Tested: the full world database (308 tables, 2.9 million rows) comes back identical, backup ~30 s, restore ~40 s.
- **Panes open at a size that fits** and remember the width you drag them to; double-click a divider for the default.
- Optional **server maps folder** (`docker cp ac-worldserver:/azerothcore/env/dist/data/maps ~/Documents/AzerothCore-Maps`): new and dragged waypoints/spawns follow the **ground height** outdoors, using the same math as the server. Inside buildings and caves (e.g. Ironforge) the existing height is kept, because the terrain there is the mountain above.
- Optional **DBC folder**: shows spell, zone, map and faction names. Copy it out of Docker with
  `docker cp ac-worldserver:/azerothcore/env/dist/data/dbc ~/Documents/AzerothCore-DBC`.

### Enabling SOAP (worldserver.conf)

```
SOAP.Enabled = 1
SOAP.IP = "0.0.0.0"   # needed inside Docker
SOAP.Port = 7878
```

Use an account with GM level 3.

## Ideas for next steps


## Updating the SmartAI tables

`AzerothCoreBuilder/Metadata/SmartGenerated.swift` is generated from AzerothCore's `src/server/game/AI/SmartScripts/SmartScriptMgr.h`.
When AzerothCore adds new events or actions, regenerate it with `tools/gen_smart.py` (see the script's header comment). Friendly names and parameter types live in `SmartMeta.swift`.
