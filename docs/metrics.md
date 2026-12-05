# How we judge a tool

[docs/tasks.md](tasks.md) is what we ask a tool to do. This is how we score
what came back. Token cost — the subject of the [README](../README.md) — is
one axis here, and on its own it lies.

## Why token cost alone misleads

Token cost and accuracy are not just separate; they pull against each other
through a specific mechanism. **The cheapest observation is usually the one
that tells you least.** A tool returns a tight, cheap snapshot precisely
because it dropped the off-screen rows, skipped the canvas-painted text,
flattened the semantics it couldn't name. So a ranking by tokens alone
actively rewards blindness — the tool that sees the least wins.

The token number only becomes trustworthy once something else certifies the
tool actually *saw* the screen. That certificate is **observation fidelity**,
the first axis below, and it's why fidelity isn't just another column — it's
the one that makes the cost column honest.

The output of these evals is therefore **a profile, not a score.** "Whose tool
is good at what" is a table, not a winner.

## The axes

### 1. Observation fidelity — graded against the oracle, decoupled from success

The snapshot a tool hands the model is a *claim about the screen*. The oracle
knows the truth: what is actually visible, and what `FixtureState` holds. So we
grade the claim like a classifier — precision and recall over what's on
screen — independent of whether the task later succeeded. Two failure modes
fall out, and they matter in opposite directions:

- **Under-reporting (low recall).** Misses the semantics-less button, the
  painted total, the off-screen-but-built row. The model cannot act on what it
  cannot see. This is the cheap-because-blind failure.
- **Over-reporting (low precision).** Returns nodes that exist in the widget
  tree but aren't visible, so the model "taps" item 150 without scrolling.
  Convenient, and a *lie about what a user sees*. A tool can post great task
  success this way while being a poor description of the real UI.

Measurable in the deterministic layer, with no model and no API key: show a
screen, take the tool's snapshot, compare its reported set against the known
visible set. Cheap enough for CI. **Build this first** — it is what keeps the
token eval from lying.

### 2. Cost to reliably complete — not cost per call

Fold cost and capability into the thing actually worth caring about: **tokens
and dollars per success**, over N runs. A tool that is cheap per observation
but needs twenty flailing calls is not cheap. And run each task ~10×, so the
headline is a **success rate with its variance**, not a single did-it-work.
Flaky driving (7/10) is a different product from reliable driving (10/10) at
the same mean cost, and one run hides that entirely.

### 3. Failure behaviour — the cost and safety of the "no"

When a tool *can't* find the target, what does it do? Fail clean ("I can't
locate it") or wander — burn fifty calls tapping coordinates, maybe mutating
state it shouldn't? This is where an agent does real damage, and it is
invisible to any success-only metric. Probe it with a deliberately impossible
task (ask for a control that isn't on the screen) and record calls-until-
giving-up and whether `FixtureState` was touched on the way.

### 4. Observation side effects — does looking perturb the app?

A passive read and a read-with-a-side-effect are different things. Scrolling to
"see" item 150 has *moved* the app; a screenshot that pauses rendering, a
launch that steals the user's focus, a hot-reload that resets state. Recorded
per tool, since it changes what the next task starts from. Focus-stealing is
the already-named instance; this is the general case.

## The profile

No scalar. The deliverable is a table of task-families × axes:

| Task family | Success rate | Cost / success | Fidelity (P / R) | Perturbs? |
|---|---|---|---|---|
| labelled controls | | | | |
| semantics-less | | | | |
| painted / vision | | | | |
| scrolling | | | | |
| multi-step | | | | |
| native (fixture gap) | | | | |

One tool wins painted/vision because it screenshots; another wins on cost
because it never screenshots — and the fidelity column shows those are the
same fact seen twice. That juxtaposition is the point of the whole repo.

## Build order

1. **Fidelity** (axis 1) — deterministic, no key, CI-cheap, and it certifies
   the cost numbers already documented.
2. **Cost-to-complete + success rate** (axis 2) — the agent layer, real tokens
   from `claude -p`.
3. **Failure behaviour** (axis 3) and **side effects** (axis 4) — folded into
   the same agent runs once the harness records them.
