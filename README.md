# Stormcaller

A minimal Enhancement Shaman HUD for WoW: Forever.

![Stormcaller HUD](media/preview.png)

```
              [LS] [WF]                 <- only what's missing: shield, Windfury
           [TREMOR] [POISON]            <- alerts, only when needed
              ▮▮▮▮▮  MAELSTROM          <- Maelstrom Weapon stacks + timer
          [ STORMSTRIKE ] [RotF] [ES] [FN]
         [Earth] [Fire] [Water] [Air]   <- totem bar
```

## Install
Get it from CurseForge (beta, appears once CurseForge's moderators approve it): https://www.curseforge.com/wow/addons/stormcaller
or download the zip from this repo's Releases page. Or install by hand:

1. Copy the `Stormcaller` folder into the same `Interface\AddOns` folder as your other addons, such as ShamanPower.
2. Restart the game or type `/reload`.
3. If it shows as "out of date" on the character screen, tick **Load out of date AddOns**. You can also set the first number in `Stormcaller.toc` to the number this command prints in game: `/dump (select(4, GetBuildInfo()))`

## Use
- **Totem bar**: left-click casts the selected totem. Right-click opens the picker, and clicking a totem in it casts that totem and makes it the new default. This works in combat. The coloured line under each icon shows how much time the totem has left. A small badge appears when a different totem from that element is down.
- **Alerts**: an alert appears when a group member has a poison or disease, or is feared, charmed or slept. Fear casts from enemies while you're in combat also trigger the Tremor alert. An alert clears once the matching totem is down.
- **Lightning Shield and Windfury**: their own small bar, which appears only when one is missing and pulses gold with `!`. Click an icon to cast it. While both are up, the bar is hidden. (In combat the game doesn't let addons move these buttons, so both keep their place until combat ends.)
- **Stormstrike**: glows blue when it's ready on a valid target, turns red when you're out of range, and shows the timer while it's on cooldown.
- **Cooldowns** (Rage of the Farseer, Earth Shock, Fire Nova, racials): a gold flash when one comes off cooldown, and a blue glow with the buff timer while Rage of the Farseer (or a racial) is active.

## Commands
| Command | Effect |
|---|---|
| `/storm unlock` / `lock` | Move and resize each piece: drag a box to move it, mouse wheel to resize, right-click to reset it (shows a preview of every element) |
| `/storm scale 1.2` | Size of everything |
| `/storm size bolt 1.5` | Size of one piece: `maelstrom`, `icons`, `buffs`, `alerts`, `bolt`, `totems` |
| `/storm bolt` | Toggle the big Lightning Bolt icon at 5 Maelstrom stacks |
| `/storm alpha 0.5` | Opacity out of combat |
| `/storm sound` | Toggle the alert sound |
| `/storm mw` | Toggle the Maelstrom bar |
| `/storm poison` / `disease` / `tremor` | Toggle each alert |
| `/storm cd add Feral Spirit` / `cd remove Earth Shock` | Change which cooldowns are tracked |
| `/storm wf` | Toggle the Windfury weapon warning |
| `/storm reset` | Reset all positions and sizes |

Keybinds: make macros such as `/click StormcallerTotemEarth` (or Fire, Water, Air).

Spell names are matched in English, so the addon needs an English game client.

## Repository
The addon is `Stormcaller.toc` and `Stormcaller.lua`. `media/` holds the logo, the HUD illustration and the scripts that draw them (`python media/make_logo.py`, `python media/make_preview.py`).
