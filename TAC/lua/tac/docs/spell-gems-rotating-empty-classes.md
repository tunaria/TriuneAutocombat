# Spell gems: caster classes take turns showing "has no spells"

## Symptom

On the Spell Gems tab, Druid, Shaman, and Necromancer rows flip between a spell dropdown and the line `<class> has no spells (melee) -> Abilities`. Each class shows spells at some point. They do not all show spells at the same time. The class loadout is already set, and the spells are scribed.

Seen on Glyph. Scribed filtering is on (the default) and the level filter is 1-65. Endless's loadout is Nec / Dru / Shm and already has Minor Healing (Dru), Dexterous Aura and Strengthen (Shm), and Cavorting Bones (Nec) assigned.

## Cause

`UI.drawGemList` treats a row as melee when `runtime.classHasSpells` is false. That function is false when `filteredSpells` keeps nothing.

With `ctrl.scribed_only`, `filteredSpells` only keeps spells that are in the live `Me.Book` snapshot (`runtime.getBookSnapshot`, a scan of slots 1-720). This client holds one gestalt class in the spellbook array at a time. The snapshot matches only the loaded class, so the other two caster classes look empty. The next time the book swaps, a different class is the one with spells.

The spell database is not empty. `config/triune_data.lua` has 360 Druid, 274 Shaman, and 278 Necromancer spells, all inside levels 1-65. Those lists do not overlap the discipline lists. Warrior, Monk, Rogue, and Berserker are the real melee classes (`runtime.PURE_MELEE`).

## Change

File: `lua/triune.lua`

- `runtime.rememberClassBooks` reads each book snapshot and decides which loadout classes it belongs to. A spell name that exists for only one of those classes is the vote.
- One class in the book: remember every spell in that book for that class.
- Several classes in the book: remember, for each class, the spells that class can scribe.
- A much shorter snapshot (under 60% of the stored count) does not replace a longer list already stored for that class. A partial read or the other class's book cannot wipe a good capture.
- `runtime.spellIsScribedForClass` keeps a spell when it is in the remembered book, or in the live book while that class is the one loaded. A class whose book has never been loaded still passes, so the row lists that class from `triune_data.lua` instead of showing the melee line.
- The gem-list cache key includes `runtime.scribedGen`, which increments when a remembered book changes.
- The Scribed checkbox tooltip describes the per-class book.

No new main-chunk locals. The helpers sit on `runtime` because this file is near Lua 5.1's 200-local limit.

## Verify

1. Reload Triune (`/lua run triune`).
2. Open Spell Gems with Scribed checked. Loadout Nec / Dru / Shm.
3. All three caster rows show a spell dropdown in the same view. None of them show "has no spells".
4. Open the in-game spellbook on one class, then another. Each dropdown stays populated. After a class book has been seen, that class's list narrows to the spells from the last time its book was loaded.
5. Warrior, Monk, Rogue, and Berserker still show the melee line.

## Port

Apply the same edit in the dev repo's `lua/triune.lua`. No data-file change. The helpers are fields on `runtime` so they do not add main-chunk locals (this file is near Lua 5.1's 200-local limit). The spellbook browser (`lua/tac/spellbook.lua`) still reads the one live book for whichever class tab is selected. This fix is only the Spell Gems picker.

## Reapplied

Reapplied on the current tree after a TAC upgrade to `lua/triune.lua` 3.6.1. That upgrade replaced the file and dropped the first patch. `lookupSpells`, `getBookSnapshot`, `filteredSpells`, and `runtime.classHasSpells` were still the same shape, so the same edit fits. Confirmed the upgraded file had no `rememberClassBooks` before this reapply.
