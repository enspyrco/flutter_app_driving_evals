import 'dart:convert';
import 'dart:io';

import 'package:claude_code_runner/claude_code_runner.dart';
import 'package:driving_evals/src/agent_eval.dart';
import 'package:driving_evals/src/agent_loop.dart';
import 'package:driving_evals/src/fixture_host.dart';
import 'package:driving_evals/src/mcp_session.dart';
import 'package:fixture_protocol/fixture_protocol.dart';
import 'package:is_claude_code_driver/is_claude_code_driver.dart';
import 'package:is_model_vocabulary/is_model_vocabulary.dart';
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart';
import 'package:is_unix_socket_user_check/is_unix_socket_user_check.dart';

/// The agent-layer harness (metrics.md, axis 2). Hands one real model a task
/// in a person's words and the tool under evaluation, lets it drive the
/// running fixture app, then asks the oracle — not the model — whether it
/// worked, recording the real tokens and dollars the run spent.
///
///   dart run bin/agent.dart `<tool>` `<taskId>` [runs]
///   dart run bin/agent.dart flutter_driving C4        # one run, the baseline
///   dart run bin/agent.dart flutter_driving L3 10     # success rate over 10
///
/// The model is reached through a [ClaudeCodeDriver] started in-process, under
/// a Claude Code seat whose setup-token is read from the environment (see
/// [_seatVar]) — never `ANTHROPIC_API_KEY`, which would meter billing. Run it
/// through env-run so the token is present:
///
///   env-run DRIVING_EVALS_SEAT_TOKEN -- dart run bin/agent.dart flutter_driving C4
///
/// Each run is a real model call spending real subscription tokens, so the
/// full catalogue × tools × 10 is dollars, not cents; the matrix is never run
/// implicitly — one tool, one task a call.

/// The environment variable holding the Claude Code seat's setup-token.
const _seatVar = 'DRIVING_EVALS_SEAT_TOKEN';

/// The environment variable overriding which model the seat calls.
const _modelVar = 'DRIVING_EVALS_MODEL';
const _defaultModel = 'claude-sonnet-5-5';

/// How many model turns one run may take before it is cut off.
const _maxTurns = 30;

/// How long one whole run (the model's turns and the tool calls between them)
/// may take before the driver stops it.
const _runLimit = Duration(minutes: 6);

const _systemPrompt =
    'You are driving a running Flutter desktop app for an evaluation, using '
    'only the tools you are given. Do exactly what each request asks, then '
    'stop. Do not ask for confirmation.';

Future<void> main(List<String> args) async {
  if (args.length < 2) {
    stderr.writeln('usage: dart run bin/agent.dart <tool> <taskId> [runs]');
    stderr.writeln('  tools: ${agentTools.keys.join(', ')}');
    stderr.writeln('  tasks: ${agentTasks.map((t) => t.id).join(', ')}');
    exitCode = 64;
    return;
  }
  final tool = agentTools[args[0]];
  if (tool == null) {
    stderr.writeln('unknown tool: ${args[0]}');
    exitCode = 64;
    return;
  }
  final task = _taskById(args[1]);
  if (task == null) {
    stderr.writeln('unknown task: ${args[1]}');
    exitCode = 64;
    return;
  }
  final runs = args.length > 2 ? int.parse(args[2]) : 1;

  final credential = _seatCredential();
  if (credential == null) {
    stderr.writeln(
      '$_seatVar is not set or not a 108-character setup-token. Run through '
      'env-run with a Claude Code seat token (claude setup-token):\n'
      '  env-run $_seatVar -- dart run bin/agent.dart ${args.join(' ')}',
    );
    exitCode = 69;
    return;
  }
  final model = ModelName.parse(
    Platform.environment[_modelVar] ?? _defaultModel,
  )!;
  final signIn = _seatSignIn;

  final caller = await _currentUser();
  if (caller == null) {
    stderr.writeln('could not read this process\'s user id');
    exitCode = 69;
    return;
  }
  final version = await ClaudeCodeVersion.of('claude');
  final flags = version == null
      ? ClaudeCodeFlags.everyFlag
      : ClaudeCodeFlags.forVersion(version) ?? ClaudeCodeFlags.everyFlag;

  final socketDir = Directory.systemTemp.createTempSync('driving_evals_driver');
  final socket = File('${socketDir.path}/driver.sock');
  final driver = await ClaudeCodeDriver.start(
    {signIn: credential},
    caller: caller,
    socket: socket,
    flags: flags,
    limit: _runLimit,
  );
  Future<Outcome<ModelReply>> ask(ModelCall call) => askDriverAt(socket, call);

  print('── ${tool.name} / ${task.id}: ${task.goal} ──');
  print('   grades: ${task.check.describe}');
  print(
    '   model $model, $runs run${runs == 1 ? '' : 's'}, '
    'up to $_maxTurns turns each\n',
  );

  final results = <_Run>[];
  try {
    for (var i = 0; i < runs; i++) {
      final result = await _oneRun(
        tool: tool,
        task: task,
        ask: ask,
        signIn: signIn,
        model: model,
        build: i == 0,
      );
      results.add(result);
      _printRun(i + 1, task, result);
    }
  } finally {
    await driver.close();
    socketDir.deleteSync(recursive: true);
  }
  _printAggregate(tool, task, results);
  _writeTrace(tool, task, model, results);
}

/// Writes the run set as JSON Lines — one line per run, each carrying the run's
/// outcome and its full call trace — so the observation cost and which parts of
/// each tool's observation the model actually acted on can be studied offline.
/// The model call itself is never recorded; only the tool side the harness saw.
void _writeTrace(
  ToolTarget tool,
  AgentTask task,
  ModelName model,
  List<_Run> results,
) {
  if (results.isEmpty) return;
  final dir = Directory('.dart_tool/driving_evals/traces')
    ..createSync(recursive: true);
  final stamp = DateTime.now().toIso8601String().replaceAll(':', '-');
  final file = File(
    '${dir.path}/${tool.name}_${task.id}_${model.value}_$stamp.jsonl',
  );
  final lines = [
    for (final (i, r) in results.indexed)
      jsonEncode({
        'tool': tool.name,
        'task': task.id,
        'model': model.value,
        'run': i + 1,
        'passed': r.passed,
        'stop': r.run.stop.name,
        'tokens': r.run.usage.total,
        'input': r.run.usage.input,
        'output': r.run.usage.output,
        'cacheRead': r.run.usage.cacheRead,
        'cacheCreation': r.run.usage.cacheCreation,
        'toolCalls': r.run.toolCalls,
        'toolResultBytes': r.run.toolResultBytes,
        'answer': r.run.answer,
        'calls': [for (final c in r.run.trace) c.toJson()],
      }),
  ];
  file.writeAsStringSync('${lines.join('\n')}\n');
  print('   trace → ${file.path}');
}

/// One run end to end: launch the app, show the task's screen, connect the
/// tool, let the model drive, then read the oracle.
Future<_Run> _oneRun({
  required ToolTarget tool,
  required AgentTask task,
  required AsksModel ask,
  required ModelSignInName signIn,
  required ModelName model,
  required bool build,
}) async {
  final host = await FixtureHost.launch(
    project: '../fixture_app',
    target: tool.entryPoint,
    build: build,
  );
  McpSession? session;
  try {
    await host.show(task.screen);
    session = await McpSession.start(tool.serverExe, tool.serverArgs);
    await session.call(tool.connectTool, tool.connectArgs(host.vmServiceUri));

    final exposed = await session.tools();
    final exposedNames = {for (final t in exposed) t.name};
    final missing = tool.refusedAfterFirstUse.difference(exposedNames);
    if (missing.isNotEmpty) {
      throw StateError(
        'refused tool(s) ${missing.toList()..sort()} not exposed by '
        '${tool.serverExe} (exposes ${exposedNames.toList()..sort()}) — '
        'a refused name that matches nothing would void the comparison',
      );
    }

    final run = await runAgent(
      ask: ask,
      signIn: signIn,
      model: model,
      systemPrompt: _systemPrompt,
      prompt: agentPrompt(task),
      tools: offeredFrom(exposed),
      run: runAgainst(session, refuseAfterFirstUse: tool.refusedAfterFirstUse),
      maxTurns: _maxTurns,
    );

    final state = await host.state();
    final passed = taskPassed(task, state: state, answer: run.answer);
    return _Run(run, state, passed);
  } finally {
    await session?.close();
    await host.close();
  }
}

void _printRun(int n, AgentTask task, _Run r) {
  final run = r.run;
  print(
    '  run ${n.toString().padLeft(2)}  ${r.passed ? 'PASS' : 'fail'}  '
    '${run.usage.total} tok  '
    '${run.toolCalls} calls  '
    '${run.modelTurns} turns  '
    '${run.toolResultBytes} result B  '
    '[${run.stop.name}]'
    '${r.passed ? '' : '  → ${_failLine(task, r)}'}',
  );
}

/// Why a run was judged a fail. A run the model finished shows what the oracle
/// read — the recorded state, or the model's answer for a read task. A run
/// that did not finish (the driver could not run it, it was cut off, or it hit
/// the turn cap) shows the reason it stopped, which is the real diagnostic.
String _failLine(AgentTask task, _Run r) {
  final run = r.run;
  if (run.stop != AgentStop.finished) {
    return 'why: ${run.answer.replaceAll('\n', ' ')}';
  }
  return switch (task.check) {
    StateReached() => r.state.toJson().toString(),
    AnswerIs() => 'answer: ${run.answer.replaceAll('\n', ' ')}',
  };
}

void _printAggregate(ToolTarget tool, AgentTask task, List<_Run> results) {
  final passes = results.where((r) => r.passed).length;
  print('\n=== ${tool.name} / ${task.id} over ${results.length} ===');
  print('   success  $passes/${results.length}');
  if (results.isEmpty) return;
  final tokens = results.map((r) => r.run.usage.total);
  final calls = results.map((r) => r.run.toolCalls);
  final resultBytes = results.map((r) => r.run.toolResultBytes);
  print('   tokens        ${_mean(tokens).round()} mean');
  print('   tool calls    ${_mean(calls).toStringAsFixed(1)} mean');
  print(
    '   result bytes  ${_mean(resultBytes).round()} mean  '
    '(the observation cost)',
  );
}

double _mean(Iterable<num> xs) {
  final list = xs.toList();
  return list.isEmpty ? 0 : list.fold<num>(0, (a, b) => a + b) / list.length;
}

/// The seat's setup-token from the environment as a [ClaudeCodeSignIn], or
/// null when it is missing or malformed.
ClaudeCodeSignIn? _seatCredential() {
  final raw = Platform.environment[_seatVar];
  return raw == null ? null : ClaudeCodeSetupToken.parse(raw);
}

/// This process's user id, which must match the driver's caller for its
/// socket to answer.
Future<UserId?> _currentUser() async {
  final result = await Process.run('id', ['-u']);
  if (result.exitCode != 0) return null;
  // cast-ok: Process.run with the default stdoutEncoding returns a String.
  final uid = int.tryParse((result.stdout as String).trim());
  return uid == null ? null : UserId.parse(uid);
}

AgentTask? _taskById(String id) {
  for (final task in agentTasks) {
    if (task.id == id) return task;
  }
  return null;
}

final _seatSignIn = ModelSignInName.parse('seat')!;

final class _Run {
  const _Run(this.run, this.state, this.passed);
  final AgentRun run;
  final FixtureState state;
  final bool passed;
}
