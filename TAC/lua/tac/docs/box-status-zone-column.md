# Box Status: zone column

## Request

Add a column to the Box Status window that shows the zone each toon is in.

## Change

File: `lua/tac/hud_boxes.lua` (plugin version 1.1.4)

The roster already stored the heartbeat zone short name (`hb.zone`, from `Zone.ShortName`) and used it only to color the name green or red and to fill the name tooltip. The window had no zone column, and the local character's row did not record a zone at all.

- The table is 12 columns. Zone sits between Name and Dist. The header is resizable, starting at 140 px.
- This character reads `Zone.Name` (the long name) and `Zone.ShortName`.
- Other boxes use the heartbeat short name and `hb.zoneId` when it is present. The long name is `Zone(id).Name` or `Zone(shortname).Name`, cached after the first hit.
- The cell shows the long name. The tooltip adds the short name when it differs, and whether that box is in this zone.
- A quiet row keeps the zone it last reported.

No change to `boxnet.lua`. The heartbeat already carries `zone` and `zoneId`.

## Verify

1. Reload Triune (`/lua run triune`) and open Boxes.
2. The column order is Name, Zone, Dist, Lvl, Exp, AA XP, Unspent, HP, MP, Status, Mode, Style.
3. Your own row shows the zone you are standing in, by its full name.
4. A box in another zone shows that zone's full name, and the name stays red. Hovering the cell shows the short name.
5. Dist, level, exp, AA, HP, mana, status, mode, and style still line up under their headers.

## Port

Apply the same edit in the dev repo's `lua/tac/hud_boxes.lua`.
