# Headroom

A lightweight, native macOS menu bar app that monitors and **combines** AI usage limits across multiple authenticated accounts in one view—with **zero account swapping** and **zero T3 Code dependency**.

## Download

**[Download Headroom for Mac](https://github.com/Jreevo/headroom/releases/latest/download/Headroom.zip)** (signed and notarized, Apple silicon and Intel, macOS 14 or later). Unzip it, move Headroom.app to Applications, and open it. It reads the sign-ins of the tools below that are already on your Mac; macOS asks once before it can read each one.

## Supported Providers
- **Claude** (multi-account via `CLAUDE_CONFIG_DIR` profiles like `~/.claude-work` and `~/.claude-personal`, polling each profile's macOS Keychain entry concurrently)
- **Codex** (single or multi-account via `CODEX_HOME` and `codex app-server` JSON-RPC)
- **Cursor** (local `cursor-access-token` Keychain entry or Cursor IDE `state.vscdb`)
- **Antigravity** (standalone OAuth `oauth_creds.json` -> Google Code Assist quota API)
- **DeepSeek** (prepaid credit balance via `api.deepseek.com/user/balance`; reads the API key T3 Code already stores, or one pasted in Settings)

## Features
- **Simultaneous multi-account polling** — no swapping active profiles
- **Automatic Claude login renewal** — when an idle profile's login lapses, Headroom briefly runs that profile's own `claude` CLI to renew it (no model call, no quota spent)
- **Reset-aware Claude pool** (optional) — if you run [CLIProxyAPI](https://github.com/router-for-me/CLIProxyAPI) with several Claude logins, Headroom can send new sessions to the account whose weekly limit resets soonest
- **Combined headroom rollup** — weighted or equal pooling across accounts (e.g., total remaining capacity across all Claude accounts)
- **`BEST` account highlight** — immediately flags which account has the most effective headroom right now
- **Portable config** at `~/.config/headroom/config.json`

## Build & Run
```bash
chmod +x scripts/build-app.sh
./scripts/build-app.sh
open dist/Headroom.app
```

## Release (signed + notarized download)
```bash
NOTARY_PROFILE=<profile> scripts/release.sh --publish
```
Builds a universal app (Apple silicon + Intel), signs it with a Developer ID, notarizes and staples it, and attaches the zip to a GitHub release. See the header of `scripts/release.sh` for the credentials it needs.

## CLI Probe (sanitized live check)
```bash
dist/Headroom.app/Contents/MacOS/Headroom --probe
```

## License

MIT. See [LICENSE](LICENSE). Made by [Vanta Omega](https://vantaomega.com).
