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
    this._appPid,
    this._service,
    this._isolateId,
    this.vmServiceUri,
    this.output,
  );

  /// The OS process id of the running app, from the VM service. The app is
  /// started detached with `open`, so there is no child process to hold —
  /// [close] ends it by this pid.
  final int _appPid;
  final VmService _service;
  final String _isolateId;

  /// The ws:// address the oracle announced, for a tool that attaches to the
  /// same running app.
  final Uri vmServiceUri;

  /// Everything the app wrote to stdout and stderr, for diagnosing a launch.
  final List<String> output;

  /// Builds [target] in [project] for macOS, starts the built app behind the
  /// frontmost window with `open -g` so launch never steals the user's focus,
  /// and connects to the oracle once the app announces its VM service.
  ///
  /// `flutter run` and running the binary directly both bring a macOS app to
  /// the front; only `open -g` on the bundle starts it in the background. Its
  /// output goes to a file (there is no child process once `open` returns),
  /// and the VM service address is read from there.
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

    final bundle = _bundleIn(project);
    final outputFile =
        File('$project/.dart_tool/driving_evals/app_output.log').absolute;
    outputFile.parent.createSync(recursive: true);
    outputFile.writeAsStringSync('');
    final opened = await Process.run('open', [
      '-n',
      '-g',
      '--stdout',
      outputFile.path,
      '--stderr',
      outputFile.path,
      bundle.path,
    ], workingDirectory: project);
    if (opened.exitCode != 0) {
      throw StateError('open failed to start the app: ${opened.stderr}');
    }

    final deadline = DateTime.now().add(startTimeout);
    Uri? uri;
    while (uri == null && DateTime.now().isBefore(deadline)) {
      uri = _markerIn(outputFile.readAsStringSync());
      if (uri == null) await Future<void>.delayed(_pollInterval);
    }
    final output = const LineSplitter().convert(outputFile.readAsStringSync());
    if (uri == null) {
      throw StateError(
        'the app did not announce its VM service within '
        '${startTimeout.inSeconds}s:\n${output.join('\n')}',
      );
    }

    final service = await vmServiceConnectUri(uri.toString());
    final vm = await service.getVM();
    final isolates = vm.isolates;
    final pid = vm.pid;
    if (isolates == null || isolates.isEmpty || pid == null) {
      await _kill(pid);
      await service.dispose();
      throw StateError(
        'the app announced its VM service but has no isolate or pid',
      );
    }
    return FixtureHost._(pid, service, isolates.first.id!, uri, output);
  }

  static const _pollInterval = Duration(milliseconds: 100);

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
    await _kill(_appPid);
  }

  /// The single `.app` bundle the build left, found rather than named so a
  /// renamed fixture app still launches.
  static Directory _bundleIn(String project) {
    final products = Directory(
      '$project/build/macos/Build/Products/Debug',
    );
    final apps = [
      if (products.existsSync())
        for (final entity in products.listSync())
          if (entity is Directory && entity.path.endsWith('.app')) entity,
    ];
    if (apps.length != 1) {
      throw StateError(
        'expected one .app in ${products.path}, found ${apps.length}',
      );
    }
    return apps.single.absolute;
  }

  /// The VM service address from the first marker line in [text], or null if
  /// it has not been printed yet.
  static Uri? _markerIn(String text) {
    const marker = '$vmServiceMarker ';
    for (final line in const LineSplitter().convert(text)) {
      final start = line.indexOf(marker);
      if (start < 0) continue;
      final uri = Uri.tryParse(line.substring(start + marker.length).trim());
      if (uri != null) return uri;
    }
    return null;
  }

  /// Ends the detached app by pid, if there is one.
  static Future<void> _kill(int? pid) async {
    if (pid == null) return;
    await Process.run('kill', ['$pid']);
  }
}
