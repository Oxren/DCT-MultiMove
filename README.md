# Multi Move

Select several items in **DataCenter Tycoon** and move them all at once. Built on [DCT ModKit](https://github.com/MajinBarx/DCTModKit).

> Unofficial community project. Not affiliated with or endorsed by the developer of DataCenter Tycoon.

**[Download v1.1.0](../../releases/tag/MultiMove-v1.1.0)**

## Features

- **Multi select** items with **Q**
- **Group move** with the game's normal **G** move
- **Live preview:** selected items follow your aim and rotate with the group
- **Sell the whole selection** with one confirmation (**Hold X**)
- **Select behind walls** with **Shift + Q**
- **Guide page** in the Company menu, right below the Codex
- **Level-based limit:** 5 items at level 1, one more every level
- A hint beside the crosshair shows how many you've selected
- **Change the select key:** in the ModRack Launcher under **My mods > Multi Move**, or on the MultiMove page in the Company menu

## Controls

| Key | Action |
|---|---|
| **Q** | Select or unselect an item |
| **Shift + Q** | Select or unselect an item behind a wall |
| **G** | Move the group (press it on a selected item) |
| **Hold X** | Sell the whole selection (asks once) |
| **Right click** | Clear the selection |

**Q** is only the default: pick another key in the launcher (it is saved in `DCTMods\MultiMove\config.json` as `select_key`) or on the MultiMove page in the Company menu. The game itself uses **Q** for *Straighten / route*, so with Q as the select key both things happen on the same press.

## How to use

1. Look at an item and press **Q**.
2. Repeat for the other items.
3. Press **G** on one of the selected items.
4. Aim, rotate and place it. The others come with it.

## Install

1. Install [DCT ModKit](https://github.com/MajinBarx/DCTModKit#installation) 0.6.1 or newer (includes UE4SS setup).
2. Download `MultiMove-v1.1.0.zip` from the release.
3. Extract it into `DataCenter Tycoon\DCTMods\`, so that `DCTMods\MultiMove\mod.json` exists.
4. Restart the game.

## Good to know

- **Back up your save first.** This is a beta and there is no undo.
- Items that don't fit stay where they were.
- Wall-mounted or snapped items may not move.
- Only items the game itself can move can be selected.
- Big groups may take a moment to land.
- In multiplayer, only the host can use it.

## Found a bug?

Open an issue, describe what happened and attach `UE4SS.log` from `AITycoon\Binaries\Win64\ue4ss\`.
