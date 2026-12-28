# Localization

The Language picker in Settings > General lists the app bundle's localizations. It sets the app's
`AppleLanguages` preference, which takes effect on the next launch. System Default removes the override
so Egron follows the Mac's preferred languages. All text of the app is in one string catalog,
`Resources/Localizable.xcstrings`, with the English text as the key. `Resources/InfoPlist.xcstrings` holds the
location permission text that macOS shows.

## What is translated

- `EgronUI` and `Sources/Egron`: everything the user reads or VoiceOver speaks.
- Not translated: `EgronCore`, the command line tool, the filter extension, logs, problem reports, exports and saved data.
  They must read the same on every Mac. Names (applications, hosts, groups, profiles, blocklists, companies) are shown as they are.

`EgronCore` returns values, not sentences. The `localized…` members in `Sources/EgronUI/Localization` turn them into text.
A verdict stores its reason in English, and `AppModel.reasonText(_:)` finds the translation for it.

## Writing a string

- Pass a literal to a SwiftUI view, or use `String(localized:)` where a `String` is needed. A `String` variable is never
  translated; use `Text(verbatim:)` for text that must stay as it is.
- Write whole sentences. Do not join words or put a translated word inside another sentence. Join separate facts with
  `commaJoined`, names with `namesJoined` and separate sentences with `sentenceJoined`.
- Interpolate a count as an `Int`, so each language can have its plural forms. Ports, process IDs and versions are not
  counts: interpolate `String(port)`. Use one count per string.
- Add a `comment:` when the English is short, has more than one meaning, or takes a value that is not obvious.
- When one English word needs two translations, give one of them its own key with `String(localized:defaultValue:comment:)`.

Then run `scripts/sync-strings.zsh`, open the catalog in Xcode and translate the new entries. An English string with a count
needs its "one" and "other" forms too. Xcode does not add strings on its own, because they come from the package.

## Checks

`StringCatalogTests` fails when a translation is missing, a placeholder or a plural form is wrong, or a string has a dash, a
middle dot or a bullet. CI also runs `scripts/sync-strings.zsh --check`.

To see a language, run the Xcode build with `-AppleLanguages "(de)"`. Builds from `swift run` and the tests have no catalog and
always show English.

## Adding a language

Add it to `knownRegions` in `App/Egron.xcodeproj` (Xcode: project, Info, Localizations), translate both catalogs and run the tests.
Use the terms macOS uses in that language, and check the narrow places: the menu bar panel, table headers, the connection alert.
