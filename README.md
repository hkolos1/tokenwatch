<div align="center">

<img src="docs/images/banner.jpg" width="100%" alt="TokenWatch: your Claude limits and spend, living in the MacBook notch.">

### Your Claude Code limits and spend, living in the MacBook notch.

<a href="https://github.com/hkolos1/tokenwatch/releases/latest"><img src="https://img.shields.io/github/v/release/hkolos1/tokenwatch?label=Download&style=for-the-badge&color=9B6BFF&labelColor=1a1530" alt="Download"></a>
<img src="https://img.shields.io/badge/macOS-14%2B-5EF2FF?style=for-the-badge&labelColor=1a1530" alt="macOS 14+">
<img src="https://img.shields.io/badge/Apple%20Silicon-native-5EF2FF?style=for-the-badge&labelColor=1a1530" alt="Apple Silicon">
<img src="https://img.shields.io/badge/telemetry-none-FFB13D?style=for-the-badge&labelColor=1a1530" alt="No telemetry">
<img src="https://img.shields.io/badge/license-MIT-FF5FA2?style=for-the-badge&labelColor=1a1530" alt="MIT">

<br><br>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/stack-light.svg">
  <img src="docs/images/stack-dark.svg" height="48" alt="macOS, Swift, GitHub, Bash, SwiftUI, Liquid Glass, Siri, Shortcuts, Swift Charts, Keychain">
</picture>

<br><br>

<img src="docs/images/island.gif" width="760" alt="Hovering the notch opens a Liquid Glass panel: weekly and session rings, API value, 14-day chart, projects, activity heatmap">

<sub>Hover the notch, or press <b>⌥⌘T</b>. Demo data.</sub>

</div>

## The notch, alive

<p align="center">
  <img src="docs/images/moments.gif" width="760" alt="Strips drop out of the notch: an agent finished, Claude needs you, a limit window reset with the ring draining and refilling">
</p>
<p align="center"><sub>An agent finishes · Claude is waiting for you · a limit resets. Quiet during Focus, invisible in screen shares.</sub></p>

## Highlights

<table>
<tr>
<td width="33%"><b>🎯 Live limits</b><br><sub>5-hour and weekly, with a "limit hit at" forecast</sub></td>
<td width="33%"><b>👥 Every account</b><br><sub>All Claude Code logins, found on their own</sub></td>
<td width="33%"><b>💸 What it's worth</b><br><sub>API value per day, project and model</sub></td>
</tr>
<tr>
<td><b>⚡ Live session</b><br><sub>Cost ticking up while the agent works</sub></td>
<td><b>✋ Claude needs you</b><br><sub>Orange pulse and a trackpad tap</sub></td>
<td><b>⏳ Cache heads-up</b><br><sub>What the next reply costs after a break</sub></td>
</tr>
<tr>
<td><b>🔥 Streaks & 🏆 achievements</b><br><sub>Ten of them, plus a Wrapped card</sub></td>
<td><b>🗣️ Siri & Shortcuts</b><br><sub>"How much Claude is left?"</sub></td>
<td><b>💶 Your currency</b><br><sub>EUR, BAM, RSD and the rest of Europe</sub></td>
</tr>
<tr>
<td><b>🔒 Private</b><br><sub>No account, no telemetry, hidden in screen shares</sub></td>
<td><b>🌗 Light, dark, Bosnian</b><br><sub>Follows macOS, or pick your own</sub></td>
<td><b>🔋 Polite</b><br><sub>Backs off on 429, slows down in Low Power</sub></td>
</tr>
</table>

## Gallery

<table>
<tr>
<td width="50%"><img src="docs/images/panel.png" alt="Expanded panel in dark mode"></td>
<td width="50%"><img src="docs/images/panel-light.png" alt="Expanded panel in light mode"></td>
</tr>
<tr><td align="center"><sub>Dark</sub></td><td align="center"><sub>Light</sub></td></tr>
<tr><td colspan="2"><img src="docs/images/settings.png" alt="Settings window in two columns: look, spend and sharing, system"></td></tr>
<tr><td colspan="2" align="center"><sub>Settings: gear in the panel, or open the app from Finder</sub></td></tr>
<tr>
<td><img src="docs/images/currency.png" alt="Currency picker: base, Balkan and European currencies with flags"></td>
<td><img src="docs/images/siri.png" alt="Asking Siri how much Claude is left; TokenWatch answers with session and weekly limits"></td>
</tr>
<tr><td align="center"><sub>Currencies at the ECB rate</sub></td><td align="center"><sub>Siri · Spotlight · Shortcuts</sub></td></tr>
<tr>
<td><img src="docs/images/recap.png" alt="Weekly recap card"></td>
<td><img src="docs/images/wrapped.png" alt="Wrapped year card with achievements"></td>
</tr>
<tr><td align="center"><sub>Weekly recap, one click</sub></td><td align="center"><sub>Wrapped, every December</sub></td></tr>
<tr><td colspan="2"><img src="docs/images/onboarding.png" alt="Three-step first-run tour"></td></tr>
<tr><td colspan="2" align="center"><sub>First-run tour</sub></td></tr>
</table>

## Install

1. Download the latest `TokenWatch-*.dmg` from [Releases](https://github.com/hkolos1/tokenwatch/releases/latest) and drag **TokenWatch** into **Applications**.
2. Open it. macOS says it *could not verify TokenWatch is free of malware*. Click **Done**.
3. Open **System Settings › Privacy & Security**, scroll to *"TokenWatch" was blocked*, click **Open Anyway** and confirm with your password.

Prefer the terminal? This does steps 2 and 3 in one go:

```sh
xattr -dr com.apple.quarantine /Applications/TokenWatch.app && open /Applications/TokenWatch.app
```

TokenWatch is ad-hoc signed, not notarized (that needs a paid Apple Developer account), so macOS asks once per version. Managed company Macs may block **Open Anyway**; then build from source below. Every notched MacBook is Apple Silicon, which is what the release targets.

<details>
<summary><b>Build from source</b></summary>

```sh
git clone https://github.com/hkolos1/tokenwatch.git
cd tokenwatch
./build.sh
open TokenWatch.app
```

`build.sh` runs a release `swift build`, assembles `TokenWatch.app` with the font and icon, and ad-hoc signs it. Move the app to `/Applications` if you want to keep it. `./dmg.sh` builds the app and packs it into `TokenWatch-<version>.dmg` for sharing.

On first launch macOS may ask whether `security` can access the "Claude Code-credentials" keychain item. Choose **Always Allow**. Launching the app from Finder opens Settings; launched at login it starts quietly.

### More accounts

Each extra Claude account is a Claude Code profile with its own config dir. Log in once and TokenWatch finds it within a minute:

```sh
alias claude-work='CLAUDE_CONFIG_DIR=~/.claude-work claude'
claude-work   # then /login with the second account
```

### Optional setup

- **Alerts:** allow TokenWatch in System Settings › Notifications if macOS does not ask.
- **Menu bar mode:** allow TokenWatch in System Settings › Menu Bar; macOS hides new status items until you do.
- **"Claude needs you":** turn on *Ping when Claude needs you* in Settings. It adds a `Notification` hook to each profile's `settings.json` (a `settings.json.tokenwatch.bak` copy is kept) and removes it again when you turn it off.
</details>

## Privacy

TokenWatch has no accounts, analytics or telemetry. It never stores or refreshes tokens: Claude Code keeps them fresh, TokenWatch only reads them.

| | |
|---|---|
| **Network** | `api.anthropic.com` for your limits. Exchange rates from the ECB (and open.er-api.com for RSD, MKD, ALL) only when you pick a currency other than USD |
| **Reads** | Claude Code tokens in the keychain, Claude Code logs and `.claude.json` (plan type only, never your email) in each profile |
| **Writes** | Its own preferences, daily totals in `~/Library/Application Support/TokenWatch/history.json` (cost, tokens, sessions, project and model names per day), PNG and CSV files when you ask for them, and the hook in `settings.json` only if you turn it on |
| **Screen** | The island is excluded from screen sharing and recordings by default |

<details>
<summary><b>Every feature</b></summary>

**In the notch**
- **Lives in the notch.** No Dock icon, no window. Two small rings sit in black "wings" on either side of the notch: the 5-hour session on the left, the weekly limit on the right. Prefer the menu bar? Switch to a status item with a popover in Settings.
- **Hover to expand.** The island springs open into a Liquid Glass panel. A narrow neck hugs the notch, so the menu bar icons next to it stay visible.
- **Dynamic Island moments.** The island drops a one-line strip when an agent finishes a turn (`Done · project · cost · time`), when a limit window resets (the ring drains, spills and refills), and, with the optional Claude Code hook, when Claude is waiting for you. While Claude waits, the glow pulses orange until work resumes.
- **Breathes while an agent works.** The glow breathes gently while a Claude Code session is writing, and pulses when a limit is in danger. Its colour comes from your wallpaper.

**Limits and money**
- **Live limits.** Reads the same usage data as Claude Code's `/usage`, refreshed every minute.
- **Pace forecast.** Projects your usage at reset and tells you when you will hit the limit at your current pace. A faint arc on each ring shows where you are heading.
- **Multiple accounts, found automatically.** Every Claude Code login (`~/.claude`, `~/.claude-work`, …) is picked up from the keychain. The panel gets a tab per account plus "all"; the wings show whichever account is closest to its limit.
- **API value.** Prices every Claude Code request in your local logs at list API rates: today, 7 days, 30 days, a 14-day chart, by project and by model, plus the live session ticking up as you work.
- **Your currency.** USD, EUR, BAM, RSD, MKD, ALL and the rest of Europe, at the day's ECB reference rate.
- **When you work.** Today's spend by hour next to a 30-day weekday × hour heatmap. Off in Settings if you want the compact panel.
- **Standup line.** One click copies "Yesterday with Claude Code: 3 sessions on api-gateway, mobile-app (+1), $12.40 API value, weekly limit at 41%." (Monday reports Friday.) Can be switched off.
- **Streaks, achievements and Wrapped.** A 🔥 day streak in the panel, ten achievements (Night owl, Weekend warrior, Token tsunami, …) that drop a gold strip from the notch when earned, and a year-in-review card in December. TokenWatch keeps its own daily totals, so the year survives Claude Code's 30-day log cleanup.
- **Weekly recap and CSV.** One click saves a shareable PNG card of your week, another exports 30 days as CSV (day × account × project × model).

**Around it**
- **Limit alerts** at 80% and 95% of each window, once per window.
- **⌥⌘T from anywhere** opens the panel and keeps it open.
- **Quiet during Focus.** No notch strips while a Focus or Do Not Disturb is on. "Claude needs you" also taps the trackpad when your finger is on it.
- **Polite polling.** Every 30 s near a limit, 60 s otherwise, and it backs off on HTTP 429 instead of hammering the endpoint. In Low Power Mode everything polls 3× less often and the island stops breathing.
- **Idle-session heads-up.** When a session sits idle past the prompt cache lifetime, the live badge shows what the next reply will cost to re-cache the context (and one strip drops from the notch if it's €0.50 or more), so you can `/compact` or start fresh instead.
- **First-run tour** shows the accounts it found and the few permissions worth granting.
- **Siri, Shortcuts and Spotlight.** "How much Claude is left in TokenWatch" answers with your session and weekly limits.
- **Hidden from screen sharing.** You see the island; Teams, Zoom, recordings and screenshots don't.
- **Hides in fullscreen** apps and videos, follows light and dark mode, speaks English and Bosnian.
- **Private by design.** No accounts, no analytics, no telemetry. See [Privacy](#privacy).
</details>

<details>
<summary><b>How it works</b></summary>

```mermaid
flowchart TD
    K["Keychain<br/>one Claude Code login per profile"] --> U["api.anthropic.com/api/oauth/usage<br/>every 60 s per account"]
    U --> L["Limits<br/>5h session, weekly<br/>30 / 60 s, backoff on 429"]
    L --> A["Alerts at 80% / 95%<br/>reset strip"]
    J["&lt;profile&gt;/projects/**/*.jsonl<br/>new lines only, every 60 s"] --> P["Parser<br/>dedupe by message + request id"]
    P --> C["Cost at list API prices<br/>input, output, cache read, cache write 5m / 1h"]
    J --> S["Live session, every 3 s<br/>turn ends on stop_reason end_turn"]
    H["Claude Code Notification hook<br/>tokenwatch://attention"] --> N["Claude needs you"]
    X["ECB eurofxref, daily<br/>only for non-USD"] --> C
    W["Desktop wallpaper<br/>strip around the notch"] --> G["Glow colour"]
    L --> I["Notch island or menu bar"]
    A --> I
    C --> I
    S --> I
    N --> I
    G --> I
```

**Pace forecast.** For a window of length `W` minutes with `t` minutes elapsed and usage `u%`, the projection at reset is `u · W / t`. When that passes 100%, the limit-hit time is `now + (100 − u) / (u / t)`. The forecast stays hidden for the first 10% of a window, where a few requests would swing it wildly.

**API value.** Each assistant message in the logs carries its token usage. TokenWatch prices it with the model's list rates: cache reads at the model's read price, 5-minute cache writes at 1.25× input, 1-hour cache writes at 2× input, and fast mode at 2×. On a subscription plan this is what the same work would have cost on the API, not what you were billed.

| Panel | Window | Source |
|---|---|---|
| Rings, forecast | Current 5h and 7-day windows | Live usage endpoint |
| API value | Today, 7 days, 30 days, 14-day chart | Local logs |
| Projects, models | Last 30 days | Local logs, grouped by working directory and model |
| Live session | Newest session written in the last 3 h, subagents included | Local logs |

> [!NOTE]
> The usage endpoint is the one Claude Code itself uses. It is undocumented and may change without notice.
</details>

<details>
<summary><b>Tech stack and requirements</b></summary>

| | |
|---|---|
| **Language** | Swift 6 (Swift 5 language mode) |
| **UI** | SwiftUI hosted in a borderless, non-activating `NSPanel` above the menu bar, Liquid Glass (`glassEffect`) on macOS 26+, material below |
| **Charts** | Swift Charts |
| **Animation** | Custom animatable `Shape` for the island, `TimelineView` for spinners and pulse |
| **Wallpaper colour** | `NSWorkspace.desktopImageURL`, ImageIO thumbnail, saturation-weighted average |
| **Auth** | `/usr/bin/security` reads the Claude Code credentials from the login keychain, per profile |
| **System** | `UserNotifications` for alerts, App Intents for Siri and Shortcuts, `SMAppService` for launch at login |
| **Font** | [JetBrains Mono](https://github.com/JetBrains/JetBrainsMono), bundled via `ATSApplicationFontsPath` |
| **Build** | Swift Package Manager plus `build.sh`, which assembles the `.app`, generates App Intents metadata and ad-hoc signs it |
| **Dependencies** | None |

| | |
|---|---|
| macOS | 14 or later |
| Mac | A notched MacBook. On other displays the island sits at the top centre of the screen |
| Claude | Claude Code logged in with a Claude plan, so the OAuth token exists in the keychain |
| To build | Swift 6. Full Xcode for Siri and Shortcuts (the App Intents metadata tool ships only with Xcode); without it the build still works, minus Siri |
</details>

<details>
<summary><b>Development: flags, tests, layout</b></summary>

| Flag | What it does |
|---|---|
| `--dump` | Prints accounts, cost per account, the live session, wallpaper glow and live limits to stdout, then exits |
| `--pin` | Keeps the panel expanded, useful for screenshots and UI work |
| `--demo` | Uses fake but plausible data (two accounts), used for the images in this README |
| `--recap` | Writes the weekly recap PNG to Downloads, then exits |
| `--csv` | Prints 30 days of usage as CSV (USD) to stdout, then exits |
| `--wrapped` | Writes the Wrapped card for this year to Downloads, then exits |
| `--onboarding` | Opens the first-run tour even if you have seen it |
| `--hook on\|off` | Installs or removes the Claude Code Notification hook in every profile, then exits |
| `tokenwatch://toggle` | URL that opens or closes the panel (Raycast, Shortcuts, scripts) |
| `TW_DIR=<dir>` | Points `--dump` and `--hook` at one profile dir instead of the discovered ones |

`tests/check.sh` builds a debug binary and checks log pricing, turn detection, the standup line, streaks, CSV export and the hook installer against throwaway profiles.

```sh
./TokenWatch.app/Contents/MacOS/TokenWatch --dump
./TokenWatch.app/Contents/MacOS/TokenWatch --demo --pin
./tests/check.sh
```

```
Sources/
  App.swift                App delegate, notch panel, menu bar mode, hot key, CLI flags (--dump, --csv, --hook)
  Store.swift              State, polling schedule, live session, peeks, resets
  Claude.swift             Account discovery (keychain + config dirs), usage endpoint
  LogScanner.swift         Incremental JSONL reader, pricing, aggregation, CSV
  Currency.swift           ECB rates, money formatting, list prices
  Integrations.swift       Alerts, Claude Code hook, Siri / Shortcuts intent
  L10n.swift               English / Bosnian strings
  Models.swift, Helpers.swift
  Look.swift               Palette, island shape, rings, spinners
  NotchViews.swift         Island, expanded panel, activity row, header buttons
  Settings.swift           Settings window, tour, currency picker, toggles, buttons
  Recap.swift              Weekly recap card, standup line
  Wrapped.swift            Daily history, streaks, achievements, Wrapped card
Fonts/                     JetBrains Mono (OFL)
design/                    App icon source (fuel-gauge.html), banner and icon explorations
docs/images/               README images
build.sh                   Build and bundle TokenWatch.app, incl. App Intents metadata
dmg.sh                     Build and pack TokenWatch-<version>.dmg
tests/check.sh             Smoke test with a throwaway profile
```

To regenerate the app icon, open `design/fuel-gauge.html?export` in Chrome to get the 1024 px render, then build the `.icns` with `iconutil`.
</details>

## Brand

Near-black surfaces, neon cyan to violet accents, warm amber and red for warnings, JetBrains Mono throughout.

| Ink | Cyan | Violet | Amber | Pink | Red |
|---|---|---|---|---|---|
| `#000000` | `#5EF2FF` | `#9B6BFF` | `#FFB13D` | `#FF5FA2` | `#FF3B5C` |

## License

The source code is under the [MIT License](LICENSE). The TokenWatch name, the app icon and the brand images are not part of that license. JetBrains Mono is under the [SIL Open Font License](Fonts/OFL.txt).

---

<sub>TokenWatch is an independent personal project and is not affiliated with, endorsed by, or sponsored by Anthropic or Apple Inc. Claude and Claude Code are trademarks of Anthropic. MacBook and macOS are trademarks of Apple Inc. Prices are list API prices hardcoded at the time of writing and may be out of date.</sub>
