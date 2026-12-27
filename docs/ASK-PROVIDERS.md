# Ask Egron provider options

## Recommendation

Keep the offline features independent of model availability. Keep Apple’s on-device model as the default provider when a user turns on Ask Egron. Consider a separate opt-in ChatGPT connection for free Explain Connection first. The user must be able to disconnect without losing firewall functionality. No remote integration is enabled or implemented.

## How many Mac users can use it?

I found no representative public estimate of the percentage of Mac users who use the Foundation Models framework or have its local model ready. An app can use the framework without users knowing its name. [Apple’s availability guidance](https://developer.apple.com/videos/play/meet-with-apple/205/) distinguishes unsupported hardware, Apple Intelligence being disabled and a model still preparing. The current status on one Mac cannot measure adoption.

In a [June 2025 TidBITS reader poll](https://tidbits.com/2025/06/20/do-you-use-it-apple-intelligence-sees-weak-adoption/), 15.8% of 760 respondents reported some or major impact from Writing Tools. The poll covered multiple Apple devices, was self-selected and predated the public release of macOS 26. That number measures perceived impact of one feature. It cannot estimate Foundation Models usage or eligibility.

For a useful Egron estimate, invite testers to voluntarily report the status shown in Settings and separately whether they used Ask Egron in the last week. Include unsupported systems in the denominator. Report sample size, ready share and weekly use share separately. Collect no connection records, names, prompts or device identifiers. Keep the app free of telemetry.

## Options

| Option | Fit for Egron |
| --- | --- |
| Sign in with ChatGPT | [OpenAI’s open-source flow](https://developers.openai.com/siwc/quickstart) supports eligible users granting plan usage separately from sign-in. The [desktop example](https://developers.openai.com/cookbook/articles/sign-in-with-chatgpt) uses a browser and PKCE without an embedded secret. [Section 3.1](https://openai.com/policies/sign-in-with-chatgpt-terms/) requires free access to plan usage. Keep this path outside Pro. Recheck eligibility and terms before implementation. |
| Sign in with Claude | [Claude sign-in](https://platform.claude.com/docs/en/manage-claude/oauth-apps/sign-in-with-claude) gives identity access. It does not authorize inference. [Linked billing](https://platform.claude.com/docs/en/manage-claude/oauth-apps/overview) requires backend infrastructure and an eligible customer organization, a poor fit for Egron. |
| Bring your own key | Evaluate a [Claude Console API key](https://platform.claude.com/docs/en/get-api-key) for advanced users. [API billing is separate](https://support.claude.com/en/articles/9876003-why-is-claude-api-usage-billed-separately-from-my-paid-claude-plan), even where plans include credits. Prefer ChatGPT’s official delegated flow for OpenAI. Review [key safety](https://help.openai.com/en/articles/5112595-best-practices-for-api-key-safety) and provider terms before implementing any key entry. Never distribute an Egron-owned key. |

## Privacy boundaries for a future proposal

* Use a separate, default-off provider choice. Never switch to a cloud provider automatically, including after a local failure. Never ask users to paste login cookies or subscription tokens.
* Show the provider, exact outgoing content and possible billing before sending. Start with a manually triggered request in the inspector. Keep live alerts and background Watch activity local.
* Send only selected facts. Omit raw logs, paths, IPs, host names, developer text and app identifiers by default. A typed question may contain sensitive information too. Keep searches, calculations, validation and all firewall decisions on the Mac.
* Store revocable credentials in the local Keychain. Send requests directly to the chosen provider with no Egron proxy. Remove credentials on disconnect. Never log prompts or credentials. Document new outbound domains and provider data handling before enabling a provider.
* Assess each provider against the same English and Vietnamese cases using approved, redacted inputs. Never point the local history test at a remote service.
