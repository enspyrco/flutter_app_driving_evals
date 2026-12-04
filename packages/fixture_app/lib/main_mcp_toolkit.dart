import 'package:fixture_app/fixture.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mcp_toolkit/mcp_toolkit.dart';

Future<void> main() async {
  final binding = MCPToolkitBinding.instance;
  await binding.bootstrapFlutter(
    runApp: () {
      startOracle();
      runApp(const FixtureApp());
    },
  );
}
