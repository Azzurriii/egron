# Changelog

All notable changes to Egron. Each version links to its GitHub release, where the DMG and checksums live.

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

[1.4]: https://github.com/Azzurriii/egron/compare/v1.3...v1.4
[1.3]: https://github.com/Azzurriii/egron/releases/tag/v1.3
[1.2]: https://github.com/Azzurriii/egron/releases/tag/v1.2
