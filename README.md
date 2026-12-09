<p align="center">
  <img src="assets/icon.png" alt="QuickRate" width="128" height="128">
</p>

<h1 align="center">QuickRate</h1>

<p align="center">
  A fast photo viewer for culling Fujifilm photos straight off the SD card, for macOS and Linux.
</p>

QuickRate shows each JPEG (or the RAF's embedded preview when there's no JPEG), writes star ratings in place into both the JPEG and its RAF, and applies colour tags to both.

Both platforms share a single Rust core ([`crates/quickrate-core`](crates/quickrate-core)) for XMP rating writes, tag storage, DCIM scanning, filtering, command parsing, and FlashPix thumbnail extraction:

- **macOS** ([`macos/`](macos)) — native Swift/AppKit UI with hardware-accelerated `ImageIO` decoding, linked to `quickrate-core` via UniFFI.
- **Linux** ([`crates/quickrate-linux`](crates/quickrate-linux)) — GPU-accelerated `egui`/`eframe` UI packaged as a portable `x86_64` AppImage.

## Download

Pre-built binaries are published on the [Releases](https://github.com/drangob/quickrate/releases) page:

- **Linux (`x86_64`):** `QuickRate-x86_64.AppImage` (`chmod +x` and run)
- **macOS (Apple Silicon):** `QuickRate-macOS-arm64.zip`

> **macOS note:** The pre-built macOS app is not Apple-notarised, so Gatekeeper will block it on first launch. Either build from source (`just run-macos`), or clear quarantine and self-sign it locally after copying to `/Applications`:
>
> ```sh
> # Handy shell alias:
> # alias sign_app='f() { xattr -cr "$1" && codesign --force --deep --sign - "$1"; }; f'
> xattr -cr /Applications/QuickRate.app
> codesign --force --deep --sign - /Applications/QuickRate.app
> ```

## Build and run

Tool versions are pinned in [`.tool-versions`](.tool-versions) for `mise`, and all build/test commands live in [`justfile`](justfile).

```sh
# macOS (builds Rust core + UniFFI bindings + QuickRate.app)
just run-macos

# Linux (native Rust/egui binary)
just run-linux /path/to/SD_CARD

# Linux portable x86_64 AppImage (via Docker)
just build-appimage
# outputs build/QuickRate-x86_64.AppImage
```

It opens a mounted card with a `DCIM` folder automatically. Otherwise press `⌘O` / `Ctrl+O`, or drop a folder onto the app.

## Keys

| macOS | Linux | Action |
| --- | --- | --- |
| `⌘O` | `Ctrl+O` | Open a folder or camera card |
| `←` `→` | `←` `→` | Previous / next photo, wrapping round at either end |
| `Home` / `End` | `Home` / `End` | First / last photo |
| `0`–`5` | `0`–`5` | Set the rating on the JPEG and RAF |
| `⌃1`–`⌃7` | `Alt+1`–`Alt+7` | Toggle the Red, Orange, Yellow, Green, Blue, Purple or Grey tag |
| `⌃0` | `Alt+0` | Remove all tags |
| `⌘B` | `Ctrl+B` | Browse: a filterable thumbnail grid |
| `Esc` | `Esc` | In the viewer, leave a filtered set and show all photos again |
| `⌘K` | `Ctrl+K` | Command bar |
| `⌘L` | `Ctrl+L` | Go to photo (opens the command bar with `go to ` typed) |
| Pinch, scroll, `⌘`-scroll | Pinch, scroll | Zoom around the pointer |
| Double-click | Double-click | Toggle fit / actual size |
| `⌘0` / `⌘1` | `Ctrl+0` / `Ctrl+1` | Zoom to fit / actual size |
| `⌃⌘F` | `F11` | Full screen |

## Command bar

| Command | Short forms | Does |
| --- | --- | --- |
| `rate <0–5>` | `r 4` | Rates the current photo |
| `go to <number or name>` | `goto`, `go`, `g`, or just the number | Jumps to a photo by its position (as shown in the HUD) or file name, e.g. `go to 120` or `g DSCF1401` |
| `tag <colour or name>…` | `t` | Adds tags, e.g. `tag red`, `t green keeper`. Colour names map to the seven standard colour tags; anything else becomes a plain named tag |
| `untag [<colour or name>… \| all]` | `ut` | Removes the named tags, or all of them with `untag` or `untag all` |
| `browse [filter…]` | `b`, `filter`, `f` | Opens the browser filtered, e.g. `f 3+ red`. `3` or `3*` is exactly three stars, `3+` three or more, `3-` three or fewer, `unrated` none; colour or tag names match any of them, or all with `all`; `jpg`, `raf` or `pairs` filter by file. `browse reset` clears the filter |
| `open [path]` | `o` | Opens the folder picker, or jumps straight to `path` if given |

Tab completes the highlighted command, `↑`/`↓` change it, `Esc` closes the bar.

When zoomed in, flicking between same-sized photos keeps the zoom and position, so you can compare focus across a burst.

## Browse

`⌘B` / `Ctrl+B` opens a Finder-style grid of the card. The bar along the top filters by rating (at least, exactly or at most a number of stars, or unrated), by tags (any or all of the chosen ones), by file kind and by name. The first time it opens it reads the start of every photo for its rating, tags and the small FlashPix preview Fuji cameras embed, so the grid fills in over a few seconds without reading the full images.

- Number keys and tag shortcuts rate and tag every selected photo.
- Double-click or Return opens the viewer, where the arrow keys then step through just the matching photos.
- On macOS, drag photos out to upload or copy them (carrying the JPG, or the RAF when there's no JPG).
- Show in Finder / Show in Files selects the chosen photos in your file manager.
- `⌘=` / `⌘-` (`Ctrl+=` / `Ctrl+-`) or the slider change the thumbnail size, and `⌘F` / `Ctrl+F` jumps to the name search.

## How ratings are written

The camera stores `xmp:Rating` in a writable, padded XMP packet in every JPEG and RAF. QuickRate overwrites that one digit in place: the file stays the same size, nothing else moves, and the write is flushed (`F_FULLFSYNC` on macOS, `fsync` on Linux) so the card can be pulled straight away. Files without an existing rating field are left alone.

## How tags are written

- **macOS:** Written as Finder extended attributes (`com.apple.metadata:_kMDItemUserTags` plus the colour label in `FinderInfo`), which macOS stores in `._` AppleDouble sidecars on FAT/exFAT cards.
- **Linux:** Written to `user.xdg.tags` on Linux filesystems (ext4, btrfs, etc.), and automatically written as macOS-compatible `._` AppleDouble sidecars on FAT/exFAT SD cards (or whenever a `._` sidecar already exists), so tags travel cleanly between Linux and macOS Finder.

## Caching

Screen-sized previews are cached locally (`~/Library/Caches/com.dhorbury.quickrate/previews` on macOS, `$XDG_CACHE_HOME/quickrate/previews` on Linux), and photos either side of the current one are decoded ahead in the direction you're moving. The cache is wiped on launch, on quit, and when the card is ejected.

## Project layout

```
.
├── .tool-versions              # mise tool pins (rust, just)
├── Cargo.toml                  # Rust workspace
├── justfile                    # unified build & test recipes
├── assets/icon.png             # shared app icon
├── crates/
│   ├── quickrate-core/         # shared core + UniFFI Swift bindings
│   └── quickrate-linux/        # Linux egui/eframe app + AppImage packaging
├── macos/                      # SwiftPM AppKit app + ImageIO decoder
├── scripts/                    # build-bindings.sh, build-app.sh, build-appimage.sh
└── .github/workflows/          # Linux AppImage CI
```

## Tests

```sh
just test
```
