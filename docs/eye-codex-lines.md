# Can Eye consume Codex output one line at a time?

**Yes at the transport layer. Eye currently receives a whole Codex answer.** Keep that fallback until the runtime can distinguish an actionable final answer from commentary before executing anything. This is a source review of revision `290356a21d` on 2026-12-26 (B5). It makes no latency claim.

## Evidence

1. The [app-server protocol](https://developers.openai.com/codex/app-server/) carries `item/agentMessage/delta` between turn start and completion. A JSON-RPC line delimits an event. Its decoded text may contain part of a line or several lines.
2. [CLICodexAppServer.swift](../app/modules/AIRuntime/CLICodexAppServer.swift#L268-L311) accumulates deltas by item ID. Its progress callback emits the **whole text so far**, throttled to about 80 ms, skipping text beginning with `{`. The `item/completed` handler emits the complete message again. `turn/completed` can supply the final answer and reports the turn status. The [fake server](../tools/tests/runtime_contract.swift#L259-L266) illustrates the hazard. Its first two deltas form a commentary item. A different item contains the final answer.
3. [ScreenCloudCall.swift](../app/modules/AIRuntime/ScreenCloudCall.swift#L10-L23) requests an ephemeral call. [ModelHubRun.swift](../app/modules/AIRuntime/ModelHubRun.swift#L92-L105) checks whether a watched call can stay ephemeral. [Answerer.stream](../app/modules/AIRuntime/Answerer.swift#L155-L163) falls back to `ask` because [CodexCLI.streamsText](../app/modules/AIRuntime/CLICodex.swift#L156-L158) is false. Simply flipping it would also affect ordinary calls. A watched call without screen tools can lose `--ephemeral` and fail the record check.
4. The [Codex adapter](../app/modules/AIRuntime/CLICodex.swift#L46-L60) selects app-server for streamed calls with supported arguments. The [plan and input path](../app/modules/AIRuntime/CLICodexAppServer.swift#L17-L48) already carries images and ephemeral mode. Unknown arguments may still select exec.

## What would make early execution safe

Use an Eye-only, unthrottled callback before UI filtering. Track thread, turn and item IDs and phase. Only accept a known final-answer item. If the phase is absent or arrives only at completion, buffer until confirmed. Preserve the existing account, approval, ephemeral and tool restrictions. Keep the whole-answer path for unsupported argument sets.

Accumulate decoded deltas, split at LF (including CRLF across events), retain any unfinished tail, and pass completed lines through Eye's existing parser and safety checks. Track the consumed offset per item. Reconcile authoritative completed text against the consumed prefix, stop on mismatch, and never replay earlier actions. Flush a final unterminated line only on successful completion. Discard pending text on interruption, error or a superseded turn.

Before enabling this, exercise the fake server with split Korean text, multiple lines per event, leading JSON, commentary, unknown phase, replayed completions and cancellation. Verify zero duplicated actions, no retained transcript and unchanged approval behavior. Measure first **validated action** against whole-answer delivery on the same requests.
