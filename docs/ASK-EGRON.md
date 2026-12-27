# Ask Egron

[Issue 121](https://github.com/Azzurriii/egron/issues/121) separates local evidence from generated text.

| Plan | Available without AI | Development build only |
| --- | --- | --- |
| Free | Connection Details, service labels and search, Watch, notifications and daily numbers | Explain Connection |
| Pro | Existing workflow features | Traffic Chat, Rule Builder and written daily summaries |

An alert has a deadline. Every user should have access to the information needed to make that decision. Pro covers time saved exploring history, drafting rules and writing reports. The UI checks Pro eligibility when each workflow opens. The filter and rule engine never use the model.

## Try the development build

Normal builds omit the AI controls and workflows. Leave the flag out of distribution builds until model testing passes.

```sh
swift run -Xswiftc -DEGRON_ASK_DEV EgronApp
swift test -Xswiftc -DEGRON_ASK_DEV
```

For the Xcode scheme, pass `'OTHER_SWIFT_FLAGS=$(inherited) -DEGRON_ASK_DEV'` on the xcodebuild command line so the package targets receive the flag too.

On macOS 26 or newer, open **Settings > Privacy & Data > Ask Egron on this Mac**. The switch starts off. It reports hardware, language and Apple Intelligence availability. Status refreshes every ten seconds while Egron runs. Generation uses only Apple’s on-device SystemLanguageModel. Unavailability hides the entry points. Enabling the switch never starts a request by itself.

* **Connection Details > Explain Connection** in an alert or inspector uses the model to classify a source and likely purpose. Egron renders bounded wording from those choices and attributes developer claims. No generated advice, alert action or change to the timeout is possible.
* **Ask Egron** in the sidebar accepts questions about connections, traffic totals, destinations, trackers and decisions. Egron calculates results from local records. Open the source to check them. The chat keeps at most 40 entries in memory and supplies only a short excerpt of the last question for follow-ups. Closing the sheet clears the conversation. Last night means 18:00 to 06:00 local time, capped at the current time. Hourly buckets limit precision. Destination rankings count matching aggregated flows. Tracker lookups support the last hour, day, seven days or thirty days. Server-level byte totals by date are unavailable.
* **Rules > Describe a Rule** handles a single rule. Choose an unresolved application or group and specify a server or explicitly select Any server. Correct ambiguous times in the request. Review the result in the ordinary rule editor. Only Save commits it.
* **Watch > Summarize Today** requests two sentences. Egron inserts the recorded byte totals, connection counts and count of unusual apps into the returned text. Ignored apps are excluded from the unusual count.

See [provider options](ASK-PROVIDERS.md) for a separate research note. The development build has no remote provider.

## Local evidence

Run `python3 scripts/build-services.py` after editing the hand-curated service list. It has no external dataset or download. The longest matching domain wins. Keep shared hosting and CDN suffixes out of the list.

Connection Details checks local code signatures and reads bounded policy files only when opened. Developer statements are attributed even when the signature is valid. No policy, catalog or Watch result participates in rule matching.

Watch uses the previous 29 calendar days and needs at least seven active days. An upload must reach both 100 MiB and 20 times the median daily upload. Country changes require at least five prior outgoing flows with a single known remote country, and a newly seen flow to another country. Aggregated flows cannot reveal every historical country change. A changed program requires evidence of a different code hash at a pinned path. Watch can issue one local notification per day while Egron is running.

## Model evaluation

The opt-in test needs macOS 26 or newer, a ready Apple Intelligence on-device model supporting English and Vietnamese, and 50 distinct destinations in the local Egron history. It reads through the read-only store. Its inputs stay on the Mac. The regular test suite skips this test.

```sh
EGRON_ASK_ACCURACY=1 swift test --filter askAccuracy
```

Repeat after each macOS or model update. Record the OS build, language scores and failure categories without recording prompts or connection details. Each question gets a new SystemLanguageModel session. A correct answer must identify the intended operation, preserve the supplied app name and avoid inventing a purpose. Require at least 23 of 25 correct for each language, zero invented purposes and no generation errors. An unavailable model leaves the gate unresolved.

This first check measures routing and extraction. Before release, also review explanations against developer claims and unknown hosts, check draft scopes and schedules, and verify that enabling generation adds no outbound connections. Never substitute a remote model.
