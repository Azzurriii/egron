# Egron from Terminal

The Homebrew cask (`brew install --cask egron`) already links `egron`, its manual and zsh completion. That is
enough to read saved data. To make changes, also follow the step below, which registers the Egron background item.

Open `/Applications/Egron.app` and choose **Settings › General › Install Command Line Tool**. This links
`/usr/local/bin/egron` to the signed executable at `Egron.app/Contents/MacOS/egron`. It leaves an existing
unrelated file alone. If macOS asks, approve the link and allow the Egron background item in Login Items.
Without that item you can still read saved data.

Run `egron --help` for the full syntax. Read the bundled manual with
`man /Applications/Egron.app/Contents/Resources/egron.1`. For zsh completion without Homebrew, put the following in
`~/.zshrc` before your existing `compinit`, or include both lines if you do not use it yet.

```zsh
fpath=(/Applications/Egron.app/Contents/Resources $fpath)
autoload -Uz compinit && compinit
```

## Inspect saved data

```sh
egron status
egron profile list
egron blocklist list
egron rules list --json
egron history list --since 2026-01-31
```

Reads use the local database even when the app is closed. Run the app first to create or upgrade the database.
The tool never migrates it. History lists saved flows by most recent activity. A date starts at midnight UTC.
A timestamp such as `2026-01-31T08:30:00-05:00` includes its time zone. The cutoff is inclusive on last activity.

## Explain a connection

```sh
egron explain --app com.apple.Safari --host example.org
egron explain --app /usr/bin/curl --address 192.0.2.8 --udp --port 53 --incoming --json
```

Use an installed bundle identifier, absolute path to an app or executable, or an identity recorded in history.
The tool prefers the file on disk and falls back to a unique recorded identity. It never treats a bundle
identifier alone as proof of a signature. Specify exactly one host or address. No DNS lookup is made.
Country rules are checked only with `--address`, using the app's bundled country database.
The default is outgoing TCP on port 443. The simulation assumes Wi-Fi on en0 and no additional local subnet evidence.

The first decision comes from the filter's [rule engine](RULES.md). For a winning rule or blocklist entry,
`next` shows what would decide the same request at the same instant without that match, including a default.
No `next` is reported when a default or unconditional decision already won.

The live filter state is unknown. Disk signature checks run offline and may lack current revocation information.
Session rules may remain in the saved configuration after an app quits, logout or a restart until Egron
cleans them up. Unsaved changes, a different configuration in the extension, the actual
process signature, interface, DNS evidence, and one-time decisions can change the outcome. An `ask` verdict
means the engine would request a decision. The filter allows those flows if no app is connected, or denies them when the setting to deny them is on.

## Request a change

```sh
egron rules add deny --domain example.org --app /usr/bin/curl --tcp --port 443
egron rules disable "$rule_id"
egron rules enable "$rule_id"
egron rules remove "$rule_id"
egron mode silent-deny
egron mode silent-allow
egron mode alert
egron profile activate "Home Office"
egron blocklist disable "$list_id"
egron blocklist enable "$list_id"
```

Use the UUIDs from `rules list` and `blocklist list`. Profile names must match exactly and uniquely.
A blocklist switch applies globally. A profile can still exclude the list.

An added rule takes `allow`, `deny` or `ask` and one of `--host`, `--domain` (including subdomains) or
`--address` (one IP). It defaults to any app, any port, any protocol, outgoing, in My Rules or the first
group. Narrow it with `--app` (must be installed), `--port`, `--tcp` or `--udp`. Use `--incoming` for the
other direction and `--group` with a group UUID to select a group.

Keep Egron open. The signed tool passes each request to the running app. Approve each change with Touch ID,
Apple Watch or your login password when prompted. A successful response means the app processed the save.
If communication breaks, check the saved state before retrying. A missing response does not establish
whether a change was saved.

## Transfer rules and export history

```sh
egron rules export > rules.json
egron rules import rules.json
egron history export --format csv --since 2026-01-31 > connections.csv
egron history export --format jsonl > connections.jsonl
```

Official builds require Egron Pro for these commands. Exports check the local Keychain, which may ask for
access. Before authentication, Egron shows the rules and groups the import will add, counts priority
rules and allow rules covering all apps and servers, and skips known rule IDs. Review the changes and
choose Continue to authenticate or Cancel to leave the rules unchanged. Export omits rules that end on quit,
logout or restart. CSV protects against spreadsheet formulas in names. JSON Lines preserves complete
historical records, one per line. Treat these files as private.

## Scripting

Use `--json` once anywhere. Successful reads produce an object or an array of summaries on standard output.
Status and explain include `liveFilterState` set to `unknown`. Explain includes `verdict.action`,
`verdict.source`, `verdict.reason` and, for explicit matches, `verdict.id` and a second decision in `next`.
Changes return `code` and `message`. Rules export always produces a raw JSON archive. With `--json`,
history export returns an object with `format` and a `data` string containing the requested format.

Errors go to standard error. With `--json` they contain numeric `code` and string `message` fields.

| Exit | Meaning |
| --- | --- |
| 0 | Success |
| 1 | Operation failed, including an unavailable license, missing store or service setup error |
| 2 | Invalid arguments |
| 3 | Device owner authentication required, cancelled or unsuccessful |
| 4 | Egron is closed or has no running command listener |
