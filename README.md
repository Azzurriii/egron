<p align="center">
  <img src=".github/assets/logo.png" width="128" height="128" alt="Egron logo">
</p>

<h1 align="center">Egron</h1>

<p align="center">
  <strong>Open source firewall and network monitor for macOS.</strong><br>
  Monitor your Mac's connections and block unwanted traffic.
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
  <a href="https://docs.getegron.com">Docs</a> |
  <a href="https://github.com/Azzurriii/egron/issues">Report a bug</a>
</p>

<p align="center">
  <img src=".github/assets/map.webp" width="900" alt="Egron Map: a 3D globe of the last 12 months of connections from the Mac, with the cities in the United States listed by connections and data">
</p>

Egron tracks which apps on your Mac connect to which servers and lets you block the ones you don't want. It can also pause new connections and ask you before letting them through.

The entire project, including Pro features, is open source, so you can always build every Egron feature from source.

## Features

<table>
  <tr>
    <td width="50%" valign="top">
      <a href="https://docs.getegron.com/network-monitor"><img src=".github/assets/feature-monitor.png" alt="Network Monitor: connections grouped by app, with location, port and traffic"></a>
      <h3>Network Monitor</h3>
      Live and historical connections grouped by app, showing the server, traffic volume, and the rule that matched.
    </td>
    <td width="50%" valign="top">
      <a href="https://docs.getegron.com/rules"><img src=".github/assets/feature-rules.png" alt="Rules: a rule selected, with the inspector explaining how it is evaluated"></a>
      <h3>Rules and alerts</h3>
      Allow or deny traffic by app, host, domain, IP range, country, port, or protocol. More specific rules take precedence, and new connections can wait for your approval.
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a href="https://docs.getegron.com/traffic"><img src=".github/assets/feature-traffic.png" alt="Traffic: data over time, top apps, top destinations and countries"></a>
      <h3>Traffic and Map</h3>
      Breakdown of where your data goes by app, server, country, and city, kept for up to 12 months.
    </td>
    <td width="50%" valign="top">
      <a href="https://docs.getegron.com/applications"><img src=".github/assets/feature-applications.png" alt="Applications: every app seen on the network, with its signature, rules and traffic"></a>
      <h3>Applications</h3>
      A list of every binary that has used the network, along with its code signature and total data sent.
    </td>
  </tr>
</table>

See the [user guide](https://docs.getegron.com) for the full feature breakdown.

## Install

Requires macOS 15 or later.

1. Download the DMG from the [latest release](https://github.com/Azzurriii/egron/releases/latest).
2. Drag Egron into **Applications** (macOS won't run the network filter from anywhere else).
3. Launch Egron and follow the setup assistant to approve the filter.

Until you allow the filter, Egron can log connections but won't be able to block them.

To uninstall, choose **Egron › Uninstall Egron…** (or check [UNINSTALL.md](UNINSTALL.md) for manual steps).

### Verify your download

Each [release](https://github.com/Azzurriii/egron/releases) lists the build commit and the DMG's SHA-256 hash. Egron is signed with Developer ID team `2X8CQ6FBH2` and notarized by Apple.

    shasum -a 256 Egron-*.dmg
    codesign -dv --verbose=2 /Applications/Egron.app 2>&1 | grep TeamIdentifier
    spctl --assess -vv /Applications/Egron.app

## Connection details and Watch

In an alert or the Network Monitor inspector, choose **Connection Details** to see the app’s signature, network, known trackers and recorded history. When a signed app supplies an [Internet Access Policy](https://www.obdev.at/iap/index.html), Egron shows the developer’s explanation and any stated consequences of blocking the connection.

Group by **Services** or search for `service:Spotify`. Service names come from a small built-in domain list. A host name can be supplied by an app, so the label cannot establish who operates a server. To suggest a missing service, open a GitHub issue with the public domain and service name. Leave private connection logs out.

**Watch** shows today’s traffic totals. After seven active days per app, it can flag large uploads, a new destination country or a change to a program pinned by a rule. Unusual activity can be harmless. Notifications are off by default. Watch never changes a rule or answers an alert.

These features are free, work offline and require no Apple Intelligence. See [Ask Egron](docs/ASK-EGRON.md) for the disabled development flag, optional on-device features and accuracy checks.

## Free and Pro

The core firewall is free. Pro unlocks extra workflow features:

- Subscribed or imported blocklists
- Unlimited Wi-Fi-based profiles
- Application groups
- Time-based scheduled rules
- Rule import/export, plus traffic exports as CSV or JSON Lines

Pro is a one-time purchase covering up to 5 Macs, without requiring a subscription or an account. If you remove a license, any rules you've already created stay active. You can also unlock everything by building from source.

## Moving rules from another firewall

In Rules, open the ellipsis menu and choose **Import Rules**. Select a Little Snitch .lsrules file or LuLu’s rules.json. Review the matches, adjustments and skipped items before importing. Each file gets a new group, even if another group has the same name. Little Snitch’s denied hosts, domains and addresses appear in Blocklists and follow the group’s switch.

**Subscribe to Rule Group** previews an HTTPS .lsrules file. Only subscribe to publishers you trust. They can add allow rules, including priority rules, on later updates. Use the group’s sidebar menu to refresh, turn off or delete it. An empty, invalid or partially unsupported update keeps the last good copy. To edit rules yourself, import a local file instead.

**Export Little Snitch Rules** lists rules it cannot represent before you save. Use Egron’s JSON export to keep group structure and Egron-specific conditions. JSON exports contain a snapshot of subscribed rules without subscription URLs.

## Privacy

Your rules, history, and settings stay local on your Mac. There is no account system, telemetry, or Egron backend server.

The app only makes outbound connections to:

- **Polar** (`api.polar.sh`) to activate and verify a Pro license. It never touches this if you don't have a license.
- **GitHub** (`github.com`, `release-assets.githubusercontent.com`) to check for and download updates. It asks before turning on automatic checks, and source builds disable this completely.
- **DB-IP** (`download.db-ip.com`) if you choose to download the city database for the Map, and once a month if you enable automatic updates. The monthly update also refreshes the bundled network database.
- **Rule group URLs you provide**, when you preview a file, then weekly if you subscribe or whenever you refresh it. Failed checks retry after an hour.
- **Blocklists you subscribe to**, once when added and weekly after that. Egron may send the list's ETag back to the original URL to check for updates (it strips the tag on redirects).
- **Your configured encrypted DNS server**, once enabled. It sees your DNS lookups just like your network's normal DNS would.

## Comparison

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

Based on each project's website as of December 2026, not hands-on testing. If anything here is outdated or inaccurate, please [open an issue](https://github.com/Azzurriii/egron/issues/new/choose).

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for build instructions and how to submit PRs. If you're planning a larger change, please open an issue first. Security issues should be reported privately per [SECURITY.md](SECURITY.md).

Egron is maintained by one developer. Buying [Egron Pro](https://getegron.com) or [sponsoring on GitHub](https://github.com/sponsors/Azzurriii) is the best way to support ongoing development.

## Credits

- IP geolocation and network (ASN) data by [DB-IP](https://db-ip.com) (CC BY 4.0)
- Map outlines from [Natural Earth](https://www.naturalearthdata.com) 1:110m and 1:50m (public domain)
- [Public Suffix List](https://publicsuffix.org) (MPL 2.0, unmodified)
- Country flags from [flag-icons](https://github.com/lipis/flag-icons) 7.2.3 (MIT), drawn to PNG by `scripts/render-flags.swift`
- Known trackers derived from the [Exodus Privacy](https://reports.exodus-privacy.eu.org/en/trackers/) tracker database (ODbL 1.0) by `scripts/build-trackers.py`

## License

[AGPL-3.0-or-later](LICENSE). The Egron name and icon aren't covered by this license; see [TRADEMARKS.md](TRADEMARKS.md). Participation is governed by the [Code of Conduct](CODE_OF_CONDUCT.md).