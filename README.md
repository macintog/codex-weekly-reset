# Codex Weekly Reset

A native macOS menu bar app for seeing how much weekly Codex capacity remains, when the regular reset happens, and whether a banked reset is about to expire.

![Codex Weekly Reset website showing the app preview and download button](website/assets/codex-weekly-reset-website.png)

The menu bar shows your remaining weekly capacity as a nine-cell grid, a percentage, or both. Open the overview to compare remaining weekly capacity with the time left before your next reset, see when Codex is using credits, track your 5-hour limit and reset time, and check your credit balance. Expand the list of banked resets to see each deadline.

In Settings, choose when to get alerts for low, exhausted, or restored capacity. You can also turn on notifications for new banked resets and reminders before they expire.

The app reads your limits from the live Codex app server and tells you when a read fails. It checks for signed updates in the background. You can also check for updates in Settings.

This is an independent utility. It is not affiliated with, endorsed by, or supported by OpenAI.

## Download

[**Download Codex Weekly Reset 0.1.10**](https://macintog.github.io/codex-weekly-reset/downloads/CodexWeeklyReset.zip)

Requires macOS 14 or later. The release app is Developer ID signed, Apple-notarized, and stapled. See the [0.1.10 release notes](https://github.com/macintog/codex-weekly-reset/releases/tag/v0.1.10).

## What’s New

- **0.1.10:** See when Codex is using credits, track your 5-hour limit and reset time, and check your credit balance.

## Run

```bash
./script/build_and_run.sh
```

Useful modes:

```bash
./script/build_and_run.sh --build
./script/build_and_run.sh --build-release
./script/build_and_run.sh --verify
./script/build_and_run.sh --logs
./script/build_and_run.sh --telemetry
./script/build_and_run.sh --developer-id
```

`--build` assembles an ad-hoc signed test app without launching it or stopping the running app. Every build includes a source fingerprint for exact-build promotion.

`--build-release` stages an optimized test app without launching it. It removes debug information and checks for local build paths before signing.

`--developer-id` stages the app without launching it and signs it with the configured Developer ID identity. Override with `CODEX_WEEKLY_RESET_APPLE_TEAM_ID` or `CODEX_WEEKLY_RESET_DEVELOPER_ID_APPLICATION_IDENTITY` when needed.

## Test

```bash
swift test
```

Fixture mode is available for deterministic UI checks:

```bash
CODEX_WEEKLY_RESET_FIXTURE=/path/to/rate-limits.json ./script/build_and_run.sh --verify
```
