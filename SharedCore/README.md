# SharedCore

Shared networking for the iOS and macOS clients. Requires Swift 6.4, iOS 17+ or macOS 14+.

## HTTP

```swift
import Foundation
import SharedCore

let endpoint = try AgentEndpoint(
    baseURL: URL(string: "http://localhost:8000")!,
    route: .direct
)
let info: JSONValue = try await HTTPClient().get(endpoint.infoURL)
```

Use `get`, `post`, or `send(URLRequest)` with your own Codable response models.
Transport errors and decoding errors propagate to the caller. Non-2xx responses
throw `CommunicationError.httpStatus` with the status and body.

## WebSocket

```swift
let relay = try AgentEndpoint(
    baseURL: URL(string: "wss://oo.openonion.ai")!,
    route: .relay
)
let socket = WebSocketClient()
try await socket.connect(to: relay.lookupURL)
try await socket.send(["type": "GET_AGENT", "address": agentAddress])
let response: JSONValue = try await socket.receive()
await socket.disconnect()
```

`connect` starts the handshake; it does not confirm server acceptance. One receive
may run at a time. Reconnecting closes the previous socket. Cancelling an in-flight
send or receive closes that socket to unblock pending work; reconnect before reuse.
The caller owns the receive loop and should disconnect when the session ends.
There is no automatic retry, so a prompt is never silently resent.

## Agent sessions

Protocol reference: `openonion/connectonion-react`, commit
`3290462d7113c7c2e86684ff3ca4b5a5c6750b85`, especially `connect/auth.ts`,
`connect/protocol.ts`, and `connect/remote-agent.ts`.

```swift
let identity = try KeychainIdentityStore(service: "ai.openonion.oochat").loadOrCreate()
let agent = try AgentSession(address: agentAddress, endpoint: relay, signer: identity)

// Start this consumer before connecting. The stream has one consumer; let
// your app model distribute events to views. Cancel it when the model closes.
let listener = Task {
    for await event in agent.events {
        switch event {
        case .frame(let frame):
            // Dispatch frame.type: streaming chunks, tool calls, profiles, etc.
            // ONBOARD_REQUIRED: present invite-code UI, then call
            // agent.submitInviteCode(code) from a separate task.
            print(frame.type)
        case .stateChanged(let state): print(state)
        case .failure(let message): print(message)
        }
    }
}

do {
    _ = try await agent.connect()
    let result = try await agent.sendPrompt("Hello")
    print(result.text)
} catch {
    // Display connection/protocol/server failures in your app model.
    print(error)
}
await agent.disconnect()
listener.cancel()
```

CONNECT uses Ed25519 over the SDK's sorted JSON authentication payload, with an
integer timestamp, UUID nonce, destination, and empty requested extensions. OIP
0.1 is advertised and checked; a missing descriptor is accepted for legacy Hosts.
After CONNECTED confirms authentication, INPUT uses that persistent connection
without a second signature. It includes a unique input_id and optional images/files.
Relay messages include `to`; direct messages do not (the signed CONNECT payload
always includes `to`). OUTPUT completes the prompt; all other application frames
are preserved as AgentFrame events, including unknown fields.

PING receives PONG. Authentication defaults to a 30-second deadline; onboarding
pauses that deadline, and ONBOARD_SUCCESS restarts it while awaiting CONNECTED.
Invalid invite codes can be retried without resending CONNECT or INPUT. All
incoming frames reset the 60-second silence watchdog. A prompt has no total time
limit while the server remains alive, so a human can take time to answer.

Only one connect/prompt operation is allowed at a time. Explicit disconnect,
cancellation, transport failure, and timeout settle pending calls. Cancelling a
prompt closes the connection; it does not stop work already running on the Host.
To reconnect manually, call `connect(sessionID: savedID)` after disconnect; prompts
are never automatically replayed. Server ERROR during a prompt keeps the authenticated
socket available. Generic ASK_USER_RESPONSE/APPROVAL_RESPONSE frames can be sent
through `sendInteraction`; the caller must preserve request identifiers and fields
required by the Host. Typed interaction helpers are not implemented yet.

AgentIdentity() is ephemeral; KeychainIdentityStore keeps an identity between app
launches. iOS and macOS do not automatically share Keychain items. Session ID
persistence belongs to the app. Never log or store private seeds in preferences.

Not implemented: session-sync extension,
history merging, payment onboarding, typed provider events, and acknowledged stop.
No session-sync extension is advertised until supported.
JSONValue numbers use Double; authentication uses dedicated integer payloads
instead of a general JSONValue canonicalizer.

## Automatic endpoint discovery

Omit `endpoint` to resolve an agent's address automatically at each explicit
connection attempt (including manual reconnect). Explicit endpoints bypass discovery.

```swift
let agent = try AgentSession(address: agentAddress, signer: identity)
_ = try await agent.connect()
let selectedEndpoint = await agent.endpoint
```

Discovery queries `https://oo.openonion.ai/api/agents/{address}` and probes the
advertised HTTP(S) endpoints at `/info`. Loopback is preferred over LAN, then
public addresses; equal-priority addresses keep their advertised order. A direct
endpoint is accepted only when `/info.address` exactly matches the requested agent.
Duplicates, invalid URLs and unsupported schemes are skipped. Failed requests,
malformed JSON and mismatched identities continue to the next candidate. If no
candidate matches (or the relay lookup fails), use the relay's `/ws/input` URL.
Each HTTP lookup/probe has a three-second total deadline by default and bypasses
the URL cache. Cancelling discovery cancels the request and never starts a fallback
connection. The CONNECT deadline starts after discovery completes.

For a custom relay, timeout, or known local candidates:

```swift
let discovery = try AgentEndpointDiscovery(
    relayURL: URL(string: "wss://oo.openonion.ai")!,
    localEndpoints: [URL(string: "http://localhost:8000")!],
    timeout: 1.5
)
let agent = try AgentSession(address: agentAddress, signer: identity, discovery: discovery)
```

Explicit local candidates are probed before querying the relay. None are assumed
by default: localhost on an iPhone points to the iPhone, not your Mac. Plain HTTP
and LAN access are subject to the app's transport-security/network permissions.
There is no browser mixed-content filtering in the native resolver.

This resolver selects a route; it does not guarantee that its WebSocket handshake
will succeed, nor retry the relay after a selected direct WebSocket fails. As in
the React resolver, fallback applies to HTTP discovery/probing. Authentication
still occurs via signed CONNECT, and prompt delivery is never retried here.

## Automatic reconnect

After a session has authenticated at least once, transport loss or the silence
watchdog automatically starts recovery. State becomes `reconnecting`, and
`reconnectAttempt` exposes the current attempt. By default, up to five attempts
wait 1, 2, 4, 8, and 16 seconds before connecting. Each attempt repeats discovery
(unless an explicit endpoint was supplied), opens a fresh socket, and signs a
fresh CONNECT with the saved session ID. The limit applies to consecutive failed
recovery attempts; a successfully restored connection resets it.

```swift
let agent = try AgentSession(
    address: agentAddress,
    signer: identity,
    reconnectPolicy: AgentReconnectPolicy(
        maximumAttempts: 5,
        initialDelay: .seconds(1),
        maximumDelay: .seconds(30)
    )
)
```

Automatic recovery is enabled by default; pass `reconnectPolicy: .disabled` to
retain manual-only behavior. Initial connect failures return directly to the
caller. Explicit disconnect and task cancellation cancel scheduled/in-progress
recovery. Protocol mismatch, invalid frames, signing errors, server authentication
errors, TLS trust failures, and configuration failures do not trigger repeated
retries. After exhaustion, state becomes `disconnected` and a failure event is
emitted; the caller may later invoke connect again.

A prompt interrupted by transport loss fails immediately, just as in the React
SDK; its INPUT is never resent and its original await is not silently resumed.
Recovery events and any restored output arrive on `events`. If CONNECTED reports
`status: running`, state stays `working` until OUTPUT arrives; new prompts are
rejected as busy during that time. There is no guarantee of replaying frames lost
while offline, since session-sync/history merging are not implemented.

This retry scheduler is a native convenience around the SDK's reconnect wire
flow. It does not provide background execution while iOS suspends the app;
app lifecycle/connectivity observers can be added in the app layer later.

## Xcode

Select the SharedCore scheme and My Mac, then Command-U to run tests. Link the
SharedCore product to each app target before importing it from an app.

### Live execution progress

`AgentSession.events` forwards execution frames while `sendPrompt()` waits for
`OUTPUT`. `AgentRunProgress` reduces public events for both Apple apps:

- `llm_call` / `thinking`: model-working status, not private reasoning.
- `tool_call` / `tool_result`: tool name, arguments, result and execution state,
  correlated by `tool_id`; legacy and current status strings are accepted.
- `provider_activity`: provider action updates, ordered by `sequence`.
- `approval_needed` / `ask_user`: waiting for approval or input.

Replies are still displayed once the final `OUTPUT` arrives. Text-delta frames
are ignored. Per-event IDs suppress duplicate activity replay within a turn.
Unfinished tools are marked interrupted when a turn ends without a tool result.
Details are bounded for display. Live action cards cover the latest turn and
are not persisted as chat history.

Assistant messages render basic Markdown: inline emphasis and links, headings,
bullet/numbered lists, blockquotes, separators, fenced code blocks, and pipe tables. User
input and code blocks remain literal text. Tables support column alignment and horizontal scrolling. Embedded HTML is not rendered as rich content.

## Work Room: read-only core (first increment)

Work Room is a native coding-provider task (Codex or Claude Code), distinct from
ordinary agent chat. No macOS/iOS interface is added by this increment.

`AgentSession.workRooms` is an in-memory `WorkRoomIndex`. It is updated before
its existing `.frame` event is emitted, so apps can read the current projection
from their **existing single event consumer**:

```swift
for await event in session.events {
    if case .frame = event {
        let rooms = await session.workRooms.rooms
        // Hand these read-only values to the platform's UI model.
        _ = rooms
    }
}
```

Do not add a competing consumer to `session.events`: it is not a broadcast
stream. Standalone readers can instead use `WorkRoomEvent(frame:)` and
`WorkRoomIndex.apply(_:)` directly.

Supported inputs:

| OIP frame | Projection |
| --- | --- |
| `provider_invocation` | Provider, run ID, parent tool ID, room/continuation IDs, status, safe task/result summary and lifecycle revision |
| `provider_activity` | Correlated, sequenced semantic activity and file base names |
| `provider_message` | Separate attributed user/provider conversation, deduplicated by message ID |
| `provider_artifact` | Bounded inline PNG/JPEG preview for the exact current revision |
| `approval_needed` with native provider context | Read-only request/scope presentation, visible for review only while awaiting approval |
| `provider_session` | Terminal/browser ownership observation, ordered by its own control revision |
| `CONNECTED` / `OUTPUT` `chat_items` | Validated nested provider snapshots, activities, messages and preview |

Generic tools and outer chat replies are not converted into provider tasks.
An outer `OUTPUT` does not mark a provider completed. Unknown providers,
uncorrelated children, unsafe presentation copy and malformed fields are
ignored. Raw prompts, terminal commands and legacy tool results are not used as
activity labels. Provider messages are explicitly exchanged plain-text content,
not redacted execution labels. Allowed semantic copy and field names are based
on React SDK `3290462` and Core `e9bc54d`.

Lifecycle `stateRevision` prevents an older/equal/unversioned replay from
replacing a versioned run. Activity sequence and control revision are checked
independently. Changing lifecycle revision clears its old preview and approval.
Continuations share a room but keep separate invocation IDs. The reader retains
up to 128 runs and 256 activities/messages per run. Inline previews are limited
to 262,144 bytes of data-URL text; message text is limited to 16,000 UTF-16 units.

Disconnect preserves last-known data and clears `isConnected`; it does not
invent a provider outcome. Reconnecting to the same conversation keeps the
index; switching conversations resets it. There is no new disk persistence:
after app restart, restoration depends on Host snapshots/live events. Older
Hosts without these events simply produce no rooms.

### Work Room commands

`AgentSession` now exposes three native-task actions:

```swift
let receipt = try await session.sendWorkRoomMessage(
    invocationID: run.id, text: draft, stateRevision: revision)
// Clear the draft after Host acceptance, not after a socket write.
_ = try await session.stopWorkRoom(invocationID: run.id, stateRevision: revision)
try await session.respondToWorkRoomApproval(
    invocationID: run.id, approvalID: approval.id,
    stateRevision: revision, decision: .allowOnce)
```

Use the revision from the displayed invocation. Stale/missing revisions and
unknown invocations are rejected locally. Commands use signed typed payloads
with nonce, timestamp and recipient, matching the existing JSON chat protocol.
They do not enable the separate browser-daemon OIP 0.2 transport.

Input and stop wait for matching `requestId`, `invocationId`, ACK type and exact
`stateRevision`. Host refusal throws a server error with its reason code.
Only one input/stop request per invocation may be pending. The session's
`connectTimeout` bounds ACK waiting. Cancellation, timeout and disconnect release
waiters; requests are never replayed automatically. Cancellation does not undo a
command already sent. Acceptance does not fabricate messages or terminal status:
continue rendering authoritative provider events.

Approvals name the exact live `approval_needed` request. Allow once/session is
available only if the validated Host presentation grants that choice within the
Work Room boundary. Unknown or elevated boundaries can be rejected but cannot be
approved through this API. Duplicate submissions are suppressed while that
approval remains current. Approval submission has **no positive Host ACK**;
returning means sent only. Observe lifecycle events and `ERROR` frames (including
`STALE_ANSWER`) for the outcome. Approval state is not optimistically cleared.

Permission profile changes and terminal/browser control transfer remain
unimplemented. Snapshot-only pending approval reconstruction is also not
implemented; native approvals require live `approval_needed` frames.
