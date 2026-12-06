# Changelog

All notable changes to Egron. Each version links to its GitHub release, where the DMG and checksums live.

## [Unreleased]

## [1.6.0] - 2026-12-06

### Added

- **Ask before quitting.** ⌘Q and Quit in the menu bar panel ask first and say what keeps working while Egron is
  closed: rules always apply, and in Alert mode connections that would show an alert are allowed. Turn it off with
  Don’t ask again or in Settings › General. Quitting from the Dock, at logout or for an update does not ask.
- **Network speed in the menu bar.** Settings › General › Show network speed in menu bar draws upload and download
  beside the mode symbol, each with a 30 second trace and the current rate. It is off by default and unavailable while
  the menu bar icon is hidden ([#11](https://github.com/Azzurriii/egron/issues/11),
  [#33](https://github.com/Azzurriii/egron/pull/33)).
- [UNINSTALL.md](UNINSTALL.md) describes how to remove Egron by hand or start again from a clean install.

### Changed

- **Known Trackers asks first on a new install.** The list starts off, and Egron asks once on first launch whether
  to turn it on. Existing installs keep their setting ([#37](https://github.com/Azzurriii/egron/issues/37),
  [#74](https://github.com/Azzurriii/egron/pull/74)).
- **Settings has tabs.** General, Protection, Alerts, Locations, Privacy & Data and Egron Pro, in the Settings
  window. The sidebar button opens it.
- Settings no longer shows explanatory text under controls.

### Fixed

- Grouping the Network Monitor by country no longer quits the app
  ([#39](https://github.com/Azzurriii/egron/pull/39)).

## [1.5.1] - 2026-12-05

### Added

- **Your location on the map.** Settings › Locations › Your location on the map chooses where "You" is drawn:
  the country from Language & Region (the default, as before), Location Services, or a spot you pin by
  right-clicking the map and choosing **Set My Location Here**. Location Services is opt in: Egron asks macOS for
  the Mac's position at about a kilometer of accuracy, uses it only for the map and never stores it
  ([#30](https://github.com/Azzurriii/egron/issues/30)).
- **Report a Problem** in the Help menu and the menu bar panel's menu opens a GitHub issue or an email with the app
  version, macOS version, Mac model and filter state filled in. **Copy Diagnostics** copies the same facts and the
  last 30 minutes of the app's log. Egron sends nothing itself.

## [1.5.0] - 2026-12-04

### Added

- **Known Trackers blocklist.** A built-in list of tracker domains from [Exodus Privacy](https://exodus-privacy.eu.org)
  (ODbL). New installs have it on, and existing users are asked once
  ([#28](https://github.com/Azzurriii/egron/pull/28)).
- **Blocklists by address.** Subscribe to any blocklist by its HTTPS address. Egron downloads it again every week and
  keeps the last good copy when a download fails. Hosts files with several names per line and adblock domain rules
  are read; cosmetic rules are skipped, and a list stops at 1,000,000 entries.
- **Trackers screen.** Shows which apps contacted trackers, by app or by company, with a switch per app that blocks
  them.
- **Show Dock icon** in Settings keeps the Dock icon all the time. It is off by default.

### Changed

- **Egron stays out of the Dock.** While the menu bar icon is shown, Egron has no Dock icon. The Dock icon comes back
  while an Egron window is open or minimized, so Cmd+Tab and the app menus work, and whenever the menu bar icon is
  hidden, so Egron can always be reached ([#10](https://github.com/Azzurriii/egron/issues/10)).

### Fixed

- The Settings window can be resized again. It opens at 640 by 640 points and can't shrink below 560 by 420.

## [1.4.3] - 2026-12-03

### Changed

- The connection alert shows the standard window buttons, with its header on the same row, so it is shorter.
  Close puts the waiting alerts aside until a new one arrives; they are denied when they time out. Minimize sends
  the alert to the Dock.
- The alert header shows the Egron app icon.

## [1.4.2] - 2026-12-03

### Fixed

- **No alert in Ask mode right after an update or install.** The app could send its settings before the filter
  was ready to apply them, and they were dropped, so the filter kept running on its older saved settings and
  allowed new connections without asking. The filter now holds what arrives early and applies it once it starts.

### Changed

- The connection alert is a standard macOS panel: system corners, shadow and background, so it draws faster.
  Drag it by its header or the app row, and later alerts open where you left it.

## [1.4.1] - 2026-12-03

### Fixed

- **Filter stuck in "Monitoring only" after an update.** During an in-place update macOS starts the new filter
  extension while the old one still holds its message service, and the new one never gets it until the Mac
  restarts. Rules, mode changes and alerts then never reached the filter. The service name now carries the build
  number, so old and new builds never compete for it. **If you are on 1.4, restart your Mac once after updating.**

### Changed

- Country flags are flat artwork from [flag-icons](https://github.com/lipis/flag-icons) instead of emoji, on the Map,
  in the Network Monitor and on the Traffic screen.
- Settings: About and the Egron Pro sheet show the app icon, and the notes under each section are shorter.
- Inspector actions are regrouped: Allow All and Deny All form one control, with New Rule and Show Related as quiet
  buttons below.

## [1.4] - 2026-12-03

### Added

- **Apple Services rule group.** A new built-in group with one rule, "Allow Apple services to any server"
  (outgoing only), so macOS background traffic no longer floods a new user with alerts
  ([#14](https://github.com/Azzurriii/egron/pull/14), closes [#12](https://github.com/Azzurriii/egron/issues/12)).
  - It covers only executables that validate as Apple system software and live under `/usr/libexec`,
    `/usr/sbin`, `/System/Library` or `/Library/Apple`.
  - Apps, command line tools in any `bin` folder, interpreters, servers and relays, WebKit Networking,
    Safari's cryptex and `/Library/Developer` are left out, so they still ask.
  - Rules for a specific app, rules naming a server and blocklist entries all win over it.
  - New installs get the group enabled in every profile. Existing users are asked once.
  - It is an ordinary group: turn it off, delete it, or narrow it in the rule editor, which gains an
    "Apple Services" option.

### Fixed

- **Long host names in the connection alert.** The Server choice is now a menu that truncates inside the card,
  instead of segments that pushed the card past the panel edge. The full host name is in the tooltip and the menu
  ([#13](https://github.com/Azzurriii/egron/pull/13), fixes [#9](https://github.com/Azzurriii/egron/issues/9)).
- **Square frame behind the alert.** The alert panel no longer draws a window shadow. The card draws its own, so
  macOS stops drawing a rectangular rim around the rounded card ([#13](https://github.com/Azzurriii/egron/pull/13)).

## [1.3] - 2026-11-30

### Added

- Egron updates itself in place with Sparkle.

## [1.2] - 2026-11-30

### Added

- The Map shows connections by city, with Apple Maps styles
  ([#8](https://github.com/Azzurriii/egron/pull/8)).
- Incoming connections from the local network are allowed by default.

### Fixed

- System DHCP is always allowed, so the filter cannot block IPv4 addressing.
- UDP replies from recently contacted servers count as outgoing, not incoming.

[1.6.0]: https://github.com/Azzurriii/egron/compare/v1.5.1...v1.6.0
[1.5.1]: https://github.com/Azzurriii/egron/compare/v1.5.0...v1.5.1
[1.5.0]: https://github.com/Azzurriii/egron/compare/v1.4.3...v1.5.0
[1.4.3]: https://github.com/Azzurriii/egron/compare/v1.4.2...v1.4.3
[1.4.2]: https://github.com/Azzurriii/egron/compare/v1.4.1...v1.4.2
[1.4.1]: https://github.com/Azzurriii/egron/compare/v1.4...v1.4.1
[1.4]: https://github.com/Azzurriii/egron/compare/v1.3...v1.4
[1.3]: https://github.com/Azzurriii/egron/releases/tag/v1.3
[1.2]: https://github.com/Azzurriii/egron/releases/tag/v1.2
