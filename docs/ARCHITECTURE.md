# Egron architecture

Egron runs as a macOS app and a Network Extension. Both use `EgronCore` for shared models, rule evaluation and communication.

## App

`Egron` assembles the app and its services. SwiftUI screens in `EgronUI` read from `AppModel` on the main actor. Changes appear immediately and persist asynchronously through `Store`, an actor that manages the local SQLite database.

## Enforcement

The app sends configuration to `EgronFilter` over XPC. Both peers verify the signing team. The extension keeps its own copy of the configuration so it can enforce [rules](RULES.md) while the app is closed.

For each new flow, the extension allows it, blocks it or asks the app for a decision. If the app is disconnected, the extension allows flows that require a prompt by default. In Alert mode with alerts enabled, users can opt to deny those flows instead. Outgoing requests from the system resolver remain allowed in this case. Unanswered prompts time out after 120 seconds and are denied.

## Monitoring

The backend streams connection events, per-app traffic and alerts to `AppModel`. If the extension is unavailable, the app can monitor traffic through `nettop` without blocking connections.

Whole-Mac speeds use interface counters so they include connections opened before Egron started. When consecutive readings cannot be compared, the app uses backend traffic reports.

## Command line

The [CLI](CLI.md) opens a separate read-only SQLite transaction. It never constructs the writable app stack or
connects to the filter. The persisted configuration can differ from the one the extension last accepted.
`RuleEngine.explain` calls `evaluate` at a single instant, then evaluates again without the winning rule or list
entry. It preserves the time zone and rebuilds the blocklist index when an entry is removed.

A GUI process launched from Finder has no named launchd service to check in to. Settings registers an on-demand,
per-user LaunchAgent whose only job is to exchange a Mach endpoint. The agent uses the bundled CLI binary.
An update leaves the old agent process running, and macOS rejects its signature once its files are deleted, so the
app restarts the agent at every launch.
After startup the app publishes an anonymous XPC listener for the lifetime of its connection to that agent.
The CLI talks directly to the running app through this endpoint. The agent handles no commands or policy data.

Both listener and client require Apple-anchored code from their signing team with the expected identifier.
The app accepts only the signed tool from its own user. The tool runs for arbitrary callers, so the app also
validates each change, checks Pro eligibility and requests fresh device owner authentication. It discards
an approval if the configuration changed or the client disconnected while waiting. The app uses its ordinary
mutation methods and waits for the persistence queue before replying. Filter acknowledgement is separate.

## Firewall snapshots

Settings > Data > Firewall Snapshots creates, restores and deletes local recovery points. Egron also
saves them before Replace All Rules, group or profile deletion, removal of a standalone blocklist,
deleting an application group with its rules, bulk rule deletion, bulk disabling in Tidy Up and restore.
A snapshot remains until deleted. It can contain subscription URLs, application paths and Wi-Fi names.
Deleting the last reference to a list version removes its saved entries.

Snapshots contain rules, groups, application groups, profiles, active profile, mode and blocklists.
They exclude history, match counters, expired rules and rules tied to a process, login or boot.
Restore resets policy counters, preserves traffic history, and leaves filter enablement, Lockdown,
pause, credentials and other app settings alone. Restored subscriptions resume ordinary refreshes.

Restore waits for pending saves and runs once, outside the retry queue. The Store prepares the
recovery point and replacement in one SQLite transaction. Only the final conflict check, COMMIT and
publication share a synchronous turn on the main actor. A conflicting policy write, app shutdown or
SQLite failure rolls the transaction back without changing the running policy or sending the snapshot
to the filter. A failed restore requires another explicit request. Filter acknowledgement is separate.
