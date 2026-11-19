# AuctionPriceLite

A standalone addon for **World of Warcraft: Forever**. It scans the Auction
House on demand and adds a single buyout line to item tooltips.

Download `AuctionPriceLite.zip` from the
[releases page](https://github.com/git-adin/AuctionPriceLite/releases) and
extract it into `_forever_/Interface/AddOns/`.

See the [addon guide](AuctionPriceLite/README.md) for setup, price behavior,
and the public Lua API.

## Development

```sh
python -m pip install --target .tools -r tests/requirements.txt
python tests/test_addon.py
python tests/test_package.py
python tools/package.py
```

The package command writes a versioned ZIP, a byte-identical `AuctionPriceLite.zip`,
and `SHA256SUMS.txt` under `dist/`. To check a release tag, pass
`--tag v<version>` using the version in the TOC.
