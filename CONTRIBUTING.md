# Contributing to Egron

## Build and run

Open `App/Egron.xcodeproj` in Xcode and run the **Egron App** scheme.

Signing is Automatic, and the team and bundle identifiers come from `App/Egron.xcconfig`. The defaults belong to the official releases, so to sign with your own team create `App/Local.xcconfig` (git ignores it):

```
DEVELOPMENT_TEAM = ABCDE12345
EGRON_BUNDLE_PREFIX = com.example.egron
```

Use a prefix you can register. The app becomes `<prefix>.app` and the filter extension `<prefix>.app.filter`; the code reads both from Info.plist, so nothing else needs editing. Your team needs the Network Extension (content filter) and System Extension capabilities.

Builds signed by a team other than the official one have every Egron Pro feature unlocked, and have no software updater: Sparkle (fetched by Xcode as a Swift package) only runs in official builds.

`swift build` and `swift test` build and test the package targets without Xcode. Zero compiler warnings is the bar.

### Running with the filter

macOS only loads system extensions from `/Applications`. Copy the built `Egron.app` there (Product > Show Build Folder in Finder) and open it. macOS then asks you to allow the extension in System Settings > General > Login Items & Extensions > Network Extensions, and to add the content filter. After both approvals the status reads "Filter active" and rules are enforced, also while the app is closed.

Without the extension, Egron observes connections through the system's `nettop` tool. It cannot block in that mode, and it sees addresses instead of host names (reverse DNS lookup is an opt-in setting).

## Layout

| Path | What |
|---|---|
| `App/Egron.xcodeproj` | The Xcode project: builds and signs the app and embeds the filter extension |
| `App/Egron.xcconfig` | Signing team and bundle identifier prefix; override in `App/Local.xcconfig` |
| `Sources/EgronCore` | Models, rule engine, SQLite store, GeoIP (MMDB reader), offline world map, shared backend code |
| `Sources/EgronUI` | SwiftUI app model, screens, menu bar panel, connection alert, rule editor |
| `Sources/Egron` | App entry point, composition, Network Extension backend with failover |
| `Extension/EgronFilter` | Content filter system extension (`NEFilterDataProvider`) |
| `Resources/` | App icon, DB-IP Country Lite (CC BY 4.0), Natural Earth 110m country outlines (public domain), Public Suffix List (MPL 2.0, unmodified), known trackers derived from Exodus Privacy (ODbL 1.0) |
| `Tests/` | Unit and integration tests |
| `docs/` | `ARCHITECTURE.md`, `RULES.md` (rule precedence), `RELEASING.md` (signing, notarizing and publishing updates) |

## Behavior worth knowing

- Rule precedence is deterministic and documented in [docs/RULES.md](docs/RULES.md).
- In Alert mode a connection no rule decides is held until you answer. Unanswered alerts are denied after two minutes. If the app is not running to ask, such connections are allowed.
- The status never says "Filter active" unless the extension is installed, enabled and connected.
- Locations come from the bundled country level database. Settings (or the prompt on the Map) downloads DB-IP City Lite into `~/Library/Application Support/Egron/GeoIP/`; any other city level `.mmdb` (GeoLite2 City) placed there works too. The GeoIP tests that need a city database run when `EGRON_CITY_DB_GZ` points to a downloaded `dbip-city-lite-YYYY-MM.mmdb.gz`.
- There is no sample or demo data anywhere. With nothing recorded, every screen shows its empty state.

## Pull requests

- Keep changes focused, and add or update tests for behavior changes.
- `swift build` must finish with no warnings, and `swift test` must pass.
- User visible text never uses an em dash, an en dash, a middle dot or a bullet. See the text rules in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

By contributing, you agree that your contributions are licensed under the [AGPL-3.0-or-later](LICENSE).
