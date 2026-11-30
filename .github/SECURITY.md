# Security

Hira runs outside App Sandbox to use native Accessibility automation. It uses
Hardened Runtime, typed capabilities, policy checks, and configurable approvals.
macOS permissions and filesystem protections still apply. Universal file access
is the default; choose Restricted Folders in Settings to limit Hira's scope.

Model output and visible application content are untrusted. Review actions,
especially destructive operations or actions with external effects. Undo covers
supported reversible actions; it cannot reverse every application or network
side effect. Retained file recovery expires according to the configured policy.

Conversations, History, bookmarks and recovery data remain on the Mac. Actions
in other applications, URLs and Shortcuts can communicate with external services.
One-shot visual observations are temporary and are not stored in History.

## Reporting a vulnerability

Use GitHub's **Report a vulnerability** action on this repository's Security tab
when available. Do not put credentials, personal conversations, file contents,
or unredacted screenshots into a public issue. If private reporting is unavailable,
open an issue requesting a private contact channel without disclosing the exploit.

Reports should include the affected version, a minimal synthetic reproduction,
expected behavior and impact. No response-time guarantee is currently offered.
Only the latest published version is maintained; there is no security-support SLA.
