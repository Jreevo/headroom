# Headroom

A lightweight, native macOS menu bar app that monitors and **combines** AI usage limits across multiple authenticated accounts in one view—with **zero account swapping** and **zero T3 Code dependency**.

## Supported Providers
- **Claude** (multi-account via `CLAUDE_CONFIG_DIR` profiles like `~/.claude-work` and `~/.claude-personal`, polling each profile's macOS Keychain entry concurrently)
- **Codex** (single or multi-account via `CODEX_HOME` and `codex app-server` JSON-RPC)
- **Cursor** (local `cursor-access-token` Keychain entry or Cursor IDE `state.vscdb`)
- **Antigravity** (standalone OAuth `oauth_creds.json` -> Google Code Assist quota API)

## Features
- **Simultaneous multi-account polling** — no swapping active profiles
- **Combined headroom rollup** — weighted or equal pooling across accounts (e.g., total remaining capacity across all Claude accounts)
- **`BEST` account highlight** — immediately flags which account has the most effective headroom right now
- **Portable config** at `~/.config/headroom/config.json`

## Build & Run
```bash
chmod +x scripts/build-app.sh
./scripts/build-app.sh
open dist/Headroom.app
```

## CLI Probe (sanitized live check)
```bash
dist/Headroom.app/Contents/MacOS/Headroom --probe
```

## License

MIT. See [LICENSE](LICENSE). Made by [Vanta Omega](https://vantaomega.com).
