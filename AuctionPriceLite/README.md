# AuctionPriceLite

A standalone addon for **World of Warcraft: Forever**. It scans the Auction
House on demand and adds a single buyout line to item tooltips.

1. Extract the ZIP into `_forever_/Interface/AddOns/`.
   The game should find `AddOns/AuctionPriceLite/AuctionPriceLite.toc`.
2. Launch WoW and enable **AuctionPriceLite** in the AddOns list.
3. Open the Auction House and click **Scan Prices** just left of **Filter**
   on the **Buy** tab. Leave the window open until the scan completes.
4. Hover an item in your bags or open its chat link to see **AH buyout (each)**.
   When the price matches the cheapest scanned tier, the same line shows
   how many units were available there. Hovering a bag stack also shows its
   total on that line. Hold **Shift** for bulk and historical prices.
   Type `/aplite status` to see the scan time and item count.

When the per-item price matches the cheapest scanned tier, the stack total
uses the cheapest scanned listings first and shows a shortfall if stock is
insufficient. If matching stock data is unavailable, a tilde marks a stack
estimate based on the saved per-item price. The estimate assumes every item
in the stack is available at that price.
With **Shift**, **Buy 1,000** shows the total and average per unit when the scan
found at least 1,000 units. Estimates from a scan assume you can buy the required
number of units. Current listings and purchase quantities can differ.

**Typical ask** is the median of the daily asking-price medians from the last
seven UTC days. Each day uses the latest full scan and weights its prices by
listed quantity. The line appears after the item has prices on at least three
scan days.

The tooltip shows the lowest listed buyout per item observed in a full scan or
an Auction House lookup. Commodity prices are recorded from the Buy tab search
results. For other items, open the item's result to record its buyout. Lookups
work during the full-scan cooldown and update the same tooltip line. A completed
full scan replaces the saved prices for that market.

Full-scan stack buyouts are divided by quantity and rounded up to the next copper.
Direct lookups use the per-item buyout returned by the Auction House. Listings
with only a bid are excluded. Prices are tracked by item ID, so gear variants
with the same ID share a price.

A completed full scan also saves the quantity at each unit price and the
quantity-weighted average asking price. WritCrateLite estimates completion
costs using only the cheapest scanned units needed for the order. Run a new
full scan after updating to capture stock. Individual lookups continue to
update the tooltip price without changing the full-scan estimates or history.

Other addons can read the active market with
`AuctionPriceLite.GetItemPrice(itemID)` (minimum, full-scan average in copper)
and `AuctionPriceLite.GetScanTime()` (timestamp, whether averages were saved, and
whether stock was saved).
Either price can be unavailable.
`AuctionPriceLite.GetTypicalAsk(itemID)` returns the median daily ask in copper for the active market over seven UTC days. It requires at least three observed days. Each full scan replaces that day's observation.

`AuctionPriceLite.GetItemCost(itemID, quantity)` returns the estimated total
in copper and the quantity found, up to the requested quantity. A shortfall
returns a nil cost and the quantity found. Markets without a full stock scan
return neither value.
`EventRegistry` emits `AuctionPriceLite.PricesChanged` after market changes,
completed scans and lookup updates.

WoW writes the account-wide database on logout, normal exit, or `/reload`.
Characters in the same region, ruleset and faction share saved prices. Scans and
lookups at a neutral auction house also use this database. A canceled or timed-out
scan leaves the previous prices available.

The Scan Prices button shows a countdown when AuctionPriceLite knows the
remaining full-scan cooldown. Scans started by other addons can also trigger
the Auction House cooldown.

If the Auction House is busy when you click Scan Prices, the addon waits up to
15 seconds to send the request. Once sent, a full scan can wait up to three
minutes for listings while the Auction House remains open. A failed or empty
response keeps the saved prices available. Normal item lookups can still update
individual prices when they succeed.

Use `/aplite trace` to see the latest scan attempt, or `/aplite trace 2` through
`/aplite trace 5` for earlier attempts. The last five traces are saved locally
and report timing, listing counts, latency, and Auction House signals. They
also record regular search results and errors observed while a scan is pending
and other full-scan calls observed in the current UI session. The addon records
these events without issuing extra queries. WoW's full-scan API has no request
ID or rejection reason, so shared signals help narrow down a timeout.
