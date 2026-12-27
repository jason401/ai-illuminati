# Local ModelHub API v1

AI Illuminati listens on `~/Library/Application Support/AI Illuminati/modelhub.sock`
(AF_UNIX stream, mode 0600). A client can be built outside this repository.
The host checks the kernel peer identity, code signature, bundle identifier and signing certificate.
The client-supplied name is for display. A new identity requires explicit user approval.

## Connect

Send one UTF-8 JSON object per line. Requests have a unique string `id`, an `op` and a
`params` object. The request and response limits are 4 MiB and 8 MiB respectively.
Start a fresh connection with this line.

```json
{"id":"h1","op":"hello","params":{"protocol":1,"appName":"Viewer"}}
```

On approval, store `data.issuedToken` in the client's Keychain. Supply it as
`params.token` in subsequent handshakes. AI Illuminati stores its hash in sealed settings.
Revocation disconnects live sessions. After a disconnect, reconnect and authenticate again.

```json
{"id":"s1","op":"status","params":{}}
{"id":"l1","op":"models.list","params":{}}
```

Match responses by request ID. Consume streaming chunks and events until an `ok` or
`error` response. Close the connection to cancel outstanding calls and release its sessions.

## Operations

| Group | Operations |
|---|---|
| Connection | `hello`, `status`, `cancel` |
| Models | `models.list`, `models.refresh`, `models.pick` |
| Inference | `infer.warm`, `infer.run`, `infer.dropCaller` |
| Screen | `screen.session.` followed by `start`, `keyframe`, `delta`, `decide`, `score`, `checkpoint`, `restore`, `reset` or `stop` |
| Local engine | `screen.engine.install`, `screen.model.pull` |

The server enforces account restrictions, tool isolation and input limits. Clients handle
screen capture, consent to send images, any resulting actions and user confirmation.
The API grants no Mac input or chat access. Use private, caller-owned image files
(up to 20 MiB) or inline images (up to 2 MiB decoded).

[Wire types](../app/modules/AIRuntime/ModelHubAPI.swift) define framing, DTOs and errors.
[Operation handlers](../app/modules/AIRuntime/ModelHubServerOps.swift) define parameters.
[Integration tests](../tools/tests/model_hub_api.swift) include a replacement identity,
a live Unix socket, local screen sessions, cancellation and revocation.
