# Rule evaluation

`RuleEngine` (EgronCore/Engine/RuleEngine.swift) is deterministic: no I/O except reading the bundled country database, no clock reads (time is a parameter), no randomness.
Order of rules in a list never matters.

## Lockdown

Lockdown comes first, before the filter setting, Pause, priority rules, blocklists, profiles and mode. It denies
incoming and outgoing connections with `Verdict.Source.lockdown`. Only two exceptions pass (`.systemEssential`):

* Numeric loopback addresses (`127.0.0.0/8`, including IPv4-mapped addresses, and `::1`). A host name alone never qualifies.
* The Apple-signed system DHCP client at `/usr/libexec/configd` using UDP server port 67 or 547.

External DNS is blocked, including Egron's encrypted DNS relay and its network fallback. The extension checks new
flows and pending alerts and asks macOS to drop open sockets it still tracks. It cannot revoke connections it never
saw or no longer controls. The extension saves Lockdown in its configuration and restores it on restart, even with
the app closed. Older configurations default to off.

Lockdown is free. Turning it on requires an active filter and confirmation in Settings > Protection.
While it is on, the menu bar shows a lock and the panel replaces Pause with End Lockdown.
You can end Lockdown immediately from the panel or Settings. Enabling Lockdown cancels any pause and
disables Pause and the filter switch until Lockdown ends. Turning it off restores normal evaluation without editing
rules. Monitoring-only mode cannot enforce Lockdown.

## 1. Which rules apply
A rule is considered only if all of these hold:
1. the rule is enabled and its group is enabled;
2. its group is enabled in the **active profile** (no active profile = every enabled group applies);
3. it is not expired (`RuleLifetime.until(date)` in the past is skipped; the timed alert answers, 5 minutes to 1 week, are
   `until(date)` rules. `untilQuit` / `untilLogout` / `untilRestart` rules are removed by `AppModel`:
   an `untilQuit` rule ends when the app's last watched process exits, command-line tools included (`ProcessExitWatcher`);
   an `untilLogout` rule ends at logout, restart or shut down while the app runs, otherwise at the next launch in a new
   login session or after a reboot; an `untilRestart` rule ends at the next launch after a reboot. Until then the filter
   keeps enforcing the configuration it saved);
4. it has no schedule, or the time is inside its schedule (see below);
5. all of its conditions match: app (signature or path, app group, or Apple services), server (host, domain, CIDR/IP, country, Apple domains), port, protocol (QUIC counts as UDP), direction, interface.

App by signature: the bundle identifier must match **and** the running code's signature must validate and belong to the rule's
team. A rule without a team is for Apple's own software (Apple platform code has no team identifier), so it needs Apple's signature;
another developer's app claiming `com.apple.Safari` does not inherit Safari's rules. The filter checks the running process named by
the flow's audit token, not the file now at its path.

App by path: a rule made for a program identified by its path (tools without a Developer ID, such as Homebrew builds) is pinned to
that program's code directory hash (`AppRef.pinnedHash`), taken from the kernel for the process that connected. A different
program at the same path (replaced, rebuilt or updated) does not match; the connection then falls to the next rule or the mode, and
the verdict says the program changed. Allowing it from an alert moves the rule to the new build; Tidy Up lists such rules with
**Update Rule**. A rule with **Allow updates at this path** has no pin and matches whatever is at the path, which is how rules made
before pinning behave. Application group members are never pinned.

Apple system software found by path (programs outside an app bundle, such as Safari's `PasswordBreachAgent`) is pinned to its
signing identifier instead (`AppRef.appleSigningID`): the running code must validate as Apple system software
(`CodeSigning.Kind.appleSystem`) with that identifier, at that path. macOS and Safari updates keep matching; ad hoc, Developer ID
or other Apple code at the path does not. A rule pinned to an Apple program's build moves to its signing identifier when the
program is allowed from an alert or with **Update Rule**.

Host names: the name a process connects by, and answers it gets from its own DNS server, are claims. Only the system resolver's
answers are evidence (`HostAttribution`). When evidence contradicts a claim (the name resolved, but not to this address) or names the
address differently, the connection is judged both ways and the stricter verdict (deny, then ask, then allow) wins. A claim nothing
contradicts is used as is, so host rules keep working with encrypted system DNS.

What counts as evidence depends on how lookups travel:
* Plain DNS (encrypted DNS off): the filter reads the system resolver's lookups on UDP port 53. Answers another process gets
  from its own server only vouch for that process's connections. DNS over TCP and lookups a process encrypts itself are not seen.
* Egron's encrypted DNS on: the filter extension's DNS proxy (`DNSProxyProvider`, `DNSRelay`) receives every lookup to port 53,
  UDP and TCP, from any process. An answer from the encrypted server the user chose is evidence for every process, whichever
  process asked. A lookup sent to the network's server (an exception, a local name, the five minutes of network DNS, or the
  fallback when the encrypted server fails) is treated as without the proxy: the system resolver's answers are evidence for
  everyone, another process's only for itself, and a process that cannot be identified adds nothing. The proxy answers lookups
  of the encrypted server's own name itself, from the addresses in the configuration, and those answers are not recorded.
* Encrypted DNS of macOS (a DNS settings profile) or of another app: no answer is visible, so claims nothing contradicts are
  used as is.

Egron's own lookups outside Lockdown: connections of the filter extension's own process are always allowed, whatever rules, blocklists and the
mode say (`Verdict.Source.systemEssential`, "DNS lookups relayed by Egron"), and shown in the Network Monitor. The
process connects only for the DNS proxy, and holding or dropping those connections would stop every lookup on the Mac.

Domain matching: `slack.com` matches `slack.com` and `a.b.slack.com`, never `notslack.com`. Names are lowercased, trailing dot ignored.
CIDR works for IPv4 and IPv6 (IPv4-mapped IPv6 is normalised to IPv4; v4 never matches a v6 range). Hostname-only requests cannot match address or country rules.

Countries: `ServerMatcher.country` holds ISO 3166 alpha-2 codes and matches when the remote address is in one of them. The
address decides, never the host name, in both directions. The country comes from DB-IP Country Lite (`CountryDatabase`), bundled
in the filter extension as well as the app, so country rules apply with the app closed. The file is checked for size and format
before use; if it cannot be used, country rules match nothing and the extension logs a fault. It is updated only with Egron
releases, so an address that moved to another country is judged by its old one until then. A city database downloaded for the Map
is never used for rules, so the Map can show another country than the one a rule saw. Private, link-local, loopback, multicast,
carrier-grade NAT and unlisted addresses (including DB-IP's "ZZ") have no country and never match. A NAT64 address in
`64:ff9b::/96` is judged by the IPv4 address in it; networks that use a prefix of their own cannot be recognised. For a
connection through a proxy, VPN or CDN the country is the one of the server the Mac connects to.
A country rule is stored under its own kind, which a version of Egron without country rules rejects instead of reading it as a
rule for every server. The extension's Mach service name carries the build number, so an updated app does not send country rules
to the extension it replaces.

Schedules: `Rule.schedule` (`RuleSchedule`, EgronCore/Models/RuleSchedule.swift) holds days of the week and a start and end
time, in minutes after midnight. Times are wall-clock times in the Mac's time zone (`RuleEngine.timeZone`, which follows the
system setting as it changes), compared by hour and minute: a window keeps its clock times across daylight saving changes and
when the Mac moves to another zone. A window whose end is not after its start crosses midnight and belongs to the day it starts
on (Friday 22:00 to 6:00 runs until Saturday 6:00); equal times mean 24 hours from the start, so 0:00 to 0:00 is the whole day.
Outside its window a rule does not apply at all, so the connection falls to the next rule, a blocklist or the mode. A schedule
never changes specificity or precedence. It decides only connections that start inside it: a connection already open when a
window begins or ends is not cut. The filter judges connections waiting at an alert again on every minute while any rule has
a schedule, so a window that begins can answer them. A schedule is validated when it is decoded (at least one day, days 1 to 7,
times inside the day), so the filter rejects a configuration with a malformed one. A filter extension older than the app
ignores the schedule and applies the rule at all times until the update replaces it. Tidy Up treats a scheduled rule as
covering only rules with the same schedule. It lists a rule as redundant only when the broader rule lasts at least as long,
applies in every profile where the listed one does, and no rule with another action would win once the listed one is gone.
When an enabled blocklist has entries, Tidy Up keeps outgoing allow and ask rules that could outrank a list
entry their broader replacement would lose to. This is conservative because even a named host can match a listed IP.
Choosing a schedule in the editor needs Egron Pro; existing scheduled rules keep applying without it.

## 2. Which applicable rule wins (first difference decides)
0. **Priority.** A priority rule (`Rule.isPriority`) beats every rule that is not one, and every blocklist entry. Between priority
   rules the steps below apply. Alerts never create priority rules; **Allow** in What Was Blocked makes one only when an ordinary
   rule would still lose.
1. **Specificity**, more specific beats broader. Compared lexicographically in this order:
   server (host or single IP > domain, more labels first > CIDR, longer prefix first > country, fewer countries first >
   any or Apple domains),
   then port (single > range > any), then application (specific app > app group or Apple services > any app),
   then the number of non-wildcard protocol / direction / interface conditions.
2. **User rule beats blocklist** at equal specificity (see below).
3. **Deny beats ask beats allow.**
4. Newest `createdAt`, then rule id (total order).

A country is broader than an address range, so a host, domain or CIDR rule, and any blocklist entry, decides before it.
`Allow Slack → any server in Germany` with `Deny Slack → any server` keeps Slack in Germany (and blocks its local connections, which
have no country). `Deny any app → any server in X` beats `Allow Slack → any server`.

## 3. Blocklists
Entries of enabled blocklists (enabled in the active profile) act like deny rules for outgoing connections with any app and any port,
at the specificity of the entry (`host`/IP = host rank, `*.domain` = domain rank, CIDR = CIDR rank). Consequences:
* a user rule of equal specificity wins whether allow or deny, which is how "exceptions" to a list work
  (`Allow Safari → cdn.adserver.example` beats `*.adserver.example`);
* a broader user rule loses (`Allow Safari → any server` does not override a blocklisted domain), unless it is a priority rule.
`*.example.com` matches `example.com` and every subdomain. Blocklists never apply to incoming connections.

A blocklist imported with a Little Snitch rule group also requires its owning group to be enabled globally and in the active profile. Turning the group off stops both its rules and its blocklist. Entries use the same precedence as other blocklists.

The built-in Known Trackers list (`TrackerCatalog.listID`) and subscribed lists are ordinary blocklists here. The
Trackers report's per-app switch adds ordinary deny rules (`App → any server in tracker domain`, outgoing) to the
"Blocked Trackers" group (`AppModel.blockedTrackersGroupID`). Being app-specific, they beat the same entry on a
blocklist and an any-app exception for the same domain. A host exception (what "Allow Exception" creates) is more
specific than the domain, so it still lets that one host through, and a priority rule beats them.

## 4. Apple Services
`AppMatcher.appleServices` matches macOS background services (`AppleServices.matches`, EgronCore/Models/AppleServices.swift):
the code signature validates as Apple system software (`CodeSigning.Kind.appleSystem`) **and** the executable is under
`/usr/libexec`, `/usr/sbin`, `/System/Library` or `/Library/Apple` (also inside the OS cryptex). Excluded even when Apple signed:
anything in an `Applications` folder (Safari, Mail, Messages, their widgets), `/usr/bin`, `/bin` and `/sbin` tools (`curl`, `ssh`,
interpreters), Safari's cryptex (`Cryptexes/App`), WebKit's networking process (it carries web traffic for every app),
and `/Library/Developer` (Simulator runtimes). An ad hoc or unsigned binary at a system path never matches.
Apple-signed `/usr/libexec/nsurlsessiond` runs background transfers for any app, so it matches only connections to
`AppleServices.domains` (below); a connection to any other server, or by address alone, falls to the next rule or the mode.

New installs get a built-in group **Apple Services** (fixed id `AppleServices.groupID`) with one rule,
`Allow Apple services → any server`, outgoing only, enabled in every profile. It is an ordinary group and rule: it can be turned off,
deleted, or edited to narrow it. Existing users are asked once (`StoreKey.appleServicesOffered`); a load that failed never counts as a new install.
Because the rule names no server, any blocklist entry and any user rule naming a server or a specific app is more specific and wins.

**Only Apple domains** (inspector toggle on an Apple services rule, also in the group's context menu, off by default) switches
the rule's server from any server to `ServerMatcher.appleDomains`: `AppleServices.domains` (`apple`, `apple.com`,
`apple-cloudkit.com`, `apple-mapkit.com`, `cdn-apple.com`, `mzstatic.com`, `apple.news`, `icloud.com`, `icloud-content.com`, `aaplimg.com`)
and their subdomains. It ranks like any server, so it only narrows what the rule matches: everything that beat the broad rule
still beats it. It needs a host name like a domain rule, so a connection by address alone falls to the next rule or the mode.
It is stored as `{"kind":"any","only":"appleDomains"}`, so a filter extension older than the app keeps the broad rule
instead of rejecting the configuration.

## 5. Pause
Outside Lockdown, while protection is paused (`FilterPause` in the configuration), every connection is allowed with `Verdict.Source.paused` and still
logged. The filter switch comes first; the pause comes before rules and blocklists. A timed pause ends at its time in the extension
even when the app is not running; a pause until restart ends when `kern.boottime` changes.

## 6. No match
Outgoing: the operating mode decides (Alert = ask, Silent Allow = allow, Silent Deny = deny). An ask with no app
connected to show the alert is allowed. In Alert mode it is denied instead when `denyWhenNoAppToAsk` is on (Settings >
Protection) and alerts are switched on, except for lookups by the system resolver.
Incoming: the active profile's incoming default (deny if there is no profile). Filter switched off outside Lockdown: everything is allowed,
`Verdict.Source.filterDisabled`.

## 7. Verdict
`Verdict { action, source (.rule / .blocklist / .modeDefault / .incomingDefault / .oneTimeDecision / .filterDisabled / .paused / .systemEssential / .localNetworkIncoming / .lockdown), reason }`.
`reason` is human readable, e.g. `Allow Slack → any server in slack.com`.

## Note on the design artboards
The Rules artboard says an app-specific allow for a domain "would still be overridden" by an any-app deny at equal specificity.
With the order above an app-specific rule is *more* specific, so it wins. The product spec was followed; artboard copy differs.

## Preview Impact

The rule editor compares the current policy and the draft in the active profile against retained flows
seen in the last seven days. Each row represents an aggregated app, destination, port, protocol and
direction, not a count of individual attempts. Both evaluations use the recorded decision time
(establishment or first sighting), interface and endpoint. One-time answers are not policy. A change
of attribution with the same action is omitted. The preview is a point-in-time simulation and never
sends the draft to the filter.
