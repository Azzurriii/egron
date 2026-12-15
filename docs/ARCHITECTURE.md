# Egron architecture

Egron runs as a macOS app and a Network Extension. Both use `EgronCore` for shared models, rule evaluation and communication.

## App

`Egron` assembles the app and its services. SwiftUI screens in `EgronUI` read from `AppModel` on the main actor. Changes appear immediately and persist asynchronously through `Store`, an actor that manages the local SQLite database.

## Enforcement

The app sends configuration to `EgronFilter` over XPC. Both peers verify the signing team. The extension keeps its own copy of the configuration so it can enforce [rules](RULES.md) while the app is closed.

For each new flow, the extension allows it, blocks it or asks the app for a decision. If the app is disconnected, flows that require a prompt are allowed. Unanswered prompts time out after 120 seconds and are denied.

## Monitoring

The backend streams connection events, per-app traffic and alerts to `AppModel`. If the extension is unavailable, the app can monitor traffic through `nettop` without blocking connections.

Whole-Mac speeds use interface counters so they include connections opened before Egron started. When consecutive readings cannot be compared, the app uses backend traffic reports.
