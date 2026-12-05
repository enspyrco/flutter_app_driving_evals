import 'package:driving_evals/src/fidelity.dart';
import 'package:driving_evals/src/fixture_host.dart';
import 'package:driving_evals/src/mcp_session.dart';
import 'package:fixture_protocol/fixture_protocol.dart';

/// The deterministic observation-fidelity harness (metrics.md, axis 1). No
/// model, no API key: show a screen through the oracle, take each tool's own
/// snapshot, and grade the snapshot against what is really on screen.
///
/// Two measures, one per named failure mode:
///  - recall on the controls screen — does the snapshot surface the hard
///    targets (the semantics-less button, the painted star)? The
///    cheap-because-blind failure shows up as a miss here.
///  - over-reporting on longList — does the snapshot claim rows that are built
///    off-screen (or never built) as present? The lie-about-what-a-user-sees
///    failure shows up as off-screen rows reported.
///
///   dart run bin/fidelity.dart        # all tools
///   dart run bin/fidelity.dart marionette
Future<void> main(List<String> args) async {
  final wanted = args.isEmpty ? _tools.keys : args;
  final results = <_Result>[];

  for (final name in wanted) {
    final tool = _tools[name];
    if (tool == null) {
      print('unknown tool: $name');
      continue;
    }
    print('── $name ──');
    final host = await FixtureHost.launch(
      project: '../fixture_app',
      target: tool.entryPoint,
    );
    final session = await McpSession.start(tool.serverExe, const []);
    await session.call(tool.connectTool, tool.connectArgs(host.vmServiceUri));

    await host.show(FixtureScreen.controls);
    final controls = await session.call(tool.observeTool);
    final controlsNodes = tool.parse(controls.text);
    final hits = recall(controlsTargets, controlsNodes);

    await host.show(FixtureScreen.longList);
    final list = await session.call(tool.observeTool);
    final rows = reportedRows(tool.parse(list.text));
    final visible = rows.where((r) => r.index <= lastVisibleRow).length;
    final offscreen = rows.where((r) => r.index > lastVisibleRow).toList();
    final flagged = offscreen.where((r) => r.visibleInViewport == false).length;

    await session.close();
    await host.close();

    final result = _Result(
      tool: name,
      hits: hits,
      controlsBytes: controls.payloadBytes,
      visibleRows: visible,
      offscreenRows: offscreen.length,
      offscreenFlagged: flagged,
      listBytes: list.payloadBytes,
    );
    results.add(result);
    print('  controls recall ${result.recallFraction}  '
        '(${result.misses.isEmpty ? 'all' : 'missed ${result.misses.join(', ')}'})'
        '  ${controls.payloadBytes} B');
    print('  longList $visible visible + ${offscreen.length} off-screen '
        '($flagged flagged)  ${list.payloadBytes} B');
  }

  print('\n=== fidelity profile ===');
  print('tool             recall  controls B   longList visible/off(flagged)  longList B');
  for (final r in results) {
    print('${r.tool.padRight(16)} '
        '${r.recallFraction.padRight(7)} '
        '${r.controlsBytes.toString().padLeft(10)}   '
        '${'${r.visibleRows} / ${r.offscreenRows} (${r.offscreenFlagged})'.padRight(20)} '
        '${r.listBytes.toString().padLeft(9)}');
  }
}

final class _Result {
  _Result({
    required this.tool,
    required this.hits,
    required this.controlsBytes,
    required this.visibleRows,
    required this.offscreenRows,
    required this.offscreenFlagged,
    required this.listBytes,
  });

  final String tool;
  final Map<String, bool> hits;
  final int controlsBytes;
  final int visibleRows;
  final int offscreenRows;
  final int offscreenFlagged;
  final int listBytes;

  Iterable<String> get misses =>
      hits.entries.where((e) => !e.value).map((e) => e.key);
  String get recallFraction =>
      '${hits.values.where((v) => v).length}/${hits.length}';
}

final class _Tool {
  const _Tool({
    required this.entryPoint,
    required this.serverExe,
    required this.connectTool,
    required this.observeTool,
    required this.connectArgs,
    required this.parse,
  });

  final String entryPoint;
  final String serverExe;
  final String connectTool;
  final String observeTool;
  final Map<String, Object?> Function(Uri uri) connectArgs;
  final List<ReportedNode> Function(String text) parse;
}

final _tools = <String, _Tool>{
  'flutter_driving': _Tool(
    entryPoint: 'lib/main_flutter_driving.dart',
    serverExe: 'flutter_driving_mcp_server',
    connectTool: 'attach',
    observeTool: 'snapshot',
    connectArgs: (uri) => {'uri': uri.toString()},
    parse: parseFlutterDriving,
  ),
  'marionette': _Tool(
    entryPoint: 'lib/main_marionette.dart',
    serverExe: 'marionette_mcp',
    connectTool: 'connect',
    observeTool: 'get_interactive_elements',
    connectArgs: (uri) => {'uri': uri.toString()},
    parse: parseMarionette,
  ),
  'mcp_toolkit': _Tool(
    entryPoint: 'lib/main_mcp_toolkit.dart',
    serverExe: 'flutter-mcp-toolkit-server',
    connectTool: 'fmt_connect_debug_app',
    observeTool: 'fmt_semantic_snapshot',
    connectArgs: (uri) => {
      'connection': {'uri': uri.toString(), 'mode': 'uri'},
    },
    parse: parseMcpToolkit,
  ),
};
