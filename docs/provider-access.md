# Provider access and account safety

The product must not trade account safety for more complete quota displays. This applies to the free direct build and the proposed paid store build. No integration can guarantee a provider will never restrict an account; technical success is not provider approval.

## Claude

Anthropic documents a local [statusLine interface](https://code.claude.com/docs/en/statusline) that receives subscription quota percentages and reset times from Claude Code. The store prototype consumes an allowlisted export of those fields, without tokens, account identifiers or conversation content. The exporter has no network access code. It does not create model requests to keep values fresh. If the CLI stops providing data, values age and expire.

The direct build currently reads quotas through the user's unmodified Claude CLI control interface, `get_usage`. This interface appears in the official SDK's [release history](https://github.com/anthropics/claude-agent-sdk-typescript/releases), but that is not an endorsement of Juicebar or a guarantee of compatibility. Authentication and provider requests stay inside the CLI. The statusLine path has clearer public documentation, but its incomplete coverage and passive freshness disqualify it as the only Claude integration for a paid store release.

Automatic Claude discovery prefers the native installation at `~/.local/bin/claude`, then `/opt/homebrew/bin/claude` and `/usr/local/bin/claude`. An explicit account CLI path overrides discovery, including when that path is missing. On 28 September 2026, a leftover npm installation at `/opt/homebrew/bin/claude` running 2.1.241 repeatedly returned an expired five-hour window and old weekly usage. The same control request through the native 2.1.283 installation returned the current window and weekly usage. Discovery follows this installation preference; it does not compare version numbers or guarantee freshness for every CLI release. Existing app versions can use the native path under the Claude account's advanced setup.

Quota parsing accepts the SDK's named session and weekly fields plus `model_scoped` entries with a provider-supplied model label. Unknown top-level fields do not become quota rows merely because they contain a percentage. The same filter applies to cached rows and notifications. This removes opaque fields such as `iguana_necktie` and `nimbus_quill` while retaining Fable. The [T3 Code and CodexBar comparison](claude-quota-fields.md) records the source evidence and the absence of a verified meaning for those opaque names.

Version 0.1.3 removes the supplementary direct request to the private Claude subscription endpoint and all extraction of Claude OAuth credentials from Keychain or credential files. Automatic Claude reset-offer inventory is therefore unavailable. Users can still enter an expiry manually; Codex's documented reset inventory is unaffected. Do not restore token extraction as an automatic fallback.

Anthropic's [authentication rules](https://code.claude.com/docs/en/legal-and-compliance#authentication-and-credential-use) prohibit third-party collection/intermediation of Claude subscription tokens and offering an independent Claude.ai login. Its [binary hosting conditions](https://code.claude.com/docs/en/legal-and-compliance#can-customers-offer-claude-code-in-their-products) separately allow users to authenticate inside hosted, unmodified Claude Code under stated conditions. The [SDK overview](https://code.claude.com/docs/en/agent-sdk/overview#get-started) also restricts offering Claude.ai login or rate limits without prior approval. Those statements do not clearly settle quota-only background monitoring or replacement of the binary's signature for App Store packaging. Neither a launch test nor the existence of `get_usage` settles that question. See the [prepared provider inquiry](app-store/anthropic-inquiry.md).

Do not modify Claude or build an independent subscription login to work around those rules. Unresolved access or redistribution requirements block the paid store release. Omitting Claude features or relying solely on passive exports does not satisfy the maintainer's release requirement. The same access policy applies to the direct build; a free download does not imply provider approval.

## Antigravity and Devin · 13 December 2026

These are opt-in quota sources for the direct and source builds. The Accounts page looks for installed software or cache filenames. Existing accounts are left alone. Neither integration starts an agent session, sends prompts, reads conversation history or implements its own login.

### Antigravity

Google documents [`agy usage --json` for scripts](https://antigravity.google/docs/cli/commands/usage/) from version 1.5.22. Juicebars checks `--version` before using this subcommand. A configured executable is authoritative. Otherwise the search order is `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`, then the active completed installation under `~/.t3/tools/antigravity-acp/darwin-<arch>`. The T3 layout is an implementation detail and may change. Juicebars neither downloads nor updates the CLI.

Like [T3 Code's usage probe](https://github.com/pingdotgg/t3code/blob/81c4877fcc74585316226442c7d872ad123a30c6/apps/server/src/provider/antigravityUsageLimits.ts), the adapter reads model groups from the CLI. Juicebars uses the CLI's own login. It does not copy per-instance tokens or pass ambient API keys. The command does not identify the Google account. Changing the CLI login in place can mix history, so use a separate Juicebars account when switching. A Gemini API key does not provide subscription limits.

Only a successful usage command with a valid remaining fraction produces a percentage. Five-hour and weekly buckets are scoped to their model group. Count-only buckets are skipped, an epoch reset means no known reset and unknown durations disable pace calculations. Regular polling starts at five minutes or the configured interval if longer. The first compatible CLI handles the request. A failed quota check never cascades to another installation. A local check with standalone 1.4.9 and T3-managed 1.5.30 returned four limits using the managed binary.

### Devin

Devin documents the interactive [`/usage` command](https://docs.devin.ai/cli/reference/commands) and its [daily and weekly quota display](https://docs.devin.ai/cli/changelog/stable). The local cache format is experimental and may change. Juicebars reads existing `user_status.<digest prefix>.bin` files in `$XDG_CACHE_HOME/devin/cli` (default `~/.cache/devin/cli`) or the selected directory. It never launches Devin or calls its private services. This works only if the CLI has populated a compatible quota cache. A website subscription alone is insufficient.

Among up to 16 recently modified regular files, the latest unambiguous fetch time determines the account. The v1 JSON envelope supplies `fetched_at_secs` and a base64 protobuf payload. The field mapping was checked against the message definitions in Devin Desktop's bundled extension and local CLI status data. UserStatus field 13 carries PlanStatus. PlanInfo (field 1) must report quota billing (35 = 2). Its flags 36 and 37 suppress hidden quotas. PlanStatus 14 and 15 are remaining percentages, 17 and 18 are Unix reset seconds. Only a visible window with a reset can use the proto3 default of zero remaining. Credits and ACUs have no inferred percentages. The local check found both windows with resets.

The original fetch time controls freshness and warnings. Repeated reads do not extend freshness or add duplicate history. Missing or older observations never clear the last value. The account identity is a hash of the user and team identifiers, with a hashed cache identity as fallback. No raw status, personal names, email addresses or credentials are stored.

## Other providers

Codex uses its documented app-server account interface. The sandbox experiment keeps its own login inside the app container; it does not borrow another application's token. Bundling requires preserving the upstream license/notices and validating each pinned component version.

OpenCode and organization billing adapters use API keys for their intended provider services.

New integrations must distinguish documented provider APIs, supported local exports and experimental interfaces. An undocumented schema is not permission to discover private endpoints, extract browser sessions or evade authentication and rate limits. Do not use account rotation, client impersonation or repeated model requests as monitoring mechanisms. For an unclear access method, record the limitation and use a supported source instead.
