import 'package:fixture_app/fixture.dart';
import 'package:flutter_driver/driver_extension.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  enableFlutterDriverExtension(enableTextEntryEmulation: false);
  startOracle();
  runApp(const FixtureApp());
}
