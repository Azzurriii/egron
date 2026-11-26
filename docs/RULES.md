# Rule evaluation

`RuleEngine` (EgronCore/Engine/RuleEngine.swift) is deterministic: no I/O, no clock reads (time is a parameter), no randomness.
Order of rules in a list never matters.

## 1. Which rules apply
A rule is considered only if all of these hold:
1. the rule is enabled and its group is enabled;
2. its group is enabled in the **active profile** (no active profile = every enabled group applies);
3. it is not expired (`RuleLifetime.until(date)` in the past is skipped; `untilQuit` / `untilRestart` rules are removed by `AppModel`);
4. all of its conditions match: app (signature or path, or app group), server (host, domain, CIDR/IP), port, protocol (QUIC counts as UDP), direction, interface.

Domain matching: `slack.com` matches `slack.com` and `a.b.slack.com`, never `notslack.com`. Names are lowercased, trailing dot ignored.
CIDR works for IPv4 and IPv6 (IPv4-mapped IPv6 is normalised to IPv4; v4 never matches a v6 range). Hostname-only requests cannot match address rules.

## 2. Which applicable rule wins (first difference decides)
1. **Specificity**, more specific beats broader. Compared lexicographically in this order:
   server (host or single IP > domain, more labels first > CIDR, longer prefix first > any),
   then port (single > range > any), then application (specific app > app group > any app),
   then the number of non-wildcard protocol / direction / interface conditions.
2. **User rule beats blocklist** at equal specificity (see below).
3. **Deny beats ask beats allow.**
4. Higher `priority`.
5. Newest `createdAt`, then rule id (total order).

## 3. Blocklists
Entries of enabled blocklists (enabled in the active profile) act like deny rules for outgoing connections with any app and any port,
at the specificity of the entry (`host`/IP = host rank, `*.domain` = domain rank, CIDR = CIDR rank). Consequences:
* a user rule of equal specificity wins whether allow or deny, which is how "exceptions" to a list work
  (`Allow Safari → cdn.adserver.example` beats `*.adserver.example`);
* a broader user rule loses (`Allow Safari → any server` does not override a blocklisted domain).
`*.example.com` matches `example.com` and every subdomain. Blocklists never apply to incoming connections.

## 4. No match
Outgoing: the operating mode decides (Alert = ask, Silent Allow = allow, Silent Deny = deny).
Incoming: the active profile's incoming default (deny if there is no profile). Filter switched off: everything is allowed,
`Verdict.Source.filterDisabled`.

## 5. Verdict
`Verdict { action, source (.rule / .blocklist / .modeDefault / .incomingDefault / .oneTimeDecision / .filterDisabled), reason }`.
`reason` is human readable, e.g. `Allow Slack → any server in slack.com`.

## Note on the design artboards
The Rules artboard says an app-specific allow for a domain "would still be overridden" by an any-app deny at equal specificity.
With the order above an app-specific rule is *more* specific, so it wins. The product spec was followed; artboard copy differs.
