# Security and privacy

Public CI scans the full checked-out Git history using default Gitleaks rules,
without repository allowlists or inline suppressions. It rejects a tracked private
configuration file. Public package upload requires configuration from the verified
official public resource, not a private local configuration. These checks do not
replace reviewing contributions.

AntigravityRemote is an unofficial client. Only connect computers and Google
sessions you are authorized to use. Authentication remains in Google's login
page; native requests use the session for the fixed Remote service origin.

## Reporting a vulnerability

Do not put cookies, authorization headers, credentials, private conversations or
unredacted captures in a public issue. Use this repository's **Security → Report a
vulnerability** option when available. If it is unavailable, open an issue that
only requests a private contact route, without vulnerability details or secrets.

For non-sensitive bugs, include the app version, iOS version, relevant UI error
and minimal reproduction steps. Use a dedicated test conversation and synthetic
content when producing examples or screenshots.

## Credential handling

- WebKit uses its persistent website data store for login. Native credentials are
  kept in the app's Keychain group; request authorization is computed dynamically.
- Requests are restricted to the configured official service origin. Credentials
  are not forwarded to arbitrary links or redirect destinations.
- Local drafts are scoped to the login session, computer and conversation. Display
  caches are bounded and memory-only. Logout clears local credentials, drafts and
  pending navigation.
- Uncertain send/stop results require reconciliation. Approval submission checks
  current source identity, a fresh history slice and a full SHA-256 fingerprint.

## Local configuration and build artifacts

The source repository does not bundle a fixed Google Remote service API key. The checked-in
`Config/App.xcconfig` optionally includes the ignored `Config/Secrets.xcconfig`;
`Config/Secrets.example.xcconfig` is an empty template for the `AGREMOTE_API_KEY`
build setting, injected as `AGRemoteAPIKey` in the app's Info.plist.
Direct Xcode builds without that configuration can run offline tests, but native
connection attempts fail with an explicit missing-configuration error.

`build_ipa.sh` defaults to `AGREMOTE_SERVICE_CONFIG=official`: anonymously fetch
the pinned `hub.js` from `www.gstatic.com`, validate its size and SHA-256 from the
source manifest, and extract the unique `ConfigService.API_KEY` assignment. No
browser credentials, auth headers, redirects or execution of downloaded JS are
involved. A changed/unavailable source fails closed. The value is saved only in
ignored `build/service-config.json` with mode 0600 and installed into Info.plist
after compilation, before ad-hoc signing. No key is passed on the xcodebuild command
line or printed to build logs. Public packages contain this public website
configuration; it is extractable and is not a secret store.

Only supply configuration you are authorized to use with the intended service.
The project does not assert that an arbitrary Google Cloud API key can access
Antigravity Remote. Configuration does not replace login,
account permissions or service authorization, and is not evidence of a supported
third-party API or SDK.

Never commit service keys or add scanner exceptions to permit them. Do not upload
`Secrets.xcconfig`, personal credentials, populated private build settings or
packages made with private configuration. `AGREMOTE_SERVICE_CONFIG=local` is an
explicit private-build override; public CI rejects such packages. Use
`AGREMOTE_SERVICE_CONFIG=none` for a keyless offline package. Simulator tests
always override the key to empty and use synthetic authentication fixtures.

## Test data

Authentication data used by tests is synthetic. The two checked-in real network
fixtures are anonymous HTTP 401 errors and contain no authenticated account data.
Do not add successful personal response captures, browser exports or credentials
to fixtures, issues or commits.

Before a contribution, inspect `git diff --cached`, run `gitleaks git --redact`,
and run the documented tests. Ignore rules prevent accidental inclusion of common
local artifacts; they do not replace reviewing the actual staged files.
