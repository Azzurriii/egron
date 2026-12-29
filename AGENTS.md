# AGENTS.md

Guidance for coding agents in this repository. `CLAUDE.md` is a symlink to it.

Egron is a macOS 15+ application firewall and network monitor in Swift 6 and SwiftUI. Details live in `docs/ARCHITECTURE.md` (AppModel API, contracts, theme), `docs/RULES.md` (rule precedence), `docs/LOCALIZATION.md` and `docs/RELEASING.md`. Read the relevant one before changing that area.

## Principles

In order of priority:

1. **Security.** The filter decides what leaves the Mac. Validate everything that crosses the XPC boundary, keep SQL as `StaticString` with bound parameters, never weaken signature or team checks.
2. **Privacy.** No analytics, no account, no Egron server. Any new outbound connection needs a clear reason and belongs in the README's privacy list.
3. **Fewer dependencies.** Use Apple frameworks (SwiftUI, Swift Charts, Network Extension, system SQLite). Sparkle is the only third-party package; do not add another without asking.
4. **Simplicity.** The smallest change that solves the problem. No speculative abstraction, no wrappers around things that already work.
5. **Native first.** Use SwiftUI and AppKit components through their own properties and modifiers (`Table`, `List`, `Form`, `.inspector`, `.searchable`, `Toggle`, segmented `Picker`). Do not subclass, swizzle, introspect or override framework internals to restyle them. If a native control cannot do it, rethink the design.

## Contributions

If you are preparing a pull request for someone other than the maintainer, follow the pull request notes in `CONTRIBUTING.md`: fully resolve the linked issue instead of touching several halfway, keep one topic per pull request, and do not split one feature into a chain of dependent pull requests.

## Commands

```bash
swift build                                   # package targets
swift build 2>&1 | grep -c "warning:"         # must print 0
swift test                                    # Swift Testing
swift test --filter RuleEngineTests           # one suite
swift test --filter "RuleEngineTests/name"    # one test
EGRON_SNAPSHOT_DIR=/tmp/shots swift test --filter Snapshot   # offscreen PNGs of screens
```

- City GeoIP tests run only when `EGRON_CITY_DB_GZ` points to a `dbip-city-lite-YYYY-MM.mmdb.gz`.
- The full app (filter extension, Sparkle) builds from `App/Egron.xcodeproj`, scheme **Egron App**. Local signing overrides go in the git-ignored `App/Local.xcconfig`. The filter loads only from `/Applications`; elsewhere the app falls back to `nettop` monitoring and cannot block.

## Architecture

Two processes share `EgronCore`:

- **App**: `Sources/Egron` (entry, `Composition.swift`) and `Sources/EgronUI`. `AppRuntime` injects real implementations into `AppModel`.
- **Filter extension**: `Extension/EgronFilter`, an `NEFilterDataProvider` built only by Xcode. It evaluates each flow against the pushed configuration and allows, denies, or holds it for an alert (denied after 120s; allowed if no app is connected, or denied with `denyWhenNoAppToAsk`). It persists its configuration so rules apply with the app closed.
- **IPC**: `EgronCore/Backend/FilterIPC.swift`. XPC over the extension's Mach service, JSON as `Data`, peers must share the signing team. `FailoverBackend` uses `NetworkExtensionBackend` and falls back to `SystemObserverBackend` (`nettop`).

Targets:

- `EgronCore`: no UI, nonisolated, all public types `Sendable`. `Store` is an actor over SQLite (append-only migrations in `Store.migrations`). `RuleEngine` is pure and deterministic. Backend protocols are in `Backend/Contracts.swift`.
- `EgronUI`: default isolation `MainActor`, so no `@MainActor` annotations. `AppModel` (`@Observable`, split across `Model/AppModel+*.swift`) is the only bridge to `Store` and `FilterBackend`. Screens read it synchronously; mutations update state at once and persist asynchronously.
- Screens live in `Sources/EgronUI/Screens/<Name>/`, read `@Environment(AppModel.self)`, own their `.toolbar` and `.inspector`, and set `.navigationTitle` and `.navigationSubtitle`. Never put a custom title view in a toolbar item.

## Rules

- **No sample, demo, mock or stub data.** Empty state when nothing is recorded. Tests and previews use the empty model or real fixtures.
- **UI copy:** no em dash, en dash, middle dot or bullet in any user-visible string. Use commas, colons, parentheses or separate lines. No helper or explanatory caption text under controls; the label should be enough.
- **Localization:** every user-visible string in `EgronUI` and `Sources/Egron` is localized; `EgronCore`, the CLI, the extension, logs, exports and saved data stay English. After changing a string run `scripts/sync-strings.zsh` and add it in every language. Read `docs/LOCALIZATION.md` first.
- Show `FilterStatus.localizedText` as it is; never claim "Filter active" unless `status == .active`.
- Pro gates live only at UI call sites (`model.requirePro(_:)`, `ProBadge()`), never in enforcement.
- The menu bar panel has a fixed size (`MenuBarMetrics`); no condition may change its height.
- Liquid Glass only behind `#available(macOS 26, *)`, through `.floatingGlass()` and `.glassButton(prominent:)`.
- Changes to rule precedence update `docs/RULES.md` and `RuleEngineTests` together.
