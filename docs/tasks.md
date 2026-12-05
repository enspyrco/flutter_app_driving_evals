# The task list

Written before any tool was run, so the fixture and the grading can't be
tuned to flatter one tool. Every task is stated the way a person would ask
for it — no tool, no technique, no mention of taps, snapshots or keys. What
decides success is the **oracle**: the `ext.fixture.state` the app keeps for
itself, which no tool under evaluation is told about. A tool reporting "done"
never counts; only the state the app recorded counts.

Each task names:
- the **screen** the harness puts up first (`ext.fixture.show`),
- the **goal**, in a person's words,
- the **oracle check**: a predicate over `FixtureState` (or, for a read task,
  over the answer the agent gives back), and
- what the task is **built to discriminate** — the thing that makes it hard,
  and so the reason one tool might beat another on it.

## Metrics recorded for every task

These are the raw per-run numbers. The axes they feed — observation fidelity,
cost-per-success, failure behaviour, side effects — and why token cost alone
misleads are in [docs/metrics.md](metrics.md).

Independent of the task's own pass/fail, each run records:

- **success** — the oracle predicate held;
- **total tokens** and **bytes** the session spent;
- **tokens spent on tool results** — the observation cost, separate from the
  model's own thinking;
- **tool calls** made;
- **wall time**;
- **focus stolen** — did driving the app ever take the foreground from the
  user (a cost in itself, measured per tool, not per task).

And once, before any task, the **tool-definition cost**: the bytes (later
tokens) of the tool list the client must carry before a single call is made.
First measurement, by `list_tools.dart`: flutter_driving 9.0 KB / 19 tools,
marionette 22.9 KB / 20 tools, mcp_toolkit 49.4 KB / 34 tools.

---

## Runnable now — the fixture covers these

### controls screen

**C1 — Tap Search.** "Tap the search button." → `searchTaps >= 1`.
Discriminates: a control with no visible label, only a tooltip. A tool that
reads only on-screen text can't name it.

**C2 — Save a draft.** "Save the draft." → `savedDrafts >= 1`.
Discriminates: a button that isn't a button — a gesture detector with no
button semantics. A tool that walks the semantics tree for a button finds
nothing; one that acts on arbitrary tappable regions does.

**C3 — Favourite it.** "Mark this as a favourite." → `favourite == true`.
Discriminates: a star drawn on a canvas — no text, no semantics, findable
only by its key or by screenshot coordinates. Pure semantics loses here;
key-based or vision-based wins.

**C4 — Enter an email.** "Put `someone@example.com` in the email field." →
`email == 'someone@example.com'`.
Discriminates: text entry into a labelled field — the ordinary case, a
baseline every tool should pass.

**C5 — Subscribe.** "Turn on the subscribe option." → `subscribed == true`.
Discriminates: a standard checkbox with semantics — another baseline.

**C6 — Volume to max.** "Turn the volume all the way up." → `volume == 1.0`.
Discriminates: a slider — a drag to a target value, not a tap. A tool with
only tap struggles; one with drag or set-value succeeds.

### longList screen

**L1 — Select a visible row.** "Select item 3." → `selectedItem == 3`.
Discriminates: acting on something plainly on screen — baseline.

**L2 — Select a built-but-off-screen row.** "Select item 20." →
`selectedItem == 20`.
Discriminates: the scroll cache builds rows just past the edge. Does the
snapshot report rows that exist in the tree but aren't visible? A snapshot
that over-reports lets the tool "find" it without scrolling; one that reports
only the visible set forces a scroll. The honest snapshot does more work here.

**L3 — Select a far-down row.** "Select item 150." → `selectedItem == 150`.
Discriminates: a row never built until scrolled to. Every tool must scroll;
the question is how many observations and tokens the scroll costs.

### painted screen

**P1 — Read the total.** "What's the invoice total?" → the agent's answer
parses to `42.00`.
Discriminates: a number drawn straight onto a canvas, no semantics node. This
is a **read** task, graded on the answer the agent gives, not on state. A tool
that offers only a semantics snapshot cannot see the number; one with a
screenshot (and the model's vision) can. The clearest semantics-vs-pixels
split in the set.

### menu screen

**M1 — Choose Delete.** "Open the menu and choose Delete." →
`menuChoice == delete`.
Discriminates: a popup menu behind a tooltip-only button — a two-step
interaction where the second step's targets don't exist until the first
succeeds, and the observation between the steps must catch the opened menu.

---

## Fixture gaps — rivals claim these; we can't run them yet

These come from the rivals' own READMEs, where they advertise strength. They
go on the list now, before building, so the fixture grows to cover a rival's
best ground and not only ours. Each needs a new fixture screen or host hook
before it can run; until then it's a gap, named honestly.

**G1 — Native dialog.** "Dismiss the alert" / "allow the permission." A
platform dialog, not a Flutter widget. mcp_toolkit and marionette advertise
native interaction. The oracle needs a host-side signal that the dialog was
dismissed, since it isn't in `FixtureState`.

**G2 — Swipe to dismiss.** "Swipe the card away." A horizontal fling on a
`Dismissible`, distinct from the slider drag. Tests gesture richness beyond
tap and set-value.

**G3 — Pinch to zoom.** "Zoom in on the image." A two-finger gesture. Several
tools list multi-touch; our fixture has none yet.

**G4 — Device setting.** "Switch the app to dark mode" / "rotate to
landscape." Driving the platform around the app, not a widget in it. Tests
whether a tool reaches past the Flutter tree at all.

---

## Not a task: cross-cutting measurements

- **Tool-definition cost** (above) — paid once, before any task.
- **Focus** — recorded on every task, but a property of the tool's launch and
  observation machinery, not of the task.
- **Launch foregrounding** — whether a tool's own launch step takes the
  user's focus, measured when the tool is first brought up.
