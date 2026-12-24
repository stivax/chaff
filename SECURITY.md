# Security

## Reporting a vulnerability

Please report privately through GitHub: open the **Security** tab of this
repository and choose **Report a vulnerability**. Do not open a public issue.

Include the version or commit, the device and Android version, and the steps to
reproduce. Never send a real container, passphrase or private notes.

Chaff is maintained by one person, so no response time is promised.

## Supported versions

Only the latest commit on `main`. There is no stable release yet.

## Known limits

Known limits are listed in the [threat model](docs/threat-model.md). A way to
make one of them worse than described is worth reporting.

The pinned libsodium 1.0.20 is in the range affected by CVE-2025-69277, which
concerns elliptic-curve point validation. Chaff calls no elliptic-curve
function, and a test keeps it that way.
