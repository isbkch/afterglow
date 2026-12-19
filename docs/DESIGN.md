# How Afterglow works

## Layout

| Part | Holds |
|---|---|
| `Sources/AfterglowCore` | Reading the stores, day totals and the scene's numbers. No UI |
| `Sources/Afterglow` | The SwiftUI app, the Metal renderer and the snapshot command |
| `Shaders/Scene.metal` | The picture |

## Why an aurora

Time stays on a straight axis, so the spectacle is also the chart, and the reflection gives a fair comparison with the day before. Two other ideas were dropped: apps as orbiting planets lose the time of day, and a flight over terrain hides half of it.

A curtain's height is how deep into an unbroken stretch that moment is, so long focus rises and quick switching stays low.

## Data

macOS has no public API for reading Screen Time: the DeviceActivity reporting types are marked unavailable on macOS. Afterglow reads two local stores instead.

- **knowledgeC.db**, table `ZOBJECT`, stream `/app/usage`. Rows whose source has a device ID come from other devices and are skipped.
- **App.InFocus**, a Biome stream of SEGB v2 files holding protobuf focus events. Records with a bad checksum, deleted records and system overlays are skipped. SEGB v1 is not supported.

Sessions are split at local midnight. For each day the store with more time wins; the two are never added together. Both stores need Full Disk Access, and macOS keeps about four weeks of history.

## Time with nobody there

The stores hold which app was in front, not whether anyone was looking. `PresenceLog` records what Afterglow sees once a minute: when it was watching, and when there was no input for 5 minutes. `separatingLeftOpen` then moves time out of `sessions` and into `leftOpen`, so every total, stretch, switch and break follows without knowing about it.

Watched time is trusted: four hours in one app with input is four hours. The 3-hour rule applies only to unwatched time, and a run is judged across midnight.

## No silent failure

Access denied, no usage yet, and an unknown layout each have their own message. Sample data is always labeled "Sample day".

## Limits

No blocking, goals, scores or notifications. No iPhone usage, accounts or sync.
