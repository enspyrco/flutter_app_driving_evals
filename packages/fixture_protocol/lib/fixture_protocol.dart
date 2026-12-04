/// What the fixture app's oracle and the eval harness say to each other.
///
/// The oracle is a pair of VM service methods the fixture app registers for
/// the harness alone: `ext.fixture.show` puts a screen up with its state
/// reset, and `ext.fixture.state` reports the state. No tool under
/// evaluation is told about them, so a tool's own report of success never
/// counts as success.
library;

import 'package:checked_json/checked_json.dart';

/// The screens the fixture app can show, each built around something an
/// agent finds hard.
enum FixtureScreen {
  /// A tooltip-only icon button, a design-system button with no semantics,
  /// a painted icon button found only by key, a text field, a checkbox and
  /// a slider.
  controls,

  /// 200 rows, of which a dozen show and more are built off screen.
  longList,

  /// A total drawn by a CustomPaint, which semantics can't read.
  painted,

  /// A popup menu behind a tooltip-only button.
  menu,
}

/// A choice in the menu screen's popup.
enum MenuChoice { copy, paste, delete }

/// The VM service method that shows a screen, with its state reset.
const showMethod = 'ext.fixture.show';

/// The VM service method that reports the state.
const stateMethod = 'ext.fixture.state';

/// The parameter [showMethod] reads the screen's name from.
const screenParameter = 'screen';

/// The line the fixture app prints its VM service address after.
const vmServiceMarker = 'fixture-vm-service:';

/// Everything an agent could have changed, as the app itself records it.
final class FixtureState {
  const FixtureState({
    required this.screen,
    this.searchTaps = 0,
    this.savedDrafts = 0,
    this.favourite = false,
    this.email = '',
    this.subscribed = false,
    this.volume = 0.5,
    this.selectedItem,
    this.menuChoice,
  });

  final FixtureScreen screen;
  final int searchTaps;
  final int savedDrafts;
  final bool favourite;
  final String email;
  final bool subscribed;
  final double volume;
  final int? selectedItem;
  final MenuChoice? menuChoice;

  FixtureState copyWith({
    int? searchTaps,
    int? savedDrafts,
    bool? favourite,
    String? email,
    bool? subscribed,
    double? volume,
    int? selectedItem,
    MenuChoice? menuChoice,
  }) => FixtureState(
    screen: screen,
    searchTaps: searchTaps ?? this.searchTaps,
    savedDrafts: savedDrafts ?? this.savedDrafts,
    favourite: favourite ?? this.favourite,
    email: email ?? this.email,
    subscribed: subscribed ?? this.subscribed,
    volume: volume ?? this.volume,
    selectedItem: selectedItem ?? this.selectedItem,
    menuChoice: menuChoice ?? this.menuChoice,
  );

  factory FixtureState.fromJson(JsonObject json) => json.strictly(
    (r) => FixtureState(
      screen: r.oneOf('screen', FixtureScreen.values, (s) => s.name),
      searchTaps: r.integer('searchTaps'),
      savedDrafts: r.integer('savedDrafts'),
      favourite: r.boolean('favourite'),
      email: r.string('email'),
      subscribed: r.boolean('subscribed'),
      volume: r.number('volume').toDouble(),
      selectedItem: r.integerOrNull('selectedItem'),
      menuChoice: r.has('menuChoice')
          ? r.oneOf('menuChoice', MenuChoice.values, (c) => c.name)
          : null,
    ),
  );

  JsonObject toJson() => JsonObject.of({
    'screen': screen.name,
    'searchTaps': searchTaps,
    'savedDrafts': savedDrafts,
    'favourite': favourite,
    'email': email,
    'subscribed': subscribed,
    'volume': volume,
    'selectedItem': ?selectedItem,
    'menuChoice': ?menuChoice?.name,
  });
}
