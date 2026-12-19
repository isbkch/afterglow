# Afterglow

Your Mac's Screen Time as an aurora over a lake.

![Afterglow showing a sample day](docs/preview.jpg)

Screen Time tells you how many hours you spent. Afterglow shows you where they went: the whole day is one picture, and you can point at any part of it.

| You see | It means |
|---|---|
| The horizon, left to right | The day. Its glow follows the hour, from dawn to night |
| A curtain of light | One app, always in the same color |
| How high it climbs | How long you had stayed in that app without leaving. 90 minutes reaches the top |
| The reflection in the lake | The day before, at the same hours |
| The dots at the top right | The last 28 days. Bigger means more screen time |

The menu bar shows how long you have been at the screen without a 5-minute break.

## When you walk away

macOS records the app in front even when nobody is there, which adds whole nights if something keeps your display awake. Afterglow leaves that time out of every total and shows it as a faint glow marked "Left open, not counted".

- **While Afterglow is running**, 5 minutes without keyboard, mouse or trackpad input counts as away. A playing video or a call counts as being there, for up to 3 hours without input. Keep-awake tools such as Amphetamine do not.
- **For time it was not running**, it has to guess: more than 3 hours in one app without a single switch is taken as left open. A very long film can be caught by this.

So Afterglow's totals can be lower than Apple's.

## Status

This is an early version. Reading real Screen Time data is confirmed on one Mac, running macOS 27.2.1; other versions are untested. Apple does not document these files and can change them in any macOS update. If Afterglow finds a layout it does not know, it says so instead of showing an empty day. If that happens to you, please [open an issue](../../issues/new/choose).

## Build

You need macOS 26 or later and Xcode 26 or later. Development happens on Xcode 27 and Apple silicon; other setups are untested.

```bash
xcodebuild -downloadComponent MetalToolchain   # once, if you don't have it
./build.sh
open build/Afterglow.app
```

There are no third-party dependencies and no prebuilt downloads yet.

`build.sh` signs with your first Apple Development certificate, or ad hoc if you have none. To choose another, set `CODESIGN_IDENTITY`. macOS ties Full Disk Access to the signature, so with ad hoc signing you may have to grant it again after each build.

## Give it access

Afterglow opens on a sample day. To see your own, turn on Afterglow in **System Settings > Privacy & Security > Full Disk Access**. If it is not in the list, drag the app in from the Finder. macOS may ask to reopen the app.

## Controls

| Do this | To |
|---|---|
| Move the pointer | See what you were doing at that moment |
| Drag across the sky | Measure a range, then copy or zoom into it |
| Click an app | See only its light |
| Scroll or pinch | Zoom |
| ← and → | Change day |
| ⌘T | Go to today |
| Space | Replay the day |
| Escape | Clear |

## Privacy

Full Disk Access is a broad permission, so here is exactly what Afterglow does with it.

- It reads two places: `~/Library/Application Support/Knowledge/knowledgeC.db` and `~/Library/Biome/streams/restricted/App.InFocus/local`. For each day it uses whichever covers more time.
- It never writes to them. When the database needs a temporary copy to be read safely, that copy is deleted right after the read.
- It makes no network requests and keeps no copy of your history.
- It saves one file of its own, `~/Library/Application Support/Afterglow/presence.json`: the times it was running and the times you were away, for the last 35 days. No app names. To know you are there, it asks macOS how long ago the last input was, never what it was.

The code that reads these files is in [`Sources/AfterglowCore`](Sources/AfterglowCore).

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). How it works is in [docs/DESIGN.md](docs/DESIGN.md).

## Credits

The file formats were worked out by others. Afterglow's readers are written in Swift from what these projects document:

- [screentime-archive](https://github.com/tobias-x/screentime-archive) by Tobias Franks (MIT)
- [ccl-segb](https://github.com/cclgroupltd/ccl-segb) by CCL Forensics (MIT)

Afterglow is not affiliated with or endorsed by Apple. Screen Time and macOS are trademarks of Apple Inc.

## License

[MIT](LICENSE)
