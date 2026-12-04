import 'package:fixture_app/fixture.dart';
import 'package:flutter_driving_extension/flutter_driving_extension.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  enableFlutterDriving(announceVmService: false);
  startOracle();
  runApp(const FixtureApp());
}
