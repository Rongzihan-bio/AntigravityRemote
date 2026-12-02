# Security and privacy

Public CI scans the full checked-out Git history using default Gitleaks rules,
without repository allowlists or inline suppressions. It rejects a tracked private
configuration file and checks that the packaged app contains no service key before
uploading an IPA artifact. These checks do not replace reviewing contributions.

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

The repository does not bundle a Google Remote service API key. The checked-in
`Config/App.xcconfig` optionally includes the ignored `Config/Secrets.xcconfig`;
`Config/Secrets.example.xcconfig` is an empty template for the `AGREMOTE_API_KEY`
build setting, injected as `AGRemoteAPIKey` in the app's Info.plist.
Without that configuration the app can build and run offline tests, but native
connection attempts fail with an explicit missing-configuration error. There is
no built-in fallback key.

Only supply configuration you are authorized to use with the intended service.
The project does not provide a service key or assert that an arbitrary Google
Cloud API key can access Antigravity Remote. Configuration does not replace login,
account permissions or service authorization, and is not evidence of a supported
third-party API or SDK.

Never commit service keys or add scanner exceptions to permit them. Do not upload
`Secrets.xcconfig`, credentials, populated build settings, or app packages built
with real service configuration. Values injected into an app can be extracted
from its package: an ignored local file does not make the resulting binary a
secure secret store. Default CI builds omit the key and cannot establish a native
Remote connection without a separately configured build.

## Test data

Authentication data used by tests is synthetic. The two checked-in real network
fixtures are anonymous HTTP 401 errors and contain no authenticated account data.
Do not add successful personal response captures, browser exports or credentials
to fixtures, issues or commits.

Before a contribution, inspect `git diff --cached`, run `gitleaks git --redact`,
and run the documented tests. Ignore rules prevent accidental inclusion of common
local artifacts; they do not replace reviewing the actual staged files.
