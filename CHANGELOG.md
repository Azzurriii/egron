# Changelog

All notable changes to Egron. Each version links to its GitHub release, where the DMG and checksums live.

## [1.9.4] - 2026-12-31

### Changed

- Network Monitor uses less CPU when many new connections arrive and apps change order, most of all with apps
  collapsed. Thanks to [@denysonf](https://github.com/denysonf) for testing 1.9.3 and reporting back
  ([#140](https://github.com/Azzurriii/egron/issues/140)).

### Fixed

- Changes that could not be saved, for example because the disk was full, are kept while Egron is open and saved once
  there is space again. Before, they were lost, and the command line tool could not change anything until Egron
  restarted. The error now says when the disk is full. Thanks to [@timbillapp](https://github.com/timbillapp) for the
  report and diagnosis and [@shiwng](https://github.com/shiwng) for the fix
  ([#142](https://github.com/Azzurriii/egron/issues/142)).

## [1.9.3] - 2026-12-30

### Added

- **Deny connections when Egron is not running to ask** in **Settings > Protection**. In Alert mode, connections that no
  rule decides are denied while Egron is closed, instead of allowed. DNS lookups by macOS keep working. It is off by
  default. Thanks to [@nqt-mnm](https://github.com/nqt-mnm)
  ([#138](https://github.com/Azzurriii/egron/issues/138)).

### Changed

- Network Monitor uses less CPU while traffic updates. Thanks to [@denysonf](https://github.com/denysonf) for the
  report and samples ([#140](https://github.com/Azzurriii/egron/issues/140)).

## [1.9.2] - 2026-12-29

### Fixed

- Egron no longer crashes at launch after an update when the command line tool is installed. The previous version's
  background helper could keep running, and Egron crashed when macOS rejected it. Egron now restarts the helper each
  time it opens. Thanks to [@timbillapp](https://github.com/timbillapp) for the report and diagnosis
  ([#136](https://github.com/Azzurriii/egron/issues/136)).

## [1.9.1] - 2026-12-28

### Added

- Choose the app's language in **Settings > General > Language**. **System Default** follows the Mac's language. The
  change applies after you quit and reopen Egron.

## [1.9.0] - 2026-12-28

### Added

- **Country rules** allow or deny connections by the country of the remote address, in both directions
  ([#82](https://github.com/Azzurriii/egron/issues/82)). Choose **Country** as the server in the rule editor and pick
  one or more countries. The filter looks addresses up offline, so the rules also apply with the app closed. Host,
  domain, IP range and blocklist entries decide before a country, and local addresses never match one.
- Connection alerts show the host, the network an address belongs to, such as Fastly, Inc. (AS54113), and the tracker
  when the host is a known one ([#80](https://github.com/Azzurriii/egron/issues/80)). Network Monitor has a sortable
  **Network** column and shows the network in the inspector. All of it is looked up offline.
- Egron in Simplified Chinese. Thanks to [@Xuecheng377](https://github.com/Xuecheng377) for the translation
  ([#131](https://github.com/Azzurriii/egron/issues/131)).
- Egron in Traditional Chinese, Japanese, German, French, Spanish, Korean, Brazilian Portuguese, Italian, Russian and
  Vietnamese. The app follows the language set in System Settings.

### Changed

- The monthly city database update also refreshes the network database.
- Numbers and data amounts use the decimal and thousands separators of the Mac's region.

### Fixed

- The location in a connection alert no longer always reads Unknown.
- The summary in an alert for an incoming connection names the server first, like the title. Thanks to
  [@Xuecheng377](https://github.com/Xuecheng377).

## [1.8.1] - 2026-12-21

### Added

- **Setup Assistant** offers the command line tool as an optional step.

### Changed

- Empty lists show only their message when nothing is recorded, and no stripes when a search or filter hides every row.

### Fixed

- The Dock icon no longer flashes at login when it is hidden.
- Rules for Apple-signed programs outside an app bundle, such as Safari's PasswordBreachAgent, no longer ask again
  and leave a Program changed rule behind after every macOS or Safari update. They match Apple system software with
  the same signing identifier at that path. Rules pinned to the build still on disk convert on launch; others
  convert when allowed from an alert or with Update Rule.
- Installing the command line tool registers its agent when macOS reports it as not found, and uninstalling Egron
  removes the `egron` link.

## [1.8.0] - 2026-12-20

### Added

- **Lockdown** blocks every incoming and outgoing connection without changing your rules
  ([#81](https://github.com/Azzurriii/egron/issues/81)). Turn it on in Settings > Protection > Lockdown after
  confirming. It comes before Pause, rules, blocklists and modes, and only loopback and the macOS DHCP client are
  exempt. While it is on, the menu bar shows a lock and **End Lockdown** replaces Pause. It stays on across restarts.
- **The `egron` command line tool** for status, rule explanations, rules, mode, profiles, blocklists and history, with
  JSON output ([#23](https://github.com/Azzurriii/egron/issues/23)). Install it from Settings > General. Changes go
  through the running app and ask you to authenticate.
- **Import Little Snitch and LuLu rules** into a new group after a preview, and export rules as Little Snitch rules
  ([#19](https://github.com/Azzurriii/egron/issues/19)).
- **Subscribe to `.lsrules` rule groups** over HTTPS. They refresh weekly, keep the last good copy when an update
  fails, and are read-only.
- **Activity Bars and Traffic Meter** menu bar graphs ([#111](https://github.com/Azzurriii/egron/issues/111)).
  Activity Bars shows five minutes in ten bars, scaled to the recent average. Traffic Meter shows ten segments per
  direction.
- **Monochrome** menu bar item, and a live preview of it in Settings > General.

### Changed

- Rates and Traffic Meter update every second; Lines, Stream and Bars advance every three seconds.
- Network Monitor search stays responsive while typing on long lists.

## [1.7.7] - 2026-12-16

### Fixed

- Inspectors in Applications, Blocklists, Map, Rules and Trackers stay inside the detail pane on macOS 27.0, like the
  Network Monitor one.

## [1.7.6] - 2026-12-16

### Fixed

- The Network Monitor inspector stays inside the detail pane on macOS 27.0
  ([#106](https://github.com/Azzurriii/egron/issues/106)).

## [1.7.5] - 2026-12-15

### Added

- **Update Selected** and **Update All** in Tidy Up, to re-pin several rules at once after their programs were updated.
- A **Created** column in Rules, off by default (right-click the column headers to show it).

### Changed

- Apple Services now covers `nsurlsessiond` for Apple domains only, and `aaplimg.com` joins the Apple domains list.
- Reduced the work Egron does when updating rule matches and refreshing Network Monitor. Tidy Up checks fewer
  rule pairs on large lists, and Settings stops updating when its window closes.
- **Rule groups moved into the sidebar.** They are listed under Rules with their rule counts, instead of in a second
  column inside the Rules screen. Pick a group to see only its rules; rename, recolor, turn off or delete it from its
  context menu, and drop rules onto it to move them.

### Fixed

- Stabilized split view sizing when Network Monitor opens with its inspector visible and when switching to
  Rules ([#106](https://github.com/Azzurriii/egron/issues/106), [#100](https://github.com/Azzurriii/egron/issues/100)).

## [1.7.4] - 2026-12-15

### Added

- **Choose what the menu bar item shows.** Pick Details (graph, rates and mode symbol, each optional) or the Icon.
  The graph comes in three shapes: Lines, Stream and Bars. The choices are in Settings > General and in the Menu Bar
  submenu of the panel's gear menu ([#101](https://github.com/Azzurriii/egron/issues/101)).

### Changed

- **Details are the default menu bar look for new installs.** Saved settings keep their choice, and Details turned on
  before keep the Lines graph.
- **A filter that is not active is easy to see** in the menu bar: the graph's center line is dashed and the mode
  symbol is gray.
- **The whole Mac's traffic rate counts connections opened before Egron.** The menu bar item, the panel and the
  Network Monitor strip now read the network interfaces' byte counters. Loopback and VPN tunnels are left out so
  nothing is counted twice.

### Fixed

- **Lower idle CPU use** ([#102](https://github.com/Azzurriii/egron/issues/102)). The sidebar's status dot no longer
  animates, the Network Monitor draws its traffic strip more cheaply and skips work when nothing changed, and the
  monitoring-only fallback no longer makes `nettop` spin. Thanks to [@EdrisT](https://github.com/EdrisT) for the
  report.

## [1.7.3] - 2026-12-14

### Added

- **Search the Network Monitor by field**, such as `host:github.com`, `port:443`, `verdict:denied` or `-app:Safari`.
  Finished terms turn into tokens, and Egron suggests field names and values you have seen. Thanks to
  [@NginxL](https://github.com/NginxL) ([#24](https://github.com/Azzurriii/egron/issues/24)).
- **Select a time range** by dragging across the traffic strip in the Network Monitor or the chart in Traffic. The
  Monitor list and the Map show the connections that were active in it.

### Changed

- **Faster rules and blocklists.** Rule matching is indexed, big blocklists load, parse and save faster and use less
  memory, and a subscribed list that has not changed is no longer downloaded again. Blocklist entries are converted
  once the first time you open this version.

### Fixed

- **Encrypted DNS.** With DNS over HTTPS, looking up the server's own name stays encrypted and uses your custom server
  addresses. A server that stops answering is skipped for 30 seconds, incomplete settings keep the server in use, and
  connection errors read plainly.
- **Uninstall Egron…** now deletes its preferences file, and the confirmation says macOS may need a restart to finish
  removing the filter extension.

## [1.7.2] - 2026-12-13

### Changed

- **Plainer wording in the setup assistant** and the Known Trackers offer.

### Fixed

- **Uninstall Egron…** quits once it is done, instead of leaving Egron open and unresponsive. Moving Egron to
  Applications from the setup assistant no longer leaves the old copy open next to the new one.

## [1.7.1] - 2026-12-13

### Added

- **Search by interface, and an Interface column in Network Monitor.** Right-click a column header to show it; it is
  hidden by default. While it is shown, searching for `utun` or `Wi-Fi` finds the connections on that interface. Groups
  that span several interfaces show Multiple ([#89](https://github.com/Azzurriii/egron/issues/89)).

### Changed

- **The setup assistant is shorter.** Each step says less, the filter step shows the filter's status and offers Open
  System Settings only when macOS is waiting for approval, and Known Trackers starts off.
- **Shorter mode descriptions** in the menu bar, profiles and setup assistant.

## [1.7.0] - 2026-12-12

### Added

- **Encrypted DNS.** Settings › Protection can send every DNS lookup on the Mac to Quad9, Cloudflare, Google Public
  DNS, NextDNS or your own server, over HTTPS, TLS or QUIC. If the server can't be reached, lookups fail by default, or
  fall back to the network's DNS if you choose. **Use Network DNS for 5 Minutes** gets you through hotel and airport
  sign-in pages, and each profile can list names that always use the network's DNS. Local names always do. The filter
  still sees which host each connection is for ([#18](https://github.com/Azzurriii/egron/issues/18)).
- **Rules on a schedule.** A rule can apply only on chosen days between two times, for example a deny during work
  hours. Outside its window the rule steps aside and the next rule, a blocklist or your mode decides. Open connections
  are not cut. The Rules list and inspector show whether a scheduled rule is in force now. Setting a schedule needs
  Egron Pro; scheduled rules keep working without a license ([#25](https://github.com/Azzurriii/egron/issues/25)).
- **A setup assistant for new installs.** It moves Egron to Applications, explains and turns on the filter, and asks
  for a starting mode and whether to use Known Trackers, then gives a short tour. It picks up where you left off after
  a relaunch, and can be skipped and reopened with **Open Setup Assistant…** in Settings › General. Existing installs
  don't see it. If the filter is later removed or refused, it comes back to fix that
  ([#7](https://github.com/Azzurriii/egron/issues/7)).
- **See what Apple Services allows, and limit it to Apple domains.** The inspector of the Apple Services rule lists the
  processes it matched, with their connection counts and last connection, and what the group leaves out on purpose
  (such as `nsurlsessiond`, apps and command line tools). A new **Only Apple domains** switch, off by default, lets
  those services reach only apple.com, icloud.com and Apple's other domains; anything else falls to your mode
  ([#88](https://github.com/Azzurriii/egron/issues/88)).
- **Uninstall Egron from the app.** **Egron › Uninstall Egron…** (also in **Settings › General**) removes the filter
  extension and its saved rules, Egron's network filter, DNS proxy and login item, and moves Egron to the Trash. Your
  rules and history go to the Trash too, unless you keep them for a reinstall; your Pro license stays in your Keychain
  ([#38](https://github.com/Azzurriii/egron/issues/38)).

## [1.6.1] - 2026-12-08

### Added

- **More ways to remember an alert answer.** Besides Once, Until Quit and Forever, the alert, the rule editor and
  Settings › Alerts offer 5, 15 and 30 minutes, 1 hour, 1 day, 1 week, Until Logout and Until Restart, in a menu
  grouped by kind. Timed rules show the time left in the Rules table and inspector. Until Logout rules end when you log
  out, restart or shut down, and are left out of exports
  ([#78](https://github.com/Azzurriii/egron/pull/78)).

### Changed

- **The rule editor opens in its own window**, above the connection alert, so More Options no longer opens it behind
  the alert where it could not be moved ([#75](https://github.com/Azzurriii/egron/pull/75)).
- **Errors show where they happen.** A failure raised from the menu bar, a connection alert or the rule editor appears
  as a sheet on the window in use, even when the main window is closed, instead of going unseen.
- **The Lifetime column sorts by when each rule ends:** timed rules by expiry, then Until Quit, Until Logout and Until
  Restart, then Forever.
- **Rules, Blocklists and Trackers tables use checkboxes** instead of switches in their cells. Switches elsewhere stay.
- **Tables keep their columns when the window is resized** and scroll sideways. You can still hide columns from the
  header.

### Fixed

- Opening or closing the sidebar or inspector, or resizing the window, on Rules, Trackers or the Map's connections
  could quit the app on macOS 27 ([#85](https://github.com/Azzurriii/egron/pull/85)).
- TCP connections stay under their process after a QUIC row that Egron does not recognise, instead of being listed
  under the wrong one ([#77](https://github.com/Azzurriii/egron/pull/77)).
- The live dot pulses when the filter goes live, not only when it first appears.

### Performance

- The Rules screen no longer redoes its Tidy Up analysis for every matched connection. Match counters are written once
  a second and do not count as a rule edit.
- The Network Monitor sorts its rows much faster, up to 1.3 seconds less per refresh at 30,000 rows, and rebuilds the
  bookkeeping for held connections only while some are held.
- The Map no longer redraws on every mouse move, and dragging the handle between the map and the connections panel
  is smoother.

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

[1.7.2]: https://github.com/Azzurriii/egron/compare/v1.7.1...v1.7.2
[1.7.1]: https://github.com/Azzurriii/egron/compare/v1.7.0...v1.7.1
[1.7.0]: https://github.com/Azzurriii/egron/compare/v1.6.1...v1.7.0
[1.6.1]: https://github.com/Azzurriii/egron/compare/v1.6.0...v1.6.1
[1.6.0]: https://github.com/Azzurriii/egron/compare/v1.5.1...v1.6.0
[1.5.1]: https://github.com/Azzurriii/egron/compare/v1.5.0...v1.5.1
[1.5.0]: https://github.com/Azzurriii/egron/compare/v1.4.3...v1.5.0
[1.4.3]: https://github.com/Azzurriii/egron/compare/v1.4.2...v1.4.3
[1.4.2]: https://github.com/Azzurriii/egron/compare/v1.4.1...v1.4.2
[1.4.1]: https://github.com/Azzurriii/egron/compare/v1.4...v1.4.1
[1.4]: https://github.com/Azzurriii/egron/compare/v1.3...v1.4
[1.3]: https://github.com/Azzurriii/egron/releases/tag/v1.3
[1.2]: https://github.com/Azzurriii/egron/releases/tag/v1.2
