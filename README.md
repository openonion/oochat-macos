# oochat for Apple

Native iOS and macOS chat clients for [ConnectOnion](https://github.com/openonion/connectonion) AI agents, built with SwiftUI. Both apps talk to agents over **OIP 0.1** (the OpenOnion protocol) and share one networking and protocol layer, `SharedCore`.

COMP9900 capstone project, team **F15C CAKE** (UNSW, 26T3).

## Features

- **Connect to agents by address.** Paste an agent's `0x…` public address to connect, directly or through the OpenOnion relay.
- **Multiple agents.** Add, switch between and delete several agents. The list is saved on the device and reconnects on launch.
- **Chat with live progress.** Streaming replies, Markdown rendering, tool-call progress and file attachments.
- **Approvals.** Approve or deny tool requests from the agent inside the chat.
- **Chat history (Session Sync).** Browse past chats, reopen a conversation and start a new one.
- **Control Center.** Agent status, address, balance, session owner and recent activity.
- **Work Rooms.** View Claude Code and Codex sessions that the agent runs.
- **Identity.** Each app signs messages with its own Ed25519 key, stored in the Keychain. Export and import let your iPhone and Mac share one identity and see the same chat history.
- **Invite codes.** Agents that need an invite can be unlocked from the app.

## Repository layout

```
OOchat_Apple.xcworkspace   Open this in Xcode, it contains all three projects
SharedCore/                Swift package: protocol, networking, identity, storage, Work Rooms (+ tests)
OOChatIOS/                 iOS app (SwiftUI)
OOChatMac/                 macOS app (SwiftUI)
```

## Requirements

- macOS with **Xcode 27** or later (the apps target iOS 27 and macOS 27)
- An iOS Simulator or iPhone for the iOS app
- Python 3 with [ConnectOnion](https://pypi.org/project/connectonion/) to run a local test agent (optional)

## Getting started

1. Clone the repository and open the workspace:
   ```
   git clone https://gitlab.cse.unsw.edu.au/coursework/comp3900/26t3/capstone-projects/9900-f15c-cake/project.git
   cd project
   open OOchat_Apple.xcworkspace
   ```
2. In Xcode, pick the **OOChatMac** scheme (My Mac) or the **OOChatIOS** scheme (an iPhone simulator), then press **Run** (⌘R).
3. In the app, tap **Add agent** and paste an agent address.

## Running a local test agent

```
pip install connectonion
co create my-agent
cd my-agent
python agent.py
```

The agent prints its `0x…` address when it starts. Paste that into **Add agent**.

To test several agents at once, run each one from its own folder with its own key (`.co/keys/`) and a different `port` in `.co/host.yaml`.

## Agent-defined Control Center on iOS and macOS

Send a dashboard snapshot over the existing OIP connection to replace the selected
agent's panel. Each snapshot carries a complete replacement, so the Agent can
send another snapshot whenever the content or layout changes.

```json
{"type":"DASHBOARD_SNAPSHOT","html":"<h1>Project status</h1><p>3 tasks completed</p>"}
```

Use an HTML fragment with inline CSS, inline JavaScript, and embedded data images.
Inline scripts can handle clicks and update the page, for example to add and
delete memo entries. For a form, handle the submit event and call
`event.preventDefault()` before updating the DOM. The panel blocks external
resources, embedded webpages, and in-panel navigation. User-clicked HTTPS
links and user-initiated new windows are handed to the system URL opener.
For a button that opens a website, use a styled HTTPS link:

```html
<a href="https://www.unsw.edu.au/" style="display:inline-block;padding:8px 12px;background:#174ea6;color:white;border-radius:6px;text-decoration:none">Open UNSW</a>
```

HTML is limited to 256 KiB of UTF-8.
Send `{"type":"DASHBOARD_SNAPSHOT","html":null}` to restore the built-in
overview. The latest HTML is held in memory per agent. Use `localStorage` to
keep entries when a replacement snapshot reloads the same open panel. Storage
is scoped to that agent's WebView and is discarded when that WebView is closed
or replaced.

## Tests

These tests need a Mac with Xcode 27 or later. SharedCore uses Apple-only frameworks (CryptoKit, Security, Darwin), so `swift test` does not build on Linux, Windows or in Docker.

The protocol and networking logic is tested in `SharedCore`:

```
cd SharedCore
swift test
```

`LiveAgentTests` only runs against a real agent. Set `OOCHAT_LIVE_AGENT_ADDRESS` (and optionally `OOCHAT_LIVE_DIRECT_URL` or `OOCHAT_LIVE_RELAY_URL`) to enable it.

## CI/CD and Docker

### Why the apps are not built in Docker or GitLab CI

oochat for Apple is a pair of native iOS and macOS apps, and they can't be containerised:

- **Xcode and the Apple SDKs only run on macOS, on Apple hardware.** Apple's licence doesn't allow macOS to run in a container, and there are no macOS Docker images. Docker containers share the host's Linux kernel.
- **The iOS app has to run in the iOS Simulator or on an iPhone**, which also need Xcode on a Mac.
- **Our GitLab instance only has Linux runners.** `xcodebuild` can't run on them. GitLab's hosted macOS runners are only available on gitlab.com paid tiers.
- **Even the shared Swift package can't be tested on Linux yet.** `SharedCore` uses Apple-only frameworks: `CryptoKit` for Ed25519 signing, `Security` for the Keychain, and `Darwin`.

As the course allows for mobile apps, the apps are tested on a Mac instead (see [How the system is tested](#how-the-system-is-tested)).

### What does run in Docker: the agent backend

The apps talk to a ConnectOnion agent, which is a Python service and **can** run in Docker. A ConnectOnion project includes a `Dockerfile`:

```
cd my-agent
docker build -t oochat-agent .
docker run --rm --env-file .env -p 8000:8000 oochat-agent
```

The agent prints its `0x…` address when it starts. Paste that into **Add agent** in either app. It connects through the OpenOnion relay, so the app doesn't need to reach the container directly.

An agent's address comes from its key in `.co/keys/`. If the project has no key of its own, the container creates a new one each time it starts, which gives the agent a new address. To keep the same address, create a key in the project before building the image, or mount `.co/keys` as a volume.

### How the system is tested

Instead of a CI pipeline, every change is checked on a Mac before it's merged into `main`:

1. **Unit and integration tests:** `cd SharedCore && swift test`. These run the protocol, signing, session sync, history, approvals, QR code and Work Room logic against stubbed WebSocket and HTTP transports, covering both happy and sad cases.
2. **Build both apps:** in Xcode, build the **OOChatMac** and **OOChatIOS** schemes. Any build error blocks the merge.
3. **End-to-end test against a live agent:** set `OOCHAT_LIVE_AGENT_ADDRESS` and run `swift test` to run `LiveAgentTests` against a real agent. This depends on the OpenOnion relay and network, so it can fail for reasons outside our control. That's why it's turned off by default.
4. **Manual system testing:** check the user-facing features (adding several agents, chatting, approvals, history, QR scanning, identity export/import) in the iOS Simulator and the Mac app, using a local agent.

### Future work
- Further features upon client request 
- break repo up into small bits to merge with main repo for client

## Contributing

- Branch from `main` with the Jira key in the name, e.g. `feature/F15CCAKE-47-multiple-agents`.
- Open a merge request into `main` and build both apps and run `swift test` before merging.
- When resolving conflicts, merge line by line. Don't take one whole side of a file.

## Team

F15C CAKE: COMP9900 Information Technology Project, UNSW Sydney.
