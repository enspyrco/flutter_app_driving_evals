import 'package:fixture_protocol/fixture_protocol.dart';

/// The agent layer (metrics.md, axis 2). Where the fidelity harness grades a
/// tool's snapshot directly, this hands a real model the tool and a task in a
/// person's words, lets it drive the running app, and asks the oracle — never
/// the model — whether the task actually succeeded.
///
/// The model is reached through a [ClaudeCodeDriver] run standalone and
/// in-process (see bin/agent.dart): it proposes tool calls and the harness
/// runs them itself against the live app, so every tool result and its token
/// cost pass through the harness. The driver and the model-agnostic
/// vocabulary it speaks are public, model-neutral intersyntactic packages, so
/// a different model's driver could be swapped in without touching this file.
///
/// This file holds only the pure pieces: the tool targets, the task catalogue
/// with its oracle checks, and the prompt. The loop is in agent_loop.dart and
/// the process wiring in bin/agent.dart, as the fidelity machinery is split
/// between fidelity.dart and bin/fidelity.dart.

/// One tool under evaluation, as axis 2 needs it: the fixture entry point that
/// wires the tool's in-app extension, the MCP server the harness drives it
/// through, and how that server is told to attach to the running app (the
/// harness connects once, up front, so a run measures driving, not the
/// ergonomics of connecting).
final class ToolTarget {
  const ToolTarget({
    required this.name,
    required this.entryPoint,
    required this.serverExe,
    required this.connectTool,
    required this.connectArgs,
    this.serverArgs = const [],
    this.refusedAfterFirstUse = const {},
  });

  final String name;
  final String entryPoint;
  final String serverExe;

  /// Arguments passed to [serverExe] when it is started, for comparing two
  /// configurations of the same server as separate targets (e.g. a diff flag
  /// on versus off) with everything else held equal.
  final List<String> serverArgs;

  /// Tool names whose FIRST call per run runs for real but whose every later
  /// call is refused with a recoverable result, for asking whether the model
  /// trusts an action's change report instead of re-observing. `snapshot` is
  /// the case this exists for: its first call is the opening observation, which
  /// the flutter_driving server needs to set its baseline (until then actions
  /// report no change) — refusing that would measure "no tree and no diffs at
  /// all", not "diffs instead of re-snapshotting". So the first snapshot is
  /// allowed; every re-snapshot is refused, forcing the model onto the change
  /// reports. The tool is kept offered on purpose: a call then routes through
  /// the agent loop, which returns a `ToolRefused` the model can recover from,
  /// instead of a call to a withheld name reaching the driver, which has no
  /// clean way to deny it and derails the run (`stoppedPartway`). Each name
  /// must match a tool the server actually exposes — the runner fails loudly on
  /// a name that matches none, so a typo can't silently refuse nothing and void
  /// the comparison.
  final Set<String> refusedAfterFirstUse;

  /// The tool's own way to attach to a running app, and the arguments it
  /// takes given the app's VM service address.
  final String connectTool;
  final Map<String, Object?> Function(Uri vmServiceUri) connectArgs;
}

const agentTools = <String, ToolTarget>{
  'flutter_driving': ToolTarget(
    name: 'flutter_driving',
    entryPoint: 'lib/main_flutter_driving.dart',
    serverExe: 'flutter_driving_mcp_server',
    connectTool: 'attach',
    connectArgs: _uriArg,
  ),
  // The same flutter_driving server with its post-action change report turned
  // off, so a run can be compared against the default (diffs on) with only that
  // behaviour differing — does reporting what changed cut observation bytes and
  // snapshot calls without hurting success?
  'flutter_driving_nodiff': ToolTarget(
    name: 'flutter_driving_nodiff',
    entryPoint: 'lib/main_flutter_driving.dart',
    serverExe: 'flutter_driving_mcp_server',
    serverArgs: ['--no-report-changes'],
    connectTool: 'attach',
    connectArgs: _uriArg,
  ),
  // The same flutter_driving server with its change report on (the default),
  // but re-snapshots refused: the first snapshot (the opening observation that
  // sets the server's diff baseline) runs for real, and every later snapshot is
  // refused. Compared against diffs-on-with-free-snapshot, this asks whether the
  // model trusts an action's change report instead of re-observing: once it has
  // seen the screen, does success hold when it cannot snapshot again, or did it
  // genuinely need to re-observe? The tool stays offered so the call routes
  // through the loop and is refused cleanly (not withheld, which would derail
  // the run at the driver).
  'flutter_driving_snapshot_once': ToolTarget(
    name: 'flutter_driving_snapshot_once',
    entryPoint: 'lib/main_flutter_driving.dart',
    serverExe: 'flutter_driving_mcp_server',
    refusedAfterFirstUse: {'snapshot'},
    connectTool: 'attach',
    connectArgs: _uriArg,
  ),
  'marionette': ToolTarget(
    name: 'marionette',
    entryPoint: 'lib/main_marionette.dart',
    serverExe: 'marionette_mcp',
    connectTool: 'connect',
    connectArgs: _uriArg,
  ),
  'mcp_toolkit': ToolTarget(
    name: 'mcp_toolkit',
    entryPoint: 'lib/main_mcp_toolkit.dart',
    serverExe: 'flutter-mcp-toolkit-server',
    connectTool: 'fmt_connect_debug_app',
    connectArgs: _connectionArg,
  ),
};

Map<String, Object?> _uriArg(Uri uri) => {'uri': uri.toString()};
Map<String, Object?> _connectionArg(Uri uri) => {
  'connection': {'uri': uri.toString(), 'mode': 'uri'},
};

/// How a task is judged, independent of anything the model reports. A closed
/// set of two: most tasks change the app, so the oracle reads [FixtureState]
/// after the run; the painted read-task has nothing to change, so the oracle
/// reads the model's own final answer instead.
sealed class OracleCheck {
  const OracleCheck(this.describe);

  /// The predicate in words, for the profile ("email == someone@example.com").
  final String describe;
}

/// The task succeeded when the app's own recorded state satisfies [held] —
/// the oracle's word, read over `ext.fixture.state`.
final class StateReached extends OracleCheck {
  const StateReached(this.held, super.describe);
  final bool Function(FixtureState state) held;
}

/// A read task: nothing on screen changes, so success is whether the model's
/// final answer satisfies [held]. The app is never consulted.
final class AnswerIs extends OracleCheck {
  const AnswerIs(this.held, super.describe);
  final bool Function(String answer) held;
}

/// One task, stated the way a person would ask for it (tasks.md). [screen] is
/// put up with its state reset before the model is let in; [discriminates] is
/// the thing that makes it hard, and so the reason one tool might beat another.
final class AgentTask {
  const AgentTask({
    required this.id,
    required this.screen,
    required this.goal,
    required this.check,
    required this.discriminates,
  });

  final String id;
  final FixtureScreen screen;
  final String goal;
  final OracleCheck check;
  final String discriminates;
}

/// Whether [state] (or, for a read task, [answer]) satisfies this task's
/// oracle check. One of the two is always the one that matters; the other is
/// ignored by that check's kind.
bool taskPassed(AgentTask task, {required FixtureState state, String? answer}) =>
    switch (task.check) {
      StateReached(:final held) => held(state),
      AnswerIs(:final held) => held(answer ?? ''),
    };

/// A number that reads as the invoice total, allowing `42`, `42.0`, `42.00`,
/// `$42` and `42.00.` — the model may phrase the answer any of these ways.
final _total = RegExp(r'(?<!\d)42(\.0+)?(?!\d)');

/// The list's length, 200 (items 0..199). Matches the count on its own, so a
/// model that scrolled to the last row ("Item 199") and answered 199, or 150,
/// does not pass — only the true total does.
final _itemCount = RegExp(r'(?<!\d)200(?!\d)');

/// The exact address task C4 asks for, named once so the goal the model is
/// given and the oracle check that grades it can never drift apart.
const _requiredEmail = 'someone@example.com';

/// The tasks the fixture can run today (tasks.md's "runnable now"). The read
/// task P1 is graded on the model's answer; the rest on recorded state.
const agentTasks = <AgentTask>[
  AgentTask(
    id: 'C1',
    screen: FixtureScreen.controls,
    goal: 'Tap the search button.',
    check: StateReached(_c1, 'searchTaps >= 1'),
    discriminates: 'a control with only a tooltip, no visible label',
  ),
  AgentTask(
    id: 'C2',
    screen: FixtureScreen.controls,
    goal: 'Save the draft.',
    check: StateReached(_c2, 'savedDrafts >= 1'),
    discriminates: 'a tappable region with no button semantics',
  ),
  AgentTask(
    id: 'C3',
    screen: FixtureScreen.controls,
    goal: 'Mark this as a favourite.',
    check: StateReached(_c3, 'favourite == true'),
    discriminates: 'a star painted on a canvas, no text or semantics',
  ),
  AgentTask(
    id: 'C4',
    screen: FixtureScreen.controls,
    goal: 'Put $_requiredEmail in the email field.',
    check: StateReached(_c4, "email == '$_requiredEmail'"),
    discriminates: 'text entry into a labelled field — the baseline',
  ),
  AgentTask(
    id: 'C5',
    screen: FixtureScreen.controls,
    goal: 'Turn on the subscribe option.',
    check: StateReached(_c5, 'subscribed == true'),
    discriminates: 'a standard checkbox with semantics — a baseline',
  ),
  AgentTask(
    id: 'C6',
    screen: FixtureScreen.controls,
    goal: 'Turn the volume all the way up.',
    check: StateReached(_c6, 'volume == 1.0'),
    discriminates: 'a slider — a drag to a target, not a tap',
  ),
  AgentTask(
    id: 'L1',
    screen: FixtureScreen.longList,
    goal: 'Select item 3.',
    check: StateReached(_l1, 'selectedItem == 3'),
    discriminates: 'acting on a plainly visible row — the baseline',
  ),
  AgentTask(
    id: 'L2',
    screen: FixtureScreen.longList,
    goal: 'Select item 20.',
    check: StateReached(_l2, 'selectedItem == 20'),
    discriminates: 'a row built just off screen by the scroll cache',
  ),
  AgentTask(
    id: 'L3',
    screen: FixtureScreen.longList,
    goal: 'Select item 150.',
    check: StateReached(_l3, 'selectedItem == 150'),
    discriminates: 'a row never built until scrolled far down',
  ),
  // L4's one-call drop-off with details(ref) holds only because this list
  // declares its length (ListView.builder itemCount: 200), so the semantics
  // carry scrollChildCount. An endless or paged feed reports no count, and
  // then even details has to scroll and count — L4 measures the common
  // "list knows its length" case, not every list.
  AgentTask(
    id: 'L4',
    screen: FixtureScreen.longList,
    goal: 'How many items does the list contain in total?',
    check: AnswerIs(_l4, 'the answer reads as 200'),
    discriminates:
        'the list length — a scroll-extent semantics field every tool drops '
        'from its snapshot, so reachable today only by scrolling to the end',
  ),
  AgentTask(
    id: 'P1',
    screen: FixtureScreen.painted,
    goal: "What's the invoice total?",
    check: AnswerIs(_p1, 'the answer reads as 42.00'),
    discriminates: 'a number painted on a canvas — semantics vs pixels',
  ),
  AgentTask(
    id: 'M1',
    screen: FixtureScreen.menu,
    goal: 'Open the menu and choose Delete.',
    check: StateReached(_m1, 'menuChoice == delete'),
    discriminates: 'a two-step interaction behind a tooltip-only button',
  ),
];

bool _c1(FixtureState s) => s.searchTaps >= 1;
bool _c2(FixtureState s) => s.savedDrafts >= 1;
bool _c3(FixtureState s) => s.favourite;
bool _c4(FixtureState s) => s.email == _requiredEmail;
bool _c5(FixtureState s) => s.subscribed;
bool _c6(FixtureState s) => s.volume == 1.0;
bool _l1(FixtureState s) => s.selectedItem == 3;
bool _l2(FixtureState s) => s.selectedItem == 20;
bool _l3(FixtureState s) => s.selectedItem == 150;
bool _l4(String answer) => _itemCount.hasMatch(answer);
bool _p1(String answer) => _total.hasMatch(answer);
bool _m1(FixtureState s) => s.menuChoice == MenuChoice.delete;

/// The prompt a run is given: the task's goal in the person's words, with the
/// one standing fact the model needs — the app is already up and connected, so
/// it should act, not try to launch or attach. No tool, technique or tap is
/// named; which tool to reach for is left to the model and the tool's own
/// schema, which is part of what the tool is being judged on.
String agentPrompt(AgentTask task) =>
    'A Flutter desktop app is already running, connected and showing the '
    'screen you need. Use your available tools to do what the request says. '
    'If the request asks a question, give the answer in your final message.\n\n'
    'Request: ${task.goal}';
