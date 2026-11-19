# AuctionPriceLite development

- Target World of Warcraft: Forever. Verify the TOC interface value and timer, auction, and tooltip behavior in the target client when changing those paths.
- Keep private state local and preserve the `GetItemPrice`, `GetScanTime`, and `AuctionPriceLite.PricesChanged` behavior used by WritCrateLite. Initialize saved state when this add-on receives `ADDON_LOADED`.
- Keep the install directory under `AuctionPriceLite/`. Package the runtime files, player README, and license. Keep development files outside the ZIP.
- Install Python test dependencies using `python -m pip install --target .tools -r tests/requirements.txt`. Run `python tests/test_addon.py`, `python tests/test_package.py`, and `python tools/package.py` from this checkout. For release validation pass `--tag v<version>` matching the TOC version.
