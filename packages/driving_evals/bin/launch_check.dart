import 'package:driving_evals/src/fixture_host.dart';
import 'package:fixture_protocol/fixture_protocol.dart';

/// Builds and runs each fixture entry point, then proves the oracle answers:
/// every screen can be shown and reports itself back with its state reset.
/// No tool under evaluation is touched — this verifies the fixture and the
/// oracle alone, the ground every later layer stands on.
///
/// Run from packages/driving_evals:
///   dart run bin/launch_check.dart [name]
/// With a name (flutter_driving, marionette, mcp_toolkit, flutter_driver) it
/// checks that one entry point; with none, all four.
Future<void> main(List<String> args) async {
  const entryPoints = {
    'flutter_driving': 'lib/main_flutter_driving.dart',
    'marionette': 'lib/main_marionette.dart',
    'mcp_toolkit': 'lib/main_mcp_toolkit.dart',
    'flutter_driver': 'lib/main_flutter_driver.dart',
  };
  // Run from packages/driving_evals; the fixture is its sibling.
  const project = '../fixture_app';

  final wanted = args.isEmpty ? entryPoints.keys : args;
  final results = <String, String>{};

  for (final name in wanted) {
    final target = entryPoints[name];
    if (target == null) {
      results[name] = 'unknown entry point';
      continue;
    }
    print('── $name ($target) ──');
    FixtureHost? host;
    try {
      host = await FixtureHost.launch(project: project, target: target);
      print('  launched, oracle at ${host.vmServiceUri}');
      final failures = <String>[];
      for (final screen in FixtureScreen.values) {
        final shown = await host.show(screen);
        final reported = await host.state();
        final ok =
            shown.screen == screen &&
            reported.screen == screen &&
            reported.searchTaps == 0 &&
            reported.selectedItem == null;
        print('  show ${screen.name}: ${ok ? 'ok' : 'WRONG ($reported)'}');
        if (!ok) failures.add(screen.name);
      }
      results[name] = failures.isEmpty
          ? 'ok (${FixtureScreen.values.length} screens)'
          : 'oracle wrong on ${failures.join(', ')}';
    } on Object catch (e) {
      results[name] = 'FAILED: $e';
      print('  $e');
    } finally {
      await host?.close();
    }
  }

  print('\n=== summary ===');
  for (final entry in results.entries) {
    print('${entry.key.padRight(18)} ${entry.value}');
  }
}
