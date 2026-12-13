# tg-horselook

A RedM resource for servers that moved their horses from **gum_stables** to **Sire (sirevlc_horses)**.

After a move, every horse keeps working in Sire, but Sire can only show its own coats.
tg-horselook shows each moved horse with its old Gum look again, part by part
(coat, mane, tail and the other parts), on top of the Sire horse. Inside the Sire
stable menus the Sire look is shown, outside (the called horse) the old look.

## Requirements
- RedM server (VORP)
- oxmysql
- sirevlc_horses (table `sirevlc_horses_v3`)

## Install
1. Put the `tg-horselook` folder in your resources.
2. Fill `data/looks.json` with your own horses' old Gum looks (see below).
3. Add `ensure tg-horselook` to your server.cfg after sirevlc_horses.
4. Restart the server.

## Data files
- `data/looks.json` - the old look of every moved horse, by Sire horse ID.
  It ships **empty**: build it from your own Gum database before the move.
  Format: `{"v":2,"tags":[...],"shapes":[...],"looks":[...],"horses":{"<sire id>": <look index>}}`.
- `data/groups.json` - the horse part groups used to dress a horse (shared game data, no player data).
- `data/ids.json` - optional extra horse IDs, empty by default.

## Settings
See `config.lua`. The defaults are safe; `Config.Debug = true` and the `horselook`
command print what the resource is doing.

## Turning it off
Comment out `ensure tg-horselook` and restart. Horses then show their plain Sire look.

## License
MIT, see LICENSE.
