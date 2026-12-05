# Security policy

Egron decides which connections leave your Mac, so security reports get priority over everything else.

## Reporting a vulnerability

Please do not open a public issue. Report privately in one of these ways:

- **GitHub:** [Report a vulnerability](https://github.com/Azzurriii/egron/security/advisories/new) (private to you and the maintainer).
- **Email:** through the contact form at [getegron.com/contact](https://getegron.com/contact), asking for a secure address if you need one.

Include the Egron version, macOS version, and the steps or proof of concept that show the problem.

## What happens next

- You should hear back within a few days.
- Confirmed issues are fixed in a release as soon as possible, and the fix is described in the release notes and `CHANGELOG.md` once users can update.
- You are credited in the advisory unless you ask not to be.

## Supported versions

Only the latest release gets security fixes. Egron updates itself through Sparkle, so please update before reporting.

## In scope

- The content filter extension (`Extension/EgronFilter`): flows that should be blocked but are allowed, rules that can be bypassed, crashes that fail open.
- The XPC connection between the app and the filter: any way for another process to push configuration or read data.
- The update path: anything that lets an update be replaced or downgraded.
- Local data: rules, history and settings readable or writable by other users or processes.

## Out of scope

- Traffic that macOS itself exempts from content filters.
- Builds signed by someone other than the official team (see [TRADEMARKS.md](TRADEMARKS.md)).
- Problems that need an attacker who already has root on the Mac.

## Verifying a download

Every release lists the commit it was built from, the Developer ID team (`2X8CQ6FBH2`) and the SHA-256 of the DMG. See [Verify your download](README.md#verify-your-download).
