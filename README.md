<p align="center">
  <img src=".github/assets/logo.png" width="128" height="128" alt="Egron">
</p>

<h1 align="center">Egron</h1>

<p align="center">
  See every connection your Mac makes, and decide which ones go out.<br>
  A native network monitor and application firewall for macOS.
</p>

<p align="center">
  <a href="https://getegron.com">Website</a>&nbsp;&nbsp;&nbsp;
  <a href="https://github.com/Azzurriii/egron/releases">Download</a>&nbsp;&nbsp;&nbsp;
  <a href="https://github.com/Azzurriii/egron/issues">Issues</a>
</p>

<p align="center">
  <a href="https://github.com/Azzurriii/egron/releases"><img src="https://img.shields.io/github/v/release/Azzurriii/egron" alt="Release"></a>
  <a href="https://www.gnu.org/licenses/agpl-3.0"><img src="https://img.shields.io/badge/License-AGPL_v3-blue.svg" alt="License: AGPL v3"></a>
  <img src="https://img.shields.io/badge/macOS-15%2B-black" alt="macOS 15+">
</p>

---

## About

Every app on your Mac talks to the network: updates, analytics, sync, ads, things you never asked for. Egron shows you all of it as it happens, and lets you allow or block each connection with rules you can read.

Egron is written in Swift and SwiftUI and filters traffic with Apple's Network Extension framework. Your rules and history stay on your Mac. There is no account and no Egron server; the only connection Egron makes for itself is to Polar (api.polar.sh) to activate and check an Egron Pro license.

## Features

- **Network Monitor.** Live list of every connection, grouped by app or server, with traffic, state and the rule that decided it.
- **Alerts.** In Alert mode, a connection no rule covers waits for your answer. Allow or deny it once, until the app quits, or forever.
- **Rules.** Match by app, app group, host, domain, IP range, port, protocol, direction and interface. Precedence is deterministic: the most specific rule wins, and you can always see why. See [docs/RULES.md](docs/RULES.md).
- **Tidy Up.** Finds rules that are redundant, never match, or point at apps that are gone.
- **Blocklists.** Import plain text lists of domains, addresses and ranges, and add exceptions for the entries you need.
- **Profiles.** Turn rule groups and blocklists on per profile, and switch profiles automatically by Wi-Fi network.
- **Map and Traffic.** Where your connections go, by country, and how much each app sends and receives over time.
- **Menu bar.** Current traffic and recent connections without opening the main window.

## Install

1. Download the latest `Egron-<version>.dmg` from [Releases](https://github.com/Azzurriii/egron/releases).
2. Drag Egron into Applications. macOS only runs the filter extension from `/Applications`.
3. Open Egron and allow the extension in System Settings > General > Login Items & Extensions > Network Extensions, then allow the content filter.

Egron needs macOS 15 Sequoia or later. On macOS 26 it uses Liquid Glass; on macOS 15 it uses the standard controls.

Until the extension is approved, Egron runs in monitor only mode: it shows connections but cannot block them. The status always says which mode it is in.

## Why Egron

Mac firewalls today are either polished and closed source, or open source and minimal. Egron aims for both: a full rule engine, profiles, blocklists and a live monitor in a native app whose source you can read. For software that sees all of your traffic, being able to check what it does is the point.

## Build and contribute

Read [CONTRIBUTING.md](CONTRIBUTING.md) for building from source, the project layout and how to send changes. [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) explains how the pieces fit together.

## Free and Pro

Protection is free: the Network Monitor, alerts, rules and blocking, the map, the menu bar and the last 24 hours of traffic.

Egron Pro is a one-time purchase (up to 5 Macs, no subscription, no account) that adds profiles with switching by network, blocklists, traffic history beyond 24 hours and traffic export, extra rule groups, application groups, Tidy Up, and rules import and export. You get a license key by email; paste it in Settings. Losing or removing a license never changes what Egron enforces: existing profiles, blocklists and groups keep working.

Building from source unlocks everything. Buying a license gets you the signed, notarized app with updates, and funds development.

## Support development

Egron is built by one developer. Buying Egron Pro is the most direct support. Using it, [reporting bugs](https://github.com/Azzurriii/egron/issues) and starring the repository help too.

## Credits

- IP geolocation by [DB-IP](https://db-ip.com) (CC BY 4.0).
- Map outlines from [Natural Earth](https://www.naturalearthdata.com) (public domain).
- [Public Suffix List](https://publicsuffix.org) (MPL 2.0, unmodified).

## License

Egron is licensed under the [GNU Affero General Public License v3.0 or later (AGPL-3.0-or-later)](LICENSE). The Egron name and icon are covered separately by [TRADEMARKS.md](TRADEMARKS.md).
