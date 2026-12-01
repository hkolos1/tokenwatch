<div align="center">

<img src="docs/images/banner.jpg" width="100%" alt="TokenWatch: your Claude limits and spend, living in the MacBook notch.">

<br>

A macOS notch app that shows your live Claude plan limits, predicts when you will hit them, and turns your local Claude Code logs into a spend dashboard, all from a Dynamic Island–style panel around the MacBook notch.

<br>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/stack-light.svg">
  <img src="docs/images/stack-dark.svg" height="48" alt="macOS, Swift, GitHub, Bash">
</picture>

</div>

## Features

- **Lives in the notch.** No Dock icon, no menu bar item, no window. Two small rings sit in black "wings" on either side of the notch: the 5-hour session on the left, the weekly limit on the right.
- **Hover to expand.** The island springs open below the menu bar into a full panel. A narrow neck hugs the notch, so the menu bar icons next to it stay visible.
- **Live limits.** Reads the same usage data as Claude Code's `/usage`, refreshed every minute.
- **Pace forecast.** Projects your usage at reset and tells you when you will hit the limit at your current pace. A faint arc on each ring shows where you are heading.
- **API value.** Prices every Claude Code request in your local logs at list API rates: today, 7 days, 30 days, a 14-day chart, and a breakdown by project and by model.
- **Ambient glow.** The glow under the island takes its colour from your wallpaper and pulses when a limit is in danger.
- **Honest freshness.** The last update time is always shown, with loading spinners and skeletons while data arrives.
- **Private by design.** No accounts, no analytics, no telemetry. The only network call goes to Anthropic.

<p align="center">
  <img src="docs/images/collapsed.png" alt="Collapsed: two rings in the wings beside the notch" width="720">
</p>

<p align="center">
  <img src="docs/images/panel.png" alt="Expanded panel: weekly and session rings, API value, 14-day chart, projects and models" width="720">
</p>

<p align="center"><sub>Collapsed and expanded, shown with demo data (<code>--demo</code>).</sub></p>

## How it works

```mermaid
flowchart TD
    K["Keychain<br/>Claude Code OAuth token"] --> U["api.anthropic.com/api/oauth/usage<br/>every 60 s"]
    U --> L["Limits<br/>5h session, weekly, per-model weekly"]
    J["~/.claude/projects/**/*.jsonl<br/>every 5 min, cached by mtime"] --> P["Parser<br/>dedupe by message + request id"]
    P --> C["Cost at list API prices<br/>input, output, cache read, cache write 5m / 1h"]
    W["Desktop wallpaper<br/>strip around the notch"] --> G["Glow colour"]
    L --> I["Notch island"]
    C --> I
    G --> I
```

**Pace forecast.** For a window of length `W` minutes with `t` minutes elapsed and usage `u%`, the projection at reset is `u · W / t`. When that passes 100%, the limit-hit time is `now + (100 − u) / (u / t)`. The forecast stays hidden for the first 10% of a window, where a few requests would swing it wildly.

**API value.** Each assistant message in the logs carries its token usage. TokenWatch prices it with the model's list rates: cache reads at the model's read price, 5-minute cache writes at 1.25× input, 1-hour cache writes at 2× input, and fast mode at 2×. On a subscription plan this is what the same work would have cost on the API, not what you were billed.

| Panel | Window | Source |
|---|---|---|
| Rings, forecast | Current 5h and 7-day windows | Live usage endpoint |
| API value | Today, 7 days, 30 days, 14-day chart | Local logs |
| Projects, models | Last 30 days | Local logs, grouped by working directory and model |

> [!NOTE]
> The usage endpoint is the one Claude Code itself uses. It is undocumented and may change without notice.

## Tech stack

| | |
|---|---|
| **Language** | Swift 6 (Swift 5 language mode), single source file |
| **UI** | SwiftUI hosted in a borderless, non-activating `NSPanel` above the menu bar |
| **Charts** | Swift Charts |
| **Animation** | Custom animatable `Shape` for the island, `TimelineView` for spinners and pulse |
| **Wallpaper colour** | `NSWorkspace.desktopImageURL`, ImageIO thumbnail, saturation-weighted average |
| **Auth** | `/usr/bin/security` reads the Claude Code credentials from the login keychain |
| **Font** | [JetBrains Mono](https://github.com/JetBrains/JetBrainsMono), bundled via `ATSApplicationFontsPath` |
| **Build** | Swift Package Manager plus `build.sh`, which assembles and ad-hoc signs the `.app` |
| **Dependencies** | None |

## Requirements

| | |
|---|---|
| macOS | 14 or later |
| Mac | A notched MacBook. On other displays the island sits at the top centre of the screen |
| Claude | Claude Code logged in with a Claude plan, so the OAuth token exists in the keychain |
| To build | Xcode Command Line Tools with Swift 6 |

## Install from source

```sh
git clone https://github.com/hkolos1/tokenwatch.git
cd tokenwatch
./build.sh
open TokenWatch.app
```

`build.sh` runs a release `swift build`, assembles `TokenWatch.app` with the font and icon, and ad-hoc signs it. Move the app to `/Applications` if you want to keep it.

On first launch macOS may ask whether `security` can access the "Claude Code-credentials" keychain item. Choose **Always Allow**.

## Development

| Flag | What it does |
|---|---|
| `--dump` | Prints today / 7d / 30d cost, top projects, models, wallpaper glow and live limits to stdout, then exits |
| `--pin` | Keeps the panel expanded, useful for screenshots and UI work |
| `--demo` | Uses fake but plausible data, used for the images in this README |

```sh
./TokenWatch.app/Contents/MacOS/TokenWatch --dump
./TokenWatch.app/Contents/MacOS/TokenWatch --demo --pin
```

```
Sources/TokenWatch.swift   Models, log scanner, live limits, notch window and views
Fonts/                     JetBrains Mono (OFL)
design/                    App icon source (fuel-gauge.html), banner and icon explorations
docs/images/               README images
build.sh                   Build and bundle TokenWatch.app
```

To regenerate the app icon, open `design/fuel-gauge.html?export` in Chrome to get the 1024 px render, then build the `.icns` with `iconutil`.

## Privacy

TokenWatch has no accounts, analytics or telemetry. It reads your Claude Code token from the keychain only to call Anthropic's usage endpoint, and reads your local Claude Code logs to compute costs. Nothing is written to disk and nothing leaves your Mac except that one request to `api.anthropic.com`.

## Brand

Near-black surfaces, neon cyan to violet accents, warm amber and red for warnings, JetBrains Mono throughout.

| Ink | Cyan | Violet | Amber | Pink | Red |
|---|---|---|---|---|---|
| `#000000` | `#5EF2FF` | `#9B6BFF` | `#FFB13D` | `#FF5FA2` | `#FF3B5C` |

## License

The source code is under the [MIT License](LICENSE). The TokenWatch name, the app icon and the brand images are not part of that license. JetBrains Mono is under the [SIL Open Font License](Fonts/OFL.txt).

---

<sub>TokenWatch is an independent personal project and is not affiliated with, endorsed by, or sponsored by Anthropic or Apple Inc. Claude and Claude Code are trademarks of Anthropic. MacBook and macOS are trademarks of Apple Inc. Prices are list API prices hardcoded at the time of writing and may be out of date.</sub>
