# DecoDrop

A lightweight Elder Scrolls Online (ESO) addon that places all furnishings from your inventory (`BAG_BACKPACK`) into your current house with a single configurable hotkey or slash command. Zero required dependencies.

## Files

- `DecoDrop.txt` — ESO addon manifest
- `DecoDrop.lua` — Inventory scanner, Housing Editor placement loop, slash commands, and optional `LibAddonMenu-2.0` settings panel
- `Bindings.xml` — Registers the configurable hotkey in ESO's Controls menu

## Installation

Copy the `DecoDrop` folder into your ESO AddOns folder:

```text
Documents\Elder Scrolls Online\live\AddOns\DecoDrop\
```

Make sure `DecoDrop.txt`, `DecoDrop.lua`, and `Bindings.xml` sit directly inside that `DecoDrop` folder (not nested inside an extra subfolder).

In ESO, enable **DecoDrop** in the **Add-Ons** menu (check **Allow out of date add-ons** if a new ESO patch bumps the API version before you update `## APIVersion` in `DecoDrop.txt`).

## Hotkey Setup

1. Press **Esc** → **Controls** → **Keybindings**.
2. Scroll down to the **DecoDrop** section.
3. Bind **Place All Inventory Furnishings** to any key or combination not already used by Inventory shortcuts (good choices: `F9`, `Ctrl+P`, `Alt+P`, `NumPad 0`).

If you have `LibAddonMenu-2.0` installed, additional options also appear under **Esc** → **Settings** → **Addons** → **DecoDrop**.

## Usage

1. Enter a house where you have Owner or Decorator permissions and face an open area where furnishings can be placed.
2. Open your **Inventory** (`I`).
3. Press your configured hotkey (or type `/decodrop` / `/dd` in chat).
4. DecoDrop places the first eligible furnishing where you are aiming, then places every remaining furnishing in your backpack at that exact same location (unless `/decodrop stack` is toggled off) until none remain or the house limit is reached.
5. Press the hotkey again (or type `/decodrop stop`) at any time to cancel mid-run.

## Slash Commands

| Command | Action |
| :--- | :--- |
| `/decodrop` or `/dd` | Start placing all inventory furnishings (or stop if currently running) |
| `/decodrop stop` | Cancel an active placement run |
| `/decodrop count` | Count eligible furnishings currently in your inventory |
| `/decodrop delay <ms>` | Set delay between placements (`150`–`3000` ms, default `400`) |
| `/decodrop invonly` | Toggle requiring Inventory mode to trigger (default: `true`) |
| `/decodrop stack` | Toggle placing all items at the first item's exact location (default: `true`) |
| `/decodrop locked` | Toggle skipping player-locked furnishings (default: `true`) |
| `/decodrop junk` | Toggle skipping junk-marked furnishings (default: `true`) |
| `/decodrop debug` | Toggle verbose API/event logging in chat |
| `/decodrop help` | Print command help and current hotkey |

## Troubleshooting

- **Hotkey does nothing in Inventory:** Make sure the key isn't already bound to a UI shortcut (like `E`, `X`, `R`, `F`, `I`, or `Tab`) and that the Inventory search bar or chat box doesn't have text focus.
- **Items fail or time out:** Stand facing an unobstructed floor/surface in your house, or increase the delay with `/decodrop delay 600`.
- **Inspecting ESO API events:** Run `/decodrop debug` before triggering to print exact Housing Editor mode transitions and server result codes in chat.

## Running Unit Tests

The `tests/` folder contains an offline unit test suite with a mocked ESO API (`tests/eso_mock.lua`, `tests/test_framework.lua`, `tests/test_decodrop.lua`, `tests/run_tests.lua`). ESO ignores the `tests/` folder because it is not listed in `DecoDrop.txt`.

Run all tests from the `DecoDrop` folder:

```powershell
lua tests/run_tests.lua
```
