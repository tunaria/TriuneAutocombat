# Depot Filter

Sends all your looted tradeskill items to your Tradeskill Depot, so you don't have to set each loot rule by hand.

You need MacroQuest and an up-to-date Triune client.

## Before you run it

**It changes every loot rule you have for a tradeskill item that can go in the Depot.** Items you were selling,
banking, putting in the Vault, keeping, tributing, destroying or ignoring will all go to the Depot instead. "Keep 5, then Sell" becomes
plain Depot. "Keep 5, then Depot" stays as it is.

Your other loot rules are not changed, and your old list is backed up first.

## How to use it

1. `depotfilter.lua` comes with Triune AutoCombat and is already in your MacroQuest `lua` folder.
2. Log in, open the NMS loot window (`/nmsloot`) and press **Save**.
3. Type `/lua run depotfilter`.
4. Press **Reload** at the bottom of the loot window right away.

**Don't loot, zone, camp or close the game between steps 3 and 4.** The game would save your old rules over the new
ones. If that happens, start again from step 2.

It only changes the character you are logged in to. Run it once on each character you want to change.

## Check that it worked

Tradeskill items should show **Depot** in the loot window, under Rules, then Items. When you loot one, chat says:

> [NMS] Sunshard Ore x1 stored in your Tradeskill Depot.

Type `/depot` to see what you have stored.

## Good to know

- **Tradeskill items you have no rule for** go to the Depot too. The script turns on "Store tradeskill items in the
  Depot" in the loot window's settings. Untick it there if you don't want that.
- **Keyword rules still work.** If an item has no rule of its own but matches one of your keywords, the keyword decides.
- **Items marked Unset** stay Unset. You have not decided about those yet, so a keyword or the Depot setting still does.
- **Tools that don't stack**, such as a File, keep the rule they have, even if your server's Depot takes them.
- **When the Depot is full**, items go to your bags, including ones you used to sell. Watch your bag space.
- **To treat one item differently**, change its rule in the loot window. Running the script again sets it back to Depot.

## Undo

1. Camp to character select.
2. Open the `NMSLoot` folder inside your EverQuest folder.
3. Find your backup. It is named like `Yourname_LootList.ini.before_depot_20261225-162412`, with the date and time you
   ran the script.
4. Delete or move `Yourname_LootList.ini`, then rename the backup to `Yourname_LootList.ini`.
5. Log back in.

Items already in the Depot stay there.

## Messages you might see

| Message | What to do |
|---|---|
| No loot list found | Open the loot window, press **Save**, then run the script again. |
| Nothing changed. Press Save... | Press **Save** and run it again. If you still see this, patch your client. |
| Nothing to do | Your rules are already set. If the loot window doesn't show Depot, press **Reload**. |
| Rules with no item id, left alone | The script can't tell what those items are. Check them yourself under Rules, then Items. |
