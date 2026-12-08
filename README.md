# QuickRate

A native macOS viewer for culling Fujifilm photos straight off the SD card. It shows each JPEG (or the RAF's embedded preview when there's no JPEG), writes star ratings into both the JPEG and its RAF, and applies Finder colour tags to both.

## Build and run

```sh
./scripts/build-app.sh
open build/QuickRate.app
```

It opens a mounted card with a `DCIM` folder automatically. Otherwise press ⌘O, or drop a folder on the Dock icon.

## Keys

| Key | Action |
| --- | --- |
| ← → | Previous / next photo, wrapping round at either end |
| Home / End | First / last photo |
| 0–5 | Set the rating on the JPEG and RAF |
| ⌃1–⌃7 | Toggle the Red, Orange, Yellow, Green, Blue, Purple or Grey tag |
| ⌃0 | Remove all tags |
| ⌘B | Browse: a filterable thumbnail grid |
| Esc | In the viewer, leave a filtered set and show all photos again |
| ⌘K | Command bar |
| ⌘L | Go to photo (opens the command bar with `go to ` typed) |
| Pinch, mouse wheel, ⌘-scroll | Zoom around the pointer |
| Double-click | Toggle fit / actual size |
| ⌘0 / ⌘1 | Zoom to fit / actual size |
| ⌃⌘F | Full screen |

## Command bar

| Command | Short forms | Does |
| --- | --- | --- |
| `rate <0–5>` | `r 4` | Rates the current photo |
| `go to <number or name>` | `goto`, `go`, `g`, or just the number | Jumps to a photo by its position (as shown in the HUD) or file name, e.g. `go to 120` or `g DSCF1401` |
| `tag <colour or name>…` | `t` | Adds tags, e.g. `tag red`, `t green keeper`. Colour names map to Finder's colour tags; anything else becomes a plain named tag |
| `untag [<colour or name>… \| all]` | `ut` | Removes the named tags, or all of them with `untag` or `untag all` |
| `browse [filter…]` | `b`, `filter`, `f` | Opens the browser filtered, e.g. `f 3+ red`. `3` or `3*` is exactly three stars, `3+` three or more, `3-` three or fewer, `unrated` none; colour or tag names match any of them, or all with `all`; `jpg`, `raf` or `pairs` filter by file. `browse reset` clears the filter |

Tab completes the highlighted command, ↑/↓ change it, Esc closes the bar.

When zoomed in, flicking between same-sized photos keeps the zoom and position, so you can compare focus across a burst.

## Browse

⌘B opens a Finder-style grid of the card. The bar along the top filters by rating (at least, exactly or at most a number of stars, or unrated), by Finder tags (any or all of the chosen ones), by file kind and by name. The first time it opens it reads the start of every photo for its rating, tags and the small preview Fuji cameras embed, so the grid fills in over a few seconds without reading the full images.

- Number keys and ⌃1–⌃7 / ⌃0 rate and tag every selected photo.
- Double-click or Return opens the viewer, where the arrow keys then step through just the matching photos.
- Drag photos out to upload or copy them. Each drag carries the JPG, or the RAF when there's no JPG.
- Show in Finder selects the selected photos (or all matches) in a Finder window.
- ⌘= / ⌘- or the slider change the thumbnail size, and ⌘F jumps to the name search.

## How ratings are written

The camera stores `xmp:Rating` in a writable, padded XMP packet in every JPEG and RAF. QuickRate overwrites that one digit in place: the file stays the same size, nothing else moves, and the write is flushed with `F_FULLFSYNC` so the card can be pulled straight away. Files without an existing rating field are left alone.

## How tags are written

Tags are written exactly as Finder writes them (the `_kMDItemUserTags` list plus the colour label in `FinderInfo`), so Finder shows them with their colours and tags set in Finder show up here. They're extended attributes, which FAT and exFAT cards can't store natively, so macOS keeps them in hidden `._` files next to each photo. The photo files themselves aren't touched. Finder carries tags across when you copy the files to a Mac drive; photo editors generally don't read them.

## Caching

Screen-sized previews are cached in `~/Library/Caches/com.dhorbury.quickrate/previews`, and the photos either side of the current one are decoded ahead in the direction you're moving. The cache is wiped on launch, on quit and when the card is ejected.

## Tests

```sh
swift test
```

## Linux (AppImage)

The Linux port lives in `linux/` (Rust + `egui`/`eframe`) with full feature parity:

- **Ratings**: same in-place one-byte `xmp:Rating` write to both JPEG and RAF, flushed with `fsync`.
- **Tags**: writes `user.xdg.tags` on Linux filesystems (ext4, btrfs, etc.) and macOS-compatible AppleDouble (`._<file>`) sidecars with Finder colour labels and `_kMDItemUserTags` on FAT/exFAT SD cards, so tags travel cleanly between Linux and macOS Finder.
- **Shortcuts**: same as macOS with `Ctrl` in place of `⌘`, `Alt+1`–`Alt+7` / `Alt+0` for colour tags / clear tags, and `F11` for full screen.
- **Caching**: previews are cached in `$XDG_CACHE_HOME/quickrate/previews` and wiped on launch and quit.

### Build the x86_64 AppImage

Requires Docker (with `linux/amd64` support):

```sh
./scripts/build-appimage.sh
# outputs build/QuickRate-x86_64.AppImage
```

Or run directly on Linux / run tests:

```sh
cd linux
cargo test
cargo run --release -- /path/to/SD_CARD
```
