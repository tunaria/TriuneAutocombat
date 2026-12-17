# Spell mem: "not scribed" for a spell in another class book

## Symptom

Memorizing Light Healing on Plain prints:

`Light Healing is not scribed in your spellbook -- scribe it first.`

The spell is scribed, on the paladin book. Plain is Paladin / Monk / Bard, and that gem is class Paladin. The bard or monk book is the one currently loaded. Plain's loadout has `mem_with_plugin` on, so a successful lookup would run `/mem` through MQ2Memorize.

## Cause

`runtime.tryMem` asks `runtime.getSpellBookSlot` before it changes a gem. That lookup reads the live `Me.Book` array. On Glyph the array holds one gestalt class at a time. Light Healing is not in the loaded book, the slot is nil, and both memorization paths return. `/mem` is never issued, and the click-to-mem path never opens the page.

MQ2Memorize's own scan has the same limit: it only sees the loaded array. The client can turn the book. Glyph's spellbook window has `TSC_SBW_Tabs` (`TSC_SBW_TabPage1`..`3`). `/notify SpellBookWnd TSC_SBW_Tabs tabselect N` is 1-based and selects that page. The client then asks the server to swap the book, and `Me.Book` changes. Triune's spellbook has no `TSC_SBW_Tabs` child.

The same "scribe it first" / "nothing memorized" lines exist on both paths inside `runtime.tryMem`: the manual click path (when `mem_with_plugin` is off) and the `/mem` path (when it is on).

## Change

File: `lua/triune.lua`

- `runtime.findSpellAcrossClassBooks(spellName, gemSlot)` runs only after `getSpellBookSlot` returns nil, from both paths.
- If `SpellBookWnd`'s `TSC_SBW_Tabs` child is missing, or it has fewer than two pages, the helper returns nil immediately. No chat line, no delay, no `/book`. Triune stays on the existing click path and the existing `/mem` path, including the existing error text.
- On Glyph it opens the book if it is closed, then selects a class tab. The gem's class is preferred (`loadout.gems[].cls`, matched on `gem`). Other loadout classes that can scribe the spell come next, then unlabeled tabs (`Class 1`), then any other page. Tab text such as `Paladin 30` is matched to the class.
- It waits until `Me.Book` slots 1, 8, 16, 32, and 64 settle on a different book (the wait ends early; a tab that never updates is given up after 7s). Then it invalidates the book snapshot and calls `getSpellBookSlot` once.
- A slot from that call is handed back to the existing path. Click-to-mem pages and clicks as before. `mem_with_plugin` still runs `/mem "Spell" gemN`. The tab that held the spell stays selected.
- If no tab has the spell, the previous tab is selected again, the book is closed only when this helper opened it, and the original "scribe it first" or "nothing memorized" line still prints.
- Combat, movement, and an open casting window stop the turn and print the same kind of line those cases already use. The helper returns false so the "scribe it first" line is not added on top.

No new main-chunk locals. The helper is a field on `runtime`, assigned after `lookupSpells`, because this file is near Lua 5.1's 200-local limit.

## Verify

1. Reload Triune (`/lua run triune`).
2. On Plain, leave the bard or monk book showing and memorize Light Healing into its gem. The chat should show `Turning the spellbook to ...` for the paladin tab, then `Memorized "Light Healing"`.
3. With that paladin book still showing, memorize Light Healing again, or memorize a spell that is already in the loaded book. There is no turning line. The existing `/mem` path runs.
4. Turn `mem_with_plugin` off and memorize a spell that is scribed on a class book that is not showing. The book turns, then the existing click path memorizes it.
5. On Triune, memorize a scribed spell, then a name that is not scribed. The scribed spell memorizes as before. The missing name still prints `scribe it first` and does not open a class tab.

## Port

Apply the same edit in the dev repo's `lua/triune.lua`. Both `local bookSlot = runtime.getSpellBookSlot(spellName)` sites inside `runtime.tryMem` get the fallback. The helper sits on `runtime` after `lookupSpells`. No data-file change. The spellbook browser (`lua/tac/spellbook.lua`) calls `runtime.tryMem`, so it picks this up with the core.

Glyph's running client binds `TSC_SBW_Tabs` (the dll log line `spellbook: the book window's class tabs found`). The check is that child, so a UI skin whose spellbook XML does not list the pages still works when the client has bound them. If the child is absent, memorization stays on the original path.
