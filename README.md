# Juicebars

[![macOS checks](https://github.com/Rasalas/juicebar/actions/workflows/build.yml/badge.svg)](https://github.com/Rasalas/juicebar/actions/workflows/build.yml)

A native macOS menu bar app for coding-tool usage and provider quotas. See your remaining quota, catch approaching limits and compare activity across your computers.

**Early preview · macOS 14+ · SwiftUI/AppKit · MIT license**

Juicebars is open source. Direct downloads and updates are free. Mac App Store distribution is on hold while equivalent, provider-compliant integrations remain unresolved. There is no paid feature gate, required donation or Juicebars account. Windows and Linux are possible future ports, not supported platforms today.

## What it does

- A colored menu bar line for each limit, in a stable provider order. In Settings → Menu bar, pick individual limits, show only weekly limits or hide an account’s lines. Switching back to Custom restores your selections. Click the menu bar icon to see all limits, reset times and the expected balance for steady usage.
- A weekly reach estimate for Claude and Codex: when the remaining 5-hour windows can barely use up the week, the 5-hour bar shows a weekly target, and the week bar marks quota that will expire even with full use. The ratio is learned from your own history and is approximate; it shifts with the model mix ([details](docs/activity-and-costs.md#wochenreichweite)).
- An optional work schedule per account. Choose working days and hours in the account editor; a green diamond marks the daily target or reserve, with the daily allocation, free-day buffer and estimated extra quota use in the popover. Off by default.
- Warnings at a configurable usage threshold, ahead of steady consumption, or when your current pace is likely to exhaust a limit soon. Optional sound, quiet hours and expiry reminders for banked resets.
- Combined local Codex, Claude, OpenCode, Pi, Gemini CLI, Cline, Roo Code, Kilo and Qwen Code history, daily charts and an activity calendar. Imports run at startup and every five minutes after completion; cached results survive restarts.
- Additional local log folders with a choice of supported formats, including compatible tools such as Tau. Duplicate entries count once across manual and automatic discovery.
- Optional SSH sources using existing host aliases. The remote collector returns usage metadata, not conversations.
- A theoretical API-cost equivalent based on model-specific token types and published standard prices. Confirmed alpha-model aliases are resolved retrospectively. Usage without a logged estimate or known model price stays unpriced.
- Redeem a Codex reset credit from Reset credits, with confirmation before spending it.
- Sign in to Codex or Claude for a specific profile from Accounts. Add the expected email to get a warning when a profile uses another login. Two accounts sharing one login are flagged as well.
- Multiple accounts, provider error isolation, request timeouts and backoff. No analytics or advertising.

The interface supports English and German, follows the system language and offers an override in Settings. Confirmed names and API prices update through a signed data catalog.

[Website](https://rasalas.github.io/juicebar/) · [Setup & help](https://rasalas.github.io/juicebar/help.html)

![Juicebars overview with sample data](site/assets/overview.png)

## Install or build

Download the [latest macOS preview](https://github.com/Rasalas/juicebar/releases/latest). The official DMG is for Apple Silicon, signed with Developer ID and notarized by Apple. Open it, drag Juicebar.app to Applications, eject the disk image and launch Juicebars from Applications. App updates are delivered through Sparkle and remain free.

The first release was verified on the development Mac, including an installed old-to-new update. Broader hardware and macOS-version testing is still needed. CI artifacts are development builds, not official downloads.

To build from source, install Xcode with the Swift 6 toolchain on macOS 14 or newer. The package still compiles in Swift 5 language mode:

```sh
git clone https://github.com/Rasalas/juicebar.git
cd juicebar
swift test
bash scripts/build-app.sh
mkdir -p "$HOME/Applications"
ditto dist/Juicebar.app "$HOME/Applications/Juicebar.app"
(cd "$HOME" && open "$HOME/Applications/Juicebar.app")
```

Quit an existing Juicebars instance before replacing it. A source build uses an ad-hoc signature and does not replace itself through the official updater. Rebuild from a newer source tag to update. Install locally before launching; starting the build bundle on an external drive may trigger a macOS removable-media prompt.

```sh
# Synthetic data, without provider requests or persistent settings
open -n "$HOME/Applications/Juicebar.app" --args --demo
# Read-only diagnostics; use the locally installed app
(cd "$HOME" && "$HOME/Applications/Juicebar.app/Contents/MacOS/Juicebar" --diagnose)
```

Enable notifications explicitly in **Warnings → Enable**, or **Warnungen → Aktivieren**. macOS Focus and display-sharing settings can suppress banners and sounds even if a notification appears in Notification Center.

## Codex usage in the terminal

Juicebars 0.1.20 and later include the read-only Codex command. After updating in the app or installing the DMG, link the command once. The link follows future app updates. For a per-user installation, replace `/Applications/Juicebar.app` with `"$HOME/Applications/Juicebar.app"` or run `bash scripts/install-cli.sh "$HOME/Applications/Juicebar.app"` from the source checkout.

```sh
mkdir -p "$HOME/.local/bin"
ln -s /Applications/Juicebar.app/Contents/MacOS/juicebars "$HOME/.local/bin/juicebars"
export PATH="$HOME/.local/bin:$PATH"  # add to ~/.zshrc if needed
juicebars --help
juicebars usage --provider codex
juicebars usage --offline --format json
juicebars usage --refresh --format json
```

For a source checkout without installation, use `swift run juicebars usage`. The command uses the existing Codex login and Juicebars profile. With multiple enabled Codex accounts, specify a unique label, for example `--account "Personal"`. The optional `--source oauth` selects that same Codex integration. No separate token or CodexBar installation is needed. Credits are the personal Codex balance in Credits, independent of API organization costs. The CLI cannot spend a reset.

- While Juicebars is running, ordinary calls only read its last saved observation. With the app closed, the CLI reads once from Codex and saves the result if the observation is missing or stale (currently older than 17 minutes).
- `--refresh` requests an update even with fresh data. The running app handles the request, or the CLI performs it once if the app is closed. An older running app without CLI support returns `appUnavailable`. Concurrent requests share a read and provider cooldowns still apply. The CLI never launches the app or starts a polling loop.
- `--offline` only reads the local cache, even when empty. It cannot be combined with `--refresh`.

Read a fresh balance and inspect free resets with [jq](https://jqlang.org/). JSON timestamps use UTC. Check `freshness`, `observedAt`, `ageSeconds` and `error` before using a value.

```sh
juicebars usage --format json | jq -e 'select(.freshness == "fresh" and .error == null) | .credits.balance'
juicebars usage --format json | jq '{freshness, error, resets: .resets}'
juicebars usage --format json | jq '.resets.available[] | .expiresAt'
juicebars usage --format json | jq '.limits[]? | {kind, usedPercent, resetsAt, stale}'
```

Unknown values are `null`. The provider may report more resets in `availableCount` than it lists. Check `resets.details` for missing, partial or stale data. Expired entries are excluded. If an update fails, the last observation stays available with an error and, when known, `retryAt`. Exit status is 0 for an available reading (including a marked stale one), 1 for a missing reading or error, and 2 for invalid arguments.

## Refresh screenshots

On macOS with the Swift 6 toolchain and Python 3.9 or later:

```sh
python3 scripts/update-screenshots.py
# Also update the German portfolio page in its sibling checkout:
python3 scripts/update-screenshots.py --portfolio ../tbuck-www
```

This builds the current app and renders its real views offscreen with synthetic data in English and German. It refreshes the website images, screenshot drafts and HTML image dimensions. No desktop capture, provider login or changes to your accounts are involved. The command does not commit or publish; review the resulting images first.

## Connections

| Provider | Data | Prerequisite or limitation |
| --- | --- | --- |
| ChatGPT / Codex | Reported quota windows and banked reset expiry | Logged-in Codex CLI; app-server integration tested with 0.157.0 |
| Claude subscription | Short, weekly and additional model limits; plan tier | Logged-in Claude Code CLI; experimental usage interface tested with 2.1.283 |
| Claude reset offers | Manual expiry reminders | Automatic reset inventory is not available; no subscription-token extraction or private reset endpoint |
| Google Antigravity | Five-hour and weekly limits by model group | Google sign-in in [Antigravity CLI](https://antigravity.google/docs/cli/commands/usage/) 1.5.22 or later. A compatible CLI installed by T3 Code also works |
| Devin | Last reported daily and weekly quotas and resets | Experimental, read-only local Devin CLI status. Freshness depends on Devin |
| OpenCode Go | Short, weekly and monthly quota | Active Go subscription and local OpenCode Go API key, or a key entered in Juicebars |
| OpenCode Zen | Local activity and estimated API equivalent | No verified balance endpoint |
| Pi / Tau | Local activity and estimated API equivalent | Pi-format session logs; no separate Pi quota integration |
| Gemini CLI / Qwen Code | Local activity and model-based API equivalent where priced | Gemini JSON/JSONL and Qwen JSONL logs |
| Cline | Local activity and logged cost estimates | Current SDK v1 `*.messages.json`; older extension logs are not supported |
| Roo Code | Local activity and logged cost estimates | `ui_messages.json`; per-request model names are unavailable |
| Kilo | Local activity and logged cost estimates | Current SQLite format; older extension logs are not supported |
| OpenRouter | Balance and total spending | Management key; not live-verified yet |
| OpenAI / Anthropic API | Organization costs for the current UTC month and a user-set budget | Appropriate admin key, not an ordinary model key; not live-verified yet |

Juicebars does not send model prompts to measure quota. Local token counts are not converted into subscription percentages. Additional limits in supported response structures appear dynamically; new authentication methods or incompatible schemas need adapter changes. Private or experimental provider interfaces can change without notice.

Open **Accounts → Found on this Mac** to add a detected Antigravity or Devin installation. Both are also available under **Add account**. Saving an enabled account starts quota checks. Antigravity uses the CLI's current Google login, which can differ from a T3 Code profile. For an older standalone CLI, run `agy update` or select a compatible executable under **Advanced setup**. Devin shows the most recently cached account in the selected folder. Check `/usage` in Devin if its readings are old. Neither connection imports conversations or token history.

## History and estimates

Imports cover the most recent 90 days. Missing or deleted source logs cannot always be reconstructed. Claude's statistics cache can fill completely missing days, but those aggregates include user/tool messages and cannot always be priced. OpenCode SQLite is opened read-only with bounded queries. Cached metadata and deduplication reduce repeated work and retain already-imported data when a source is temporarily unavailable.

Pi reads `~/.pi/agent/sessions` or the directories selected by `PI_CODING_AGENT_DIR` and `PI_CODING_AGENT_SESSION_DIR`. Add other session locations under **Usage → Additional log folders**. Pi imports responses, tool usage, compactions, branch summaries and standalone usage records. Fork copies count once. Tool usage and cache warming do not add model responses.

API equivalents use the current catalog of standard prices, not historical invoices. Pi, Cline, Roo Code and Kilo use their logged cost estimates when present, including an explicit zero, and fall back to the catalog when absent. Subscription usage is also shown as an API equivalent, never as an invoice. Coverage is displayed, and unpriced usage is not presented as zero cost. Cache and reasoning semantics differ by provider. See [activity and costs](docs/activity-and-costs.md) and [history/SSH](docs/activity-history.md).

Supported paths, environment overrides and format limits are listed in [history/SSH](docs/activity-history.md). The [source review](docs/coding-tool-logs.md) also explains why Cursor, Copilot CLI and Aider need different integrations.

## Privacy and operation

Usage metadata and settings stay under `~/Library/Application Support/Juicebar`. Keys entered in the app go to macOS Keychain. Provider integrations may read existing CLI credentials and contact the selected providers. No conversation contents are retained by Juicebars. [Privacy details](PRIVACY.md).

Warnings need the app to be running. Juicebars does not wake a sleeping Mac. Predictions require enough fresh measurements in the same limit window; missing or stale data remains identifiable.

## Contribute and support

[Contributing](CONTRIBUTING.md) covers provider adapters and synthetic tests. [Security reports](SECURITY.md) should be private. The core models and rules are separated from the UI, but the core package still contains macOS-specific transport and Keychain code.

- [GitHub Sponsors](https://github.com/sponsors/Rasalas) for ongoing support.
- [One-time contribution](https://buymeacoffee.com/tbuck91j).
- A future store purchase will support development while all direct-version updates remain available without payment.

[Distribution plan](docs/distribution.md) · [Release procedure](docs/releasing.md) · [Validation](docs/validation.md) · [Provider contracts](docs/integration-contracts.md) · [Technology choice](docs/technology-choice.md)

Juicebars is an independent project, not an official product of the connected providers. See [LICENSE](LICENSE) and [third-party notices](THIRD_PARTY_NOTICES.md).

## Branding

The three bars use blue `#6BA8FF`, terracotta `#ED9E73` and lavender `#B3A3DF` on `#242824`. The logo has fixed colors; provider colors in the menu bar still identify the connected sources.

`scripts/make-icon.swift` defines the artwork and generates the SVG, app PNG and macOS icon from the same geometry:

```sh
swift scripts/make-icon.swift .artifacts/branding --update-assets
```

Refresh screenshots after changing the artwork. The bundle identifier, executable name, data directory and existing project URLs retain `juicebar` for compatibility.
