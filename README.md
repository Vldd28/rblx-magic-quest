# Wizard game

A Roblox wizard-school game: pick up a wand, ready a spell by typing or saying its incantation, click to cast. Players duel with criticals, mid-air spell clashes and beam struggles.

## How this project is set up

- **The place lives on Roblox.** Everyone works in the same place with **Team Create**. The map, wands, wand stands, training dummy and lighting are only in the place. Roblox keeps their version history (File ⟩ Version History).
- **The code lives in Git too.** Studio's **Script Sync** mirrors the code folders to `src/`, and this repository tracks them.

| Synced in Studio | Synced to | Files end up in | What's in it |
| --- | --- | --- | --- |
| `ServerScriptService` | `src/server` | `src/server/ServerScriptService/Server/` | Server scripts: `SpellService`, `WandStands`, `TrainingDummies` |
| `ReplicatedStorage.Client` | `src/client` | `src/client/Client/` | Client scripts: `SpellClient`, `SpellEffects`, `HealthBars` |
| `ReplicatedStorage.Magic` | `src/shared` | `src/shared/Magic/` | `SpellBook`: every spell's settings and the combat rules |

File names show the script type: `.server.luau` = server Script, `.client.luau` = Script with RunContext Client, `.luau` = ModuleScript.

Client code is in `ReplicatedStorage` as Scripts with **RunContext = Client** (Roblox's recommended setup; LocalScripts under StarterPlayer can't be synced). New client scripts must be a Script with RunContext set to Client, not a LocalScript.

These three Studio folders must contain **only scripts and folders**. Script Sync ignores anything else, so other objects there aren't saved to Git and can be lost. The remote events are created by `SpellService` when the server starts, which is why they aren't stored in `Magic`. Scripts in these folders also shouldn't have attributes or tags.

## Setting up (each developer, once)

1. Clone this repository.
2. Open the place in Studio from the Roblox start page (it's shared with you through Team Create).
3. For each row in the table above: in the Explorer, right-click the instance in the first column ⟩ **Script Sync** ⟩ **Sync with Directory…** and pick the folder in the second column of your clone. If Studio asks whether to keep Studio's or the disk's version, the code in the place is the latest unless you know otherwise.
4. Recommended: open the clone in VS Code and install the recommended extensions it suggests, plus the [Luau Language Server Companion](https://create.roblox.com/store/asset/10913122509/Luau-Language-Server-Companion) Studio plugin for autocomplete.

Studio remembers the sync and resumes it each time you open the place.

## Day-to-day

- Edit code in Studio or in your editor. Script Sync keeps both sides the same, and Team Create shares Studio changes with the other developer straight away.
- **Don't both edit the same script at the same time.** Script Sync can overwrite one person's changes with the other's. Say who's working on what.
- Pull before you commit (`git pull`), then commit your own work with a clear message and push. When the other developer's changes have already reached your disk through Studio, they merge cleanly.
- Git is for history, backup and review. The live place is what players get, so merging a branch in Git doesn't change the place by itself.

## Adding things

- **A spell:** add an entry to `src/shared/Magic/SpellBook.luau`. A new kind of spell also needs code in `SpellService` (server) and its visuals in `SpellEffects` (client); comments at the top of each explain where.
- **A wand:** put a Tool in `ServerStorage.Wands` in Studio (tagged `Wand`, with a `Handle` part and an Attachment named `Tip` at the tip), then set a wand stand's `WandName` attribute to the Tool's name. Wands are in the place, not in Git.
