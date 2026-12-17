<p align="center">
  <img src=".github/assets/logo.png" width="128" height="128" alt="Egron logo">
</p>

<h1 align="center">Egron</h1>

<p align="center">
  <strong>An open source firewall and network monitor for macOS.</strong><br>
  See every connection your Mac makes, and decide which ones go out.
</p>

<p align="center">
  <a href="https://github.com/Azzurriii/egron/releases/latest"><img src="https://img.shields.io/github/v/release/Azzurriii/egron?label=release" alt="Latest release"></a>
  <a href="https://github.com/Azzurriii/egron/actions/workflows/ci.yml"><img src="https://github.com/Azzurriii/egron/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <img src="https://img.shields.io/badge/macOS-15%2B-black?logo=apple" alt="macOS 15+">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-AGPL--3.0--or--later-blue" alt="License: AGPL-3.0-or-later"></a>
</p>

<p align="center">
  <a href="https://github.com/Azzurriii/egron/releases/latest"><strong>Download</strong></a> |
  <a href="https://getegron.com">Website</a> |
  <a href="https://github.com/Azzurriii/egron/issues">Report a bug</a>
</p>

<p align="center">
  <img src=".github/assets/map.webp" width="900" alt="Egron Map: a 3D globe of the last 12 months of connections from the Mac, with the cities in the United States listed by connections and data">
</p>

Egron shows you which apps on your Mac talk to which servers, and lets you block the ones you don't want. When something new tries to connect, it can stop and ask you first.

The firewall is free, with no limits and no trial. Egron Pro is a one-time purchase that pays for the project. The code is open source, so you can also build every feature yourself.

## What it does

- **Network Monitor**: live connections by app or server, with traffic and the rule that matched.
- **Alerts**: hold new connections until you allow or deny them, once, for a while, or for good.
- **Rules**: by app, host, domain, IP range, port, protocol or direction. The most specific rule wins.
- **Known Trackers**: block analytics and ad servers, and see which apps contact them.
- **Encrypted DNS**: send lookups to Quad9, Cloudflare, Google, NextDNS or your own server over HTTPS, TLS or QUIC.
- **Map and Traffic**: where your data goes, by country or city, with 12 months of history per app.
- **Menu bar**: live traffic, recent blocks, and quick mode and pause controls. The menu bar item shows live speed, a graph (Lines, Stream or Bars) and the mode, or just the Egron icon. The speed counts the whole Mac, including connections opened before Egron.

## Install

You need macOS 15 or later.

1. Download the DMG from the [latest release](https://github.com/Azzurriii/egron/releases/latest).
2. Drag Egron into **Applications**. macOS only runs the filter from there.
3. Open Egron and follow the setup assistant. It walks you through allowing the filter.

Until the filter is allowed, Egron can watch connections but not block them.

To remove it, choose **Egron › Uninstall Egron…**. [UNINSTALL.md](UNINSTALL.md) covers removing it by hand.

### Verify your download

Each [release](https://github.com/Azzurriii/egron/releases) lists the commit it was built from and the SHA-256 of the DMG. Egron is signed with Developer ID team `2X8CQ6FBH2` and notarized by Apple.

```bash
shasum -a 256 Egron-*.dmg
codesign -dv --verbose=2 /Applications/Egron.app 2>&1 | grep TeamIdentifier
spctl --assess -vv /Applications/Egron.app
```

## Command line

In a build that includes the tool, open **Settings › General › Install Command Line Tool**.
Run `egron --help` or see the [command guide](docs/CLI.md) for all options.

```sh
egron status --json
egron explain --app /usr/bin/curl --host example.org --port 443
egron history list --since 2026-01-01
```

Reads use the last saved data on this Mac. A simulated verdict cannot confirm live enforcement.
Changes require the running app and device owner authentication.

## Free and Pro

Everything that protects your Mac is free. Pro adds:

- Blocklists, subscribed by address or imported from files
- Unlimited profiles that switch by Wi-Fi network (free has one)
- Application groups
- Rules on a schedule, for chosen days and hours
- Import and export of rules, and traffic as CSV or JSON Lines

Pro is a one-time purchase for up to 5 Macs, with no subscription and no account. If a license is removed, everything you already set up keeps being enforced. Building from source unlocks everything.

## Privacy

Your rules, history and settings stay on your Mac. There is no account, no analytics and no Egron server.

Egron itself only connects to:

- **Polar** (`api.polar.sh`), to activate and check a Pro license. Without a license, never.
- **GitHub** (`github.com`, `release-assets.githubusercontent.com`), to check for and download updates. Egron asks before checking automatically. Builds from source never do this.
- **DB-IP** (`download.db-ip.com`), only if you download the city database for the Map, and monthly if you turn on its updates.
- **Blocklists you subscribe to**, once when added and then weekly. Egron can send a list’s ETag back to its original address to check for changes. It removes the tag on redirects.
- **Your encrypted DNS server**, only once you turn it on. It sees the names you look up, the same way your network's DNS would.

The Map uses Apple Maps by default, which loads map tiles from Apple. Pick the Outlines style to keep it fully offline. "You" on the Map comes from your Language & Region country unless you pin a spot or opt in to Location Services, which Egron rounds to about a kilometer and never stores.

## How it compares

| | Egron | Little Snitch | LuLu |
|---|:---:|:---:|:---:|
| Open source | Yes (AGPL) | | Yes (GPL) |
| Price | Free, or one-time Pro | Paid | Free |
| Alerts for new connections | Yes | Yes | Yes |
| Blocklists | Yes | Yes | Yes |
| Map of destinations | Yes | Yes | |
| 12 months of traffic history | Yes | Yes | |
| Trackers by app and company | Yes | | |
| Encrypted DNS | Yes | Yes | |

From each project's own website in December 2026, not from testing. If something is wrong, please [open an issue](https://github.com/Azzurriii/egron/issues/new/choose).

## Contributing

[CONTRIBUTING.md](CONTRIBUTING.md) explains how to build Egron and send changes. For anything big, open an issue first. Report security problems privately as described in [SECURITY.md](SECURITY.md).

Egron is made by one developer. Buying [Egron Pro](https://getegron.com) or [sponsoring on GitHub](https://github.com/sponsors/Azzurriii) is the best way to keep it going.

## Credits

- IP geolocation by [DB-IP](https://db-ip.com) (CC BY 4.0)
- Map outlines from [Natural Earth](https://www.naturalearthdata.com) 1:110m and 1:50m (public domain)
- [Public Suffix List](https://publicsuffix.org) (MPL 2.0, unmodified)
- Country flags from [flag-icons](https://github.com/lipis/flag-icons) 7.2.3 (MIT), drawn to PNG by `scripts/render-flags.swift`
- Known trackers derived from the [Exodus Privacy](https://reports.exodus-privacy.eu.org/en/trackers/) tracker database (ODbL 1.0) by `scripts/build-trackers.py`

## License

[AGPL-3.0-or-later](LICENSE). The Egron name and icon are not covered by it; see [TRADEMARKS.md](TRADEMARKS.md). Everyone taking part follows the [Code of Conduct](CODE_OF_CONDUCT.md).
