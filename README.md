# AuctionPriceLite

A standalone addon for **World of Warcraft: Forever**. It scans the Auction
House on demand and adds a single buyout line to item tooltips.

1. Copy the `AuctionPriceLite` folder into `_forever_/Interface/AddOns/`.
   The game should find `AddOns/AuctionPriceLite/AuctionPriceLite.toc`.
2. Launch WoW and enable **AuctionPriceLite** in the AddOns list.
3. Open the Auction House and click **Scan Prices** just left of **Filter**
   on the **Buy** tab. Leave the window open until the scan completes.
4. Hover an item in your bags or open its chat link to see **AH buyout (each)**.
   When you hover a stack, the same line also shows the total for that stack.
   Type `/aplite status` to see the scan time and item count.

The tooltip shows the lowest listed buyout per item observed in a full scan or
an Auction House lookup. Commodity prices are recorded from the Buy tab search
results. For other items, open the item's result to record its buyout. Lookups
work during the full-scan cooldown and update the same tooltip line. A completed
full scan replaces the saved prices for that market.

Full-scan stack buyouts are divided by quantity and rounded up to the next copper.
Direct lookups use the per-item buyout returned by the Auction House. Listings
with only a bid are excluded. Prices are tracked by item ID, so gear variants
with the same ID share a price.

A completed full scan also saves a quantity-weighted average asking price
for each item. WritCrateLite uses these averages to estimate completion costs.
Existing scans and individual lookups still supply minimum prices. Run a new
full scan to populate the averages.

Other addons can read the active market with
`AuctionPriceLite.GetItemPrice(itemID)` (minimum, full-scan average in copper)
and `AuctionPriceLite.GetScanTime()` (timestamp and whether averages were saved).
Either price can be unavailable.
`EventRegistry` emits `AuctionPriceLite.PricesChanged` after market changes,
completed scans and lookup updates.

WoW writes the account-wide database on logout, normal exit, or `/reload`.
Characters in the same region, ruleset and faction share saved prices. Scans and
lookups at a neutral auction house also use this database. A canceled or timed-out
scan leaves the previous prices available.

The Scan Prices button shows a countdown when AuctionPriceLite knows the
remaining full-scan cooldown. Scans started by other addons can also trigger
the Auction House cooldown.
