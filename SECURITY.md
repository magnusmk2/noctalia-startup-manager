# Security policy

## Supported versions

Security fixes are made against the latest published release. Users should
update to that release before reporting a vulnerability.

## Reporting a vulnerability

Please use GitHub's **Report a vulnerability** feature on this repository so
the report is sent privately. Do not put exploit details in a public issue.
If private reporting is unavailable, contact the maintainer through the
GitHub profile associated with this repository and ask for a private channel.

This plugin is trusted local code. It can read files exposed by Noctalia's
plugin API and invoke commands. Its intended write scope is the current user's
XDG Autostart directory and enablement of systemd user services. It does not
use a privileged helper or make network requests.
