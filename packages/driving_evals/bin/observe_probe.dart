import 'dart:io';

import 'package:driving_evals/src/agent_eval.dart';
import 'package:driving_evals/src/fixture_host.dart';
import 'package:driving_evals/src/mcp_session.dart';
import 'package:fixture_protocol/fixture_protocol.dart';

/// Diagnostic for the observation-cost axis: for one tool, launch the fixture
/// on each screen, connect the tool's MCP server, call its observation tool,
/// and report the bytes that observation carries. No model, no seat token — it
/// drives the MCP servers directly, so it is free to run as often as you like.
///
///   dart run bin/observe_probe.dart `<tool>`              # byte table, all screens
///   dart run bin/observe_probe.dart `<tool>` --tools      # list the tool's tools
///   dart run bin/observe_probe.dart `<tool>` --raw `<screen>`
///
/// The observation tool each target uses is named in [_observeTool]; pass
/// `--observe <name>` to override it (e.g. to probe a tool not yet mapped).
/// Each is the tool's semantics-tree view — what a driving model reads to find
/// an element — so the byte counts compare like with like.
const _observeTool = <String, String>{
  'flutter_driving': 'snapshot',
  'marionette': 'get_interactive_elements',
  'mcp_toolkit': 'fmt_semantic_snapshot',
};

Future<void> main(List<String> args) async {
  if (args.isEmpty) {
    stderr.writeln(
      'usage: dart run bin/observe_probe.dart <tool> '
      '[--tools | --raw <screen> | --observe <name>]',
    );
    exitCode = 64;
    return;
  }
  final tool = agentTools[args[0]];
  if (tool == null) {
    stderr.writeln('unknown tool: ${args[0]} (${agentTools.keys.join(', ')})');
    exitCode = 64;
    return;
  }

  final listOnly = args.contains('--tools');
  final observe = _flag(args, '--observe') ?? _observeTool[tool.name];
  final rawScreen = _flag(args, '--raw');

  if (!listOnly && observe == null) {
    stderr.writeln(
      'no observation tool mapped for ${tool.name}; pass --observe <name>',
    );
    exitCode = 64;
    return;
  }

  if (listOnly) {
    await _withTool(tool, FixtureScreen.controls, (session) async {
      final tools = await session.tools();
      print('=== ${tool.name}: ${tools.length} tools ===');
      for (final t in tools) {
        print('  ${t.name}');
      }
    });
    return;
  }

  if (rawScreen != null) {
    final screen = _screen(rawScreen);
    await _withTool(tool, screen, (session) async {
      final reply = await session.call(observe!);
      final text = reply.texts.join('\n');
      print('=== ${tool.name}.$observe on ${screen.name} ===');
      print('text bytes: ${text.length}   png count: ${reply.pngs.length}');
      print('--- raw ---');
      print(text);
    });
    return;
  }

  // Default: sweep every screen and print a byte table.
  print('=== ${tool.name} observation cost (via $observe) ===');
  print('  screen       text B   pngs');
  for (final screen in FixtureScreen.values) {
    await _withTool(tool, screen, (session) async {
      final reply = await session.call(observe!);
      final bytes = reply.texts.join('\n').length;
      print(
        '  ${screen.name.padRight(11)}  ${bytes.toString().padLeft(6)}   '
        '${reply.pngs.length}',
      );
    });
  }
}

/// Launches the fixture on [screen], connects [tool]'s MCP server, runs [body],
/// then tears both down.
Future<void> _withTool(
  ToolTarget tool,
  FixtureScreen screen,
  Future<void> Function(McpSession session) body,
) async {
  final host = await FixtureHost.launch(
    project: '../fixture_app',
    target: tool.entryPoint,
    build: true,
  );
  McpSession? session;
  try {
    await host.show(screen);
    session = await McpSession.start(tool.serverExe, const []);
    await session.call(tool.connectTool, tool.connectArgs(host.vmServiceUri));
    await body(session);
  } finally {
    await session?.close();
    await host.close();
  }
}

/// The value after [name] in [args], or null if the flag is absent.
String? _flag(List<String> args, String name) {
  final i = args.indexOf(name);
  return (i >= 0 && i + 1 < args.length) ? args[i + 1] : null;
}

FixtureScreen _screen(String name) =>
    FixtureScreen.values.firstWhere((s) => s.name == name);
