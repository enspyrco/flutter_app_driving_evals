import 'package:fixture_app/fixture.dart';
import 'package:marionette_flutter/marionette_flutter.dart';
import 'package:marionette_material/marionette_material.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  MarionetteBinding.ensureInitialized(
    const MarionetteConfiguration().withMaterialUi(),
  );
  startOracle();
  runApp(const FixtureApp());
}
