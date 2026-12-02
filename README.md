# Hira

[![Install DMG](https://img.shields.io/badge/Install_DMG-24292f?style=for-the-badge&logo=apple)](https://github.com/fateenajaz/hira/releases/download/v1.8.0/Hira-1.8.0-arm64.dmg)

Apple silicon · macOS 27 or later

**A local-first AI assistant for macOS.**

Hira combines Apple's on-device Foundation Models with native macOS capabilities
to understand requests, answer questions and perform actions. A menu-bar interface
and Siri-style **Ask Hira** panel keep it available over your current app.
Press **Option-Space** (configurable), enter a request, and press Return.

## Screenshots

Say **“Move all PDFs from Downloads into Receipts.”** Hira moves the three matching files and leaves the trip notes in Downloads. Say **“Undo that”** to put the receipts back. These screenshots show the operation running on disposable files.

![Hira moving three PDFs into Receipts](Docs/Images/hira-response.png)

<details>
<summary>Expanded conversation, Settings and reversible file History</summary>

![Hira restoring the three PDFs with Undo](Docs/Images/hira-conversation.png)

![Ask Hira panel](Docs/Images/hira-search.png)

![Local model selection and recommended download](Docs/Images/hira-providers.png)

![Hira Settings](Docs/Images/hira-settings.png)

![History showing that the three-file move was undone](Docs/Images/hira-history.png)

</details>

[Capture procedure and privacy notes](Docs/Images/README.md).

## Features

- Click the microphone in either command field to dictate on device. The Voice Glow responds to your microphone. Stop to review the text, then press Return to send.
- Animated Thinking Orbs indicate processing. Settings groups controls in a sidebar and uses liquid switches for preferences.

- Scroll through the conversation in either panel size. The chat stays the same height as messages arrive. Close the panel and reopen within five seconds to resume. After five seconds, the next chat starts empty. Recent file and app references and a recognized name stay in memory while Hira runs when conversation context is enabled.
- Ask follow-up questions using the on-device model. Say **“remember that my project is called Cedar”** to save a fact on this Mac across chats. Review or remove saved facts under **Settings → Conversation**.
- Expand the panel for longer replies. Adjust Liquid Glass transparency in **Settings → Appearance**.
- Deterministic routes for common commands, with typed planning for multi-step tasks.
- File and folder search, creation, move, copy, rename and organization.
- Universal file access or optional Restricted Folders with security-scoped bookmarks.
- Recoverable file changes, task-level Undo and persistent History.
- Calendar and Reminders workflows; Photos duplicate and similarity review.
- Launch apps, list running apps, run registered Shortcuts, or say **“close WhatsApp”** to request a normal quit and check the outcome.
- Ask **“What’s on my screen?”** for a one-shot description of the active app window. Enable Visual Control and grant Accessibility and Screen Recording in macOS.
- To operate the frontmost app, try **“In this window, click Settings.”** Hira checks the resulting state after acting.
- Long UI tasks renew their inactivity deadline after verified progress. Model context retries use a fresh session and preserve the current task goal.
- Ask, Smart and Auto approval modes, plus configurable settings and global shortcut.

## Chat providers

Choose **Settings → Conversation → Chat model**. Apple Intelligence is the default. Codex CLI and Claude CLI use your existing CLI login and send the request and relevant context to that provider. Install the CLI in a standard Homebrew location or `~/.local/bin` and sign in from Terminal.

For offline chat, open **Settings → Conversation**, select **Local model**, and click **Download**. Hira verifies the model and makes it available to the next chat automatically. Each model shows its size, and Hira recommends one for your Mac’s unified memory. Click **Delete…** beside an installed model to reclaim its storage. The app bundles llama.cpp and runs inference directly on your Mac. Internet access is needed for the initial model download. [Qwen model sizes and licenses](https://ollama.com/library/qwen2.5).

Provider selection applies to conversations, document answers, and request routing. Native commands and approvals stay in Hira. Multi-step planning and visual reasoning still use Apple Intelligence.

## Requirements

- macOS **27.0 or later** (the project's current deployment target).
- An Apple silicon Mac eligible for Apple Intelligence, with Apple Intelligence
  enabled and the on-device model downloaded for Apple-backed features.
- Xcode **27.0**, its macOS SDK, and its Metal Toolchain to build from source. Install the shader compiler with `xcodebuild -downloadComponent MetalToolchain`.

Model availability also depends on supported language and system configuration.
Deterministic commands do not require a model inference round trip.

## Installation

Download the [Hira disk image](https://github.com/fateenajaz/hira/releases/download/v1.8.0/Hira-1.8.0-arm64.dmg),
open it, and drag Hira into Applications. You can also download the
[ready-to-run app as a ZIP](https://github.com/fateenajaz/hira/releases/download/v1.8.0/Hira-1.8.0-arm64.zip)
and extract it into Applications. Both downloads require Apple silicon and macOS 27 or later.
The app is ad-hoc signed and unnotarized. macOS may require approval in
System Settings → Privacy & Security on first launch.

## Building from source

```sh
git clone https://github.com/fateenajaz/hira.git
cd hira
Scripts/verify-hira-ci.sh
```

The script builds Debug and Release, then runs hosted XCTest regression tests with
ad-hoc signing. Products are written under `.build/CI/Build/Products/`.

For development, open `Hira.xcodeproj`, select the shared **Hira** scheme, and run.
For a stable locally signed automation build, choose your own signing team in
Xcode or pass `HIRA_SIGNING_TEAM` to the release verifier. No certificate or
provisioning profile is supplied. Changing signing identity may require granting
macOS permissions to the new build again.

## Permissions

Hira requests permissions progressively when a capability needs them:

| Capability | Permission |
| --- | --- |
| Calendar / Reminders / Photos | Respective macOS privacy grants |
| Semantic application control | Accessibility |
| Visual fallback | Screen Recording |
| Restricted file access | User-selected folders and bookmarks |
| Protected file locations | Normal macOS filesystem/TCC permissions |

Hira does not grant itself Full Disk Access, approve privacy prompts, or bypass
macOS protections. Grant permissions yourself in System Settings when needed.

## Privacy and security

Apple Intelligence and Hira’s bundled local runtime run inference on the Mac. When selected, Codex CLI and Claude CLI send chat inputs to their configured provider. Conversations, History, bookmarks and recovery metadata
are stored locally, and temporary visual observations are deleted after use.
Recovery retains file contents needed for Undo; its default retention is 30 days.
Supported Undo checks the current state before restoring data.

Hira runs **outside App Sandbox** with Hardened Runtime to support Accessibility.
Its runtime validates typed actions, file access and approvals. Universal file
access is the default; Restricted Folders adds a selected-folder boundary.
Actions in other apps, URLs and Shortcuts can have external effects or use the
network. Review actions and choose the approval mode appropriate to your use.
See [SECURITY.md](.github/SECURITY.md).

## Architecture

```text
Menu bar / Ask Hira / Settings / History
                    ↓
AgentController → InteractionRouter → TaskPlanner / TaskOrchestrator
                    ↓
Typed capabilities → HiraRuntime → PermissionEngine / TaskPolicy
                    ├─ FileService · EventKit · Photos · Applications · Shortcuts
                    └─ LocalControlRuntime → Accessibility / one-shot visual control
```

`Hira/Agent` handles conversation and routing; `Capabilities` defines model tools;
`Runtime` enforces policy, execution and Undo; `Services` wraps native APIs;
`Control` owns application automation; `Persistence` stores local records;
`UI` and `App` present the native interface. Tests and disposable acceptance
fixtures live in `HiraTests` and `HiraAcceptanceFixture`.

## Development and testing

```sh
Scripts/verify-hira-ci.sh                   # reproducible builds and regression tests
HIRA_SIGNING_TEAM=YOUR_TEAM_ID Scripts/verify-hira-release.sh
```

The full release verifier checks signing, permissions, real-model workflows,
UI automation, latency, idle CPU, cleanup, and Release test-code exclusion.
Missing model availability or macOS grants are reported as blockers. Hosted CI
cannot replace permission-dependent testing on a local eligible Mac.
See [ACCEPTANCE.md](Docs/ACCEPTANCE.md), [CONTRIBUTING.md](.github/CONTRIBUTING.md), and
[CHANGELOG.md](CHANGELOG.md).

## Limitations

Hira provides no shell, AppleScript, credential entry, permission-screen approval,
arbitrary keyboard injection, or continuous screen capture. Visual fallback is a
bounded single-window observation and validated primary click. AI routing and
planning can be wrong; automation depends on the target application's accessible
UI. Some actions are only partly reversible or cannot be undone. This early
project has no notarized binary distribution or guaranteed security support.

## License

[MIT](LICENSE), with retained [third-party notices](Docs/THIRD_PARTY_NOTICES.md) for the
border-beam effect port. Apple frameworks and system models are supplied by macOS and
remain subject to Apple's terms.
