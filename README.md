# Egron

Egress controller for macOS: a native, local-first network monitor and application firewall. No backend, no
telemetry, no account. Everything is stored in `~/Library/Application Support/Egron/`.

## Layout

| Path | What |
|---|---|
| `App/Egron.xcodeproj` | The Xcode project: builds and signs the app and embeds the filter extension |
| `Sources/EgronCore` | Models, rule engine, SQLite store, GeoIP (MMDB reader), offline world map, shared backend code |
| `Sources/EgronUI` | SwiftUI app model, screens, menu bar panel, connection alert, rule editor |
| `Sources/Egron` | App entry point, composition, Network Extension backend with failover |
| `Extension/EgronFilter` | Content-filter system extension (`NEFilterDataProvider`) |
| `Resources/` | App icon, DB-IP Country Lite (CC BY 4.0), Natural Earth 110m country outlines (public domain), Public Suffix List (publicsuffix.org, MPL 2.0, unmodified) |
| `Tests/` | Unit and integration tests (`swift test`, or the package schemes in Xcode) |
| `docs/` | `ARCHITECTURE.md`, `RULES.md` (rule precedence) |

## Build and run

Open `App/Egron.xcodeproj` in Xcode and run the **Egron App** scheme.

Signing is set to Automatic. Choose your team for both targets (**Egron** and **EgronFilter**) under
Signing & Capabilities. The team needs the Network Extension capability (content filter) and System Extension.

## Monitoring and filtering

Egron always shows real activity and always says which of two states it is in.

**Monitoring only.** Until the filter extension is installed and approved, Egron observes connections through
the system's `nettop` tool. It cannot block, and it sees addresses instead of host names (reverse DNS is an
opt-in setting).

**Filter active.** macOS only loads system extensions from `/Applications`, so copy the built `Egron.app`
there (Product > Show Build Folder in Finder) and open it. On first launch macOS asks you to allow the
extension in System Settings > General > Login Items & Extensions > Network Extensions, and then to add the
filter. After both approvals the status reads "Filter active" and rules are enforced, also while the app is
closed.

## Behaviour worth knowing

* Rule precedence is deterministic and documented in `docs/RULES.md`.
* In Alert mode a connection no rule decides is held until you answer. Unanswered alerts are denied after two
  minutes. If the app is not running to ask, such connections are allowed.
* The status never says "Filter active" unless the extension is installed, enabled and connected.
* Locations are approximate, from the bundled country-level database. Put a city-level `.mmdb`
  (DB-IP City Lite, GeoLite2 City) in `~/Library/Application Support/Egron/GeoIP/` to get cities.
