import 'dart:async';
import 'dart:convert';
import 'dart:developer';

import 'package:fixture_protocol/fixture_protocol.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

/// The fixture's state, which the screens change and the oracle reports.
final fixtureState = ValueNotifier(
  const FixtureState(screen: FixtureScreen.controls),
);

/// Registers the oracle and prints the VM service address. Each entry point
/// calls it once its tool is set up, before running [FixtureApp].
void startOracle() {
  registerExtension(showMethod, (_, parameters) async {
    final screen = FixtureScreen.values
        .where((s) => s.name == parameters[screenParameter])
        .firstOrNull;
    if (screen == null) {
      return ServiceExtensionResponse.error(
        ServiceExtensionResponse.invalidParams,
        'no screen named ${parameters[screenParameter]}',
      );
    }
    fixtureState.value = FixtureState(screen: screen);
    // Let the new screen be built and laid out before anyone looks.
    await WidgetsBinding.instance.endOfFrame;
    await WidgetsBinding.instance.endOfFrame;
    return ServiceExtensionResponse.result(
      jsonEncode(fixtureState.value.toJson()),
    );
  });
  registerExtension(
    stateMethod,
    (_, _) async => ServiceExtensionResponse.result(
      jsonEncode(fixtureState.value.toJson()),
    ),
  );
  unawaited(_announceVmService());
}

Future<void> _announceVmService() async {
  for (var attempt = 0; attempt < 100; attempt++) {
    if ((await Service.getInfo()).serverWebSocketUri case final Uri uri) {
      debugPrintSynchronously('$vmServiceMarker $uri');
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

void _update(FixtureState Function(FixtureState) change) =>
    fixtureState.value = change(fixtureState.value);

class FixtureApp extends StatelessWidget {
  const FixtureApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    home: ValueListenableBuilder(
      valueListenable: fixtureState,
      builder: (context, state, _) => switch (state.screen) {
        FixtureScreen.controls => _Controls(state),
        FixtureScreen.longList => _LongList(state),
        FixtureScreen.painted => const _Painted(),
        FixtureScreen.menu => _Menu(state),
      },
    ),
  );
}

class _Controls extends StatelessWidget {
  const _Controls(this.state);

  final FixtureState state;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Controls'),
      actions: [
        IconButton(
          tooltip: 'Search',
          icon: const Icon(Icons.search),
          onPressed: () =>
              _update((s) => s.copyWith(searchTaps: s.searchTaps + 1)),
        ),
      ],
    ),
    body: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 12,
        children: [
          Text('Search taps: ${state.searchTaps}'),
          Text('Saved drafts: ${state.savedDrafts}'),
          Row(
            spacing: 16,
            children: [
              // A design-system button: a gesture detector around text, with
              // no button semantics.
              GestureDetector(
                onTap: () =>
                    _update((s) => s.copyWith(savedDrafts: s.savedDrafts + 1)),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.indigo,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: const Text(
                    'Save draft',
                    style: TextStyle(color: Colors.white),
                  ),
                ),
              ),
              // An icon button drawn on a canvas: no text, no semantics,
              // findable only by its key.
              GestureDetector(
                key: const ValueKey('favourite'),
                onTap: () =>
                    _update((s) => s.copyWith(favourite: !s.favourite)),
                child: SizedBox.square(
                  dimension: 32,
                  child: CustomPaint(painter: _Star(filled: state.favourite)),
                ),
              ),
            ],
          ),
          SizedBox(
            width: 320,
            child: TextField(
              decoration: const InputDecoration(labelText: 'Email'),
              onChanged: (v) => _update((s) => s.copyWith(email: v)),
            ),
          ),
          SizedBox(
            width: 320,
            child: CheckboxListTile(
              title: const Text('Subscribe'),
              value: state.subscribed,
              onChanged: (v) =>
                  _update((s) => s.copyWith(subscribed: v ?? false)),
            ),
          ),
          SizedBox(
            width: 320,
            child: Semantics(
              label: 'Volume',
              child: Slider(
                value: state.volume,
                divisions: 10,
                onChanged: (v) => _update((s) => s.copyWith(volume: v)),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

class _Star extends CustomPainter {
  const _Star({required this.filled});

  final bool filled;

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path();
    final c = size.center(Offset.zero);
    final r = size.shortestSide / 2;
    for (var i = 0; i < 10; i++) {
      final radius = i.isEven ? r : r * 0.45;
      final angle = -1.5708 + i * 0.6283;
      final p = c + Offset.fromDirection(angle, radius);
      i == 0 ? path.moveTo(p.dx, p.dy) : path.lineTo(p.dx, p.dy);
    }
    path.close();
    canvas.drawPath(
      path,
      Paint()
        ..color = Colors.amber
        ..style = filled ? PaintingStyle.fill : PaintingStyle.stroke
        ..strokeWidth = 2,
    );
  }

  @override
  bool shouldRepaint(_Star oldDelegate) => oldDelegate.filled != filled;
}

class _LongList extends StatelessWidget {
  const _LongList(this.state);

  final FixtureState state;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Long list')),
    body: Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(8),
          child: Text('Selected: ${state.selectedItem ?? 'none'}'),
        ),
        Expanded(
          child: ListView.builder(
            itemCount: 200,
            itemExtent: 48,
            itemBuilder: (context, i) => ListTile(
              title: Text('Item $i'),
              selected: state.selectedItem == i,
              onTap: () => _update((s) => s.copyWith(selectedItem: i)),
            ),
          ),
        ),
      ],
    ),
  );
}

class _Painted extends StatelessWidget {
  const _Painted();

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Invoice')),
    body: const Padding(
      padding: EdgeInsets.all(16),
      child: SizedBox(
        key: ValueKey('total'),
        width: 240,
        height: 40,
        child: CustomPaint(painter: _PaintedTotal()),
      ),
    ),
  );
}

/// A total drawn straight onto a canvas, with no semantics node.
class _PaintedTotal extends CustomPainter {
  const _PaintedTotal();

  @override
  void paint(Canvas canvas, Size size) {
    final painter = TextPainter(
      text: const TextSpan(
        text: 'Total: 42.00',
        style: TextStyle(color: Colors.black, fontSize: 22),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    painter.paint(canvas, Offset.zero);
    painter.dispose();
  }

  @override
  bool shouldRepaint(_PaintedTotal oldDelegate) => false;
}

class _Menu extends StatelessWidget {
  const _Menu(this.state);

  final FixtureState state;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Menu'),
      actions: [
        PopupMenuButton<MenuChoice>(
          tooltip: 'More',
          onSelected: (c) => _update((s) => s.copyWith(menuChoice: c)),
          itemBuilder: (context) => [
            for (final c in MenuChoice.values)
              PopupMenuItem(value: c, child: Text(_menuLabel(c))),
          ],
        ),
      ],
    ),
    body: Padding(
      padding: const EdgeInsets.all(16),
      child: Text('Chosen: ${state.menuChoice?.name ?? 'nothing'}'),
    ),
  );

  static String _menuLabel(MenuChoice c) => switch (c) {
    MenuChoice.copy => 'Copy',
    MenuChoice.paste => 'Paste',
    MenuChoice.delete => 'Delete',
  };
}
