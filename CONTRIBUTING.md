# Contributing

Bug reports and pull requests are welcome. For a large change, open an issue first so we can agree on it.

## Never share your Screen Time files

`knowledgeC.db` and the Biome files hold a detailed history of what you do. Do not attach them to an issue or commit them, even in part. Tests build their own files; see `ScreenTimeStoreTests.swift`.

## Most useful right now

Telling us whether Afterglow reads your real data: your macOS version, your Mac model, and whether the totals roughly match System Settings > Screen Time.

## Working on the code

```bash
swift test      # core tests, plus pointer tests that need a logged-in desktop
./build.sh      # builds build/Afterglow.app
```

To look at the picture without opening the app:

```bash
build/Afterglow.app/Contents/MacOS/Afterglow --snapshot out.png --day-offset 2 --time 21:30
```

Other flags: `--size 1728x1117`, `--scale 2`, `--clean`, `--hover 14:20`, `--select 14:00-16:00`, `--access`. Snapshots always use sample data, so they are safe to share. The command also prints the GPU time for the frame.

## Rules for changes

- No network code.
- Never write to Apple's files.
- Anything that cannot be read is reported to the user, never shown as an empty day.
- A change to the numbers or the readers comes with a test.
- A change to the picture comes with a snapshot, and stays under 8 ms of GPU time at 3456 x 2234 on an M5 Max.

Contributions are released under the [MIT License](LICENSE).
