# flutter_app_driving_evals

Tool-neutral evals for the tools that let an agent drive a running Flutter
app — [flutter_driving](https://github.com/enspyrco/flutter_driving),
[marionette](https://github.com/leancodepl/marionette_mcp),
[mcp_flutter](https://github.com/Arenukvern/mcp_flutter),
[flutter_pinocchio](https://github.com/knowunity/flutter_pinocchio), the
[dart-lang/ai](https://github.com/dart-lang/ai) server, and others.

One fixture app, the same screens for every tool, and an **oracle** no tool
can see: the app registers two VM service methods (`ext.fixture.show`,
`ext.fixture.state`) that only the harness calls, so a tool's own report of
success never counts — only the state the app recorded counts.

The tasks and what each is built to discriminate are in
[docs/tasks.md](docs/tasks.md), written before any tool was run so the fixture
and grading can't be tuned to flatter one tool.

The headline question is **token cost**: what does it cost, in tokens, to get
real work done through each tool? The rest of this file is how we answer that
honestly. But token cost on its own lies — the cheapest observation is often
the one that saw the least — so it is one axis of four. The full scoring
(observation fidelity, cost-per-success, failure behaviour, side effects) and
why cost alone misleads are in [docs/metrics.md](docs/metrics.md).

## How we count tokens

Three costs, measured from three different places. Two of them are real tokens
with no extra tooling; one is bytes until it's calibrated.

### 1. Tool-definition cost — paid once, before any work

Every client that loads a tool's MCP server carries its tool list (each
tool's name, description and JSON input schema) in context before a single
call is made. We dump that list with `list_tools.dart` and measure it.

First measurement, in **bytes** (not yet tokens):

| Tool | Tools | Bytes |
|---|---:|---:|
| flutter_driving | 19 | 9,011 |
| marionette | 20 | 22,883 |
| mcp_toolkit | 34 | 49,409 |

To turn those bytes into tokens we send the dumped text to the Anthropic
`count_tokens` endpoint (see [the key, below](#the-count_tokens-key)). This is
a one-off per tool, so the key is convenient but not on any hot path.

### 2. Per-task total — real tokens, free from the agent

The agent layer runs each task through headless `claude -p` with one tool's
MCP server attached. We ask for `--output-format json` and read the `usage`
block it returns, which is the model's own accounting, not an estimate:

```jsonc
"usage": {
  "input_tokens": 2,                      // fresh prompt tokens this run
  "cache_creation_input_tokens": 28766,   // content newly written to cache
  "cache_read_input_tokens": 0,           // content served from cache
  "output_tokens": 4,
  "output_tokens_details": { "thinking_tokens": 0 }
},
"total_cost_usd": 0.28777
```

The **total tokens** a task spent is the sum of input, cache-creation,
cache-read and output tokens; the **dollar cost** comes back directly as
`total_cost_usd`. No `count_tokens` call, no tokenizer of our own — this is
the decisive number and it costs nothing beyond running the task.

A note on caching: a token first sent lands in `cache_creation_input_tokens`
and is billed at the write rate; the same token on a later turn moves to
`cache_read_input_tokens` at the much cheaper read rate. Both are real tokens
and both are reported, so the totals are honest; `total_cost_usd` already
applies the right rate to each. When comparing tools we report both the raw
token total and the dollar cost, because a tool that re-sends a large snapshot
every turn pays the write rate for it over and over.

### 3. Observation cost — tokens spent on tool results

This is the number the whole project exists to expose: of a task's tokens, how
many were the *tool telling the model what it sees* — the snapshots,
screenshots and action replies — as opposed to the model's own reasoning. Two
layers measure it, cheap-and-blunt and exact.

**Deterministic layer (no model).** The same screen, every tool: fire one
observation and measure the reply the model *would* be sent — text as UTF-8
bytes, images as base64 bytes. There is no model call here, so there is no
`usage` to read; the number is bytes on the wire. We convert to tokens either
with `count_tokens` or with a bytes→tokens ratio calibrated once per content
kind (text and base64-PNG tokenize at stable, different rates). Cheap enough to
run in CI on every change.

**Agent layer (attribution from the stream).** Switch `claude -p` to
`--output-format stream-json` and each turn reports its own `usage`, including
the `cache_creation_input_tokens` written that turn. A fresh tool result is
new content, so it shows up as that turn's cache-creation jump; summing those
jumps across the turns that carried tool results attributes the observation
cost in **real tokens, straight from the stream, with no separate tokenizer**.
(This attribution leans on the cache behaviour above; we verify it on a real
multi-turn run before trusting the split, and fall back to the deterministic
layer's bytes where the stream is ambiguous.)

### The count_tokens key

Turning bytes into tokens for costs (1) and the deterministic half of (3) uses
`POST https://api.anthropic.com/v1/messages/count_tokens` with header
`anthropic-version: 2026-10-21`, which needs `ANTHROPIC_API_KEY`. Nothing on
the decisive path — the per-task totals in (2) and the stream attribution in
(3) — needs it. Until a key is present we record and keep every payload on
disk as bytes, so the token conversion can be run later without re-running any
task.
