import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:checked_json/checked_json.dart';
import 'package:fixture_protocol/fixture_protocol.dart';
import 'package:vm_service/vm_service.dart';
import 'package:vm_service/vm_service_io.dart';

/// A fixture app launched for evaluation, with a live connection to the
/// oracle it registered. The harness — never a tool under evaluation — owns
/// this launch, so launch itself can't flatter one tool, and the oracle is
/// reached straight over the VM service that no tool is told about.
final class FixtureHost {
  FixtureHost._(
    this._process,
    this._service,
    this._isolateId,
    this.vmServiceUri,
    this.output,
  );

  final Process _process;
  final VmService _service;
  final String _isolateId;

  /// The ws:// address the oracle announced, for a tool that attaches to the
  /// same running app.
  final Uri vmServiceUri;

  /// Everything the app wrote to stdout and stderr, for diagnosing a launch.
  final List<String> output;

  /// Builds [target] in [project] for macOS, runs the built binary, and
  /// connects to the oracle once the app announces its VM service.
  static Future<FixtureHost> launch({
    required String project,
    required String target,
    bool build = true,
    Duration startTimeout = const Duration(minutes: 2),
  }) async {
    if (build) {
      final result = await Process.run('flutter', [
        'build',
        'macos',
        '--debug',
        '--target',
        target,
      ], workingDirectory: project);
      if (result.exitCode != 0) {
        throw StateError(
          'flutter build macos failed for $target:\n'
          '${result.stdout}\n${result.stderr}',
        );
      }
    }

    final binary = _binaryIn(project);
    final process = await Process.start(
      binary.path,
      const [],
      workingDirectory: project,
    );
    final output = <String>[];
    final ready = Completer<Uri>();
    void watch(Stream<List<int>> stream) => stream
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
          output.add(line);
          final uri = _markerUri(line);
          if (uri != null && !ready.isCompleted) ready.complete(uri);
        });
    watch(process.stdout);
    watch(process.stderr);

    final Uri uri;
    try {
      uri = await ready.future.timeout(startTimeout);
    } on TimeoutException {
      process.kill();
      throw StateError(
        'the app did not announce its VM service within '
        '${startTimeout.inSeconds}s:\n${output.join('\n')}',
      );
    }

    final service = await vmServiceConnectUri(uri.toString());
    final vm = await service.getVM();
    final isolates = vm.isolates;
    if (isolates == null || isolates.isEmpty) {
      process.kill();
      throw StateError('the app announced its VM service but has no isolate');
    }
    return FixtureHost._(process, service, isolates.first.id!, uri, output);
  }

  /// Shows [screen] with its state reset, and returns that fresh state.
  Future<FixtureState> show(FixtureScreen screen) async {
    final response = await _service.callServiceExtension(
      showMethod,
      isolateId: _isolateId,
      args: {screenParameter: screen.name},
    );
    return FixtureState.fromJson(JsonObject.of(response.json!));
  }

  /// Reports the state the app has recorded — the oracle's word, not a tool's.
  Future<FixtureState> state() async {
    final response = await _service.callServiceExtension(
      stateMethod,
      isolateId: _isolateId,
    );
    return FixtureState.fromJson(JsonObject.of(response.json!));
  }

  Future<void> close() async {
    await _service.dispose();
    _process.kill();
  }

  static File _binaryIn(String project) => File(
    '$project/build/macos/Build/Products/Debug/'
    'fixture_app.app/Contents/MacOS/fixture_app',
  ).absolute;

  static Uri? _markerUri(String line) {
    const marker = '$vmServiceMarker ';
    final start = line.indexOf(marker);
    if (start < 0) return null;
    return Uri.tryParse(line.substring(start + marker.length).trim());
  }
}
