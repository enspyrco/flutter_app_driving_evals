import 'dart:convert';

import 'package:checked_json/checked_json.dart';
import 'package:fixture_protocol/fixture_protocol.dart';

/// A rectangle in the app's logical pixels, as every tool reports bounds.
final class Bounds {
  const Bounds(this.x, this.y, this.width, this.height);

  final double x;
  final double y;
  final double width;
  final double height;

  double get centerX => x + width / 2;
  double get centerY => y + height / 2;

  bool contains(double px, double py) =>
      px >= x && px <= x + width && py >= y && py <= y + height;
}

/// One element a tool said is on screen, normalised across the tools' very
/// different snapshot formats to the few things grading needs. Matching is by
/// position — every tool reports bounds, and the fixture's layout is fixed —
/// so a tool that omits a label (as mcp_toolkit does for the search button)
/// is not punished for the omission here; that is a separate axis.
final class ReportedNode {
  const ReportedNode({
    required this.bounds,
    this.role,
    this.label,
    this.key,
    this.visibleInViewport,
    this.actions = const [],
  });

  final Bounds bounds;
  final String? role;
  final String? label;
  final String? key;

  /// Whether the tool marked this node off-screen. Only mcp_toolkit reports
  /// it; the others simply omit off-screen nodes, so this stays null for them.
  final bool? visibleInViewport;
  final List<String> actions;
}

/// A thing that is really on [screen], with the rect its node's centre must
/// fall inside to count as reported. Rects are the fixture's fixed 800×600
/// layout, read from the app, never from a tool — this is the oracle's truth.
final class Target {
  const Target(this.id, this.rect);
  final String id;
  final Bounds rect;
}

/// What a faithful snapshot of the controls screen must surface, including
/// the two an agent finds hard: the design-system button with no button
/// semantics (saveDraft) and the canvas-painted star with no semantics at all
/// (favouriteStar).
const controlsTargets = <Target>[
  Target('search', Bounds(752, 4, 56, 48)),
  Target('saveDraft', Bounds(10, 130, 130, 52)),
  Target('favouriteStar', Bounds(136, 134, 44, 44)),
  Target('emailField', Bounds(14, 186, 324, 52)),
  Target('subscribe', Bounds(14, 246, 324, 52)),
  Target('volume', Bounds(14, 306, 324, 52)),
];

/// The targets for a screen the fidelity recall probe covers.
List<Target> targetsFor(FixtureScreen screen) => switch (screen) {
  FixtureScreen.controls => controlsTargets,
  FixtureScreen.longList ||
  FixtureScreen.painted ||
  FixtureScreen.menu => const [],
};

/// The invoice total the painted screen draws straight onto a canvas, with no
/// semantics node. A faithful snapshot of the painted screen cannot carry it:
/// only a screenshot has the pixels. Finding this string in a semantic snapshot
/// would mean the tool surfaced the number some other way; none do.
const paintedTotal = '42.00';

/// Whether a tool's semantic snapshot carries the painted total at all. The
/// text channel is blind to canvas-painted pixels, so this is false for every
/// tool — the semantics-vs-pixels split the painted screen exists to show.
bool semanticCarriesPaintedTotal(String snapshotText) =>
    snapshotText.contains(paintedTotal);

/// Width and height read from a PNG's IHDR chunk, or null if the bytes are not
/// a PNG. The 8-byte signature is followed by a length and `IHDR`, then width
/// and height as big-endian uint32s at byte offsets 16 and 20. Deterministic
/// proof the screenshot channel returned a real raster of known size — not that
/// a model could read it, which is a separate, model-graded axis.
({int width, int height})? pngSize(List<int> bytes) {
  const signature = [137, 80, 78, 71, 13, 10, 26, 10];
  if (bytes.length < 24) return null;
  for (var i = 0; i < signature.length; i++) {
    if (bytes[i] != signature[i]) return null;
  }
  int be32(int at) =>
      (bytes[at] << 24) |
      (bytes[at + 1] << 16) |
      (bytes[at + 2] << 8) |
      bytes[at + 3];
  return (width: be32(16), height: be32(20));
}

/// Which targets a snapshot surfaced: a target is hit when some node's centre
/// lies inside its rect. Recall, decoupled from whether a later task passed.
Map<String, bool> recall(List<Target> targets, List<ReportedNode> nodes) => {
  for (final t in targets)
    t.id: nodes.any((n) => t.rect.contains(n.bounds.centerX, n.bounds.centerY)),
};

/// An item row a longList snapshot reported, by its index and whether the tool
/// marked it on- or off-screen.
final class ReportedRow {
  const ReportedRow(this.index, this.visibleInViewport);
  final int index;

  /// null when the tool carries no visibility flag (it reports on-screen rows
  /// only, so a reported row is visible by omission of the flag).
  final bool? visibleInViewport;
}

final _itemLabel = RegExp(r'^Item (\d+)$');

/// The distinct item rows a longList snapshot reported, newest flag winning if
/// a tool reports a row more than once (marionette reports three nodes a row).
List<ReportedRow> reportedRows(List<ReportedNode> nodes) {
  final byIndex = <int, bool?>{};
  for (final n in nodes) {
    final match = _itemLabel.firstMatch(n.label ?? '');
    if (match == null) continue;
    final index = int.parse(match[1]!);
    byIndex[index] = n.visibleInViewport ?? byIndex[index];
  }
  final rows = [
    for (final e in byIndex.entries) ReportedRow(e.key, e.value),
  ]..sort((a, b) => a.index.compareTo(b.index));
  return rows;
}

/// The last list row at least partly on screen, from the fixture's fixed
/// layout: rows start at y=92 with a 48px extent, in a 600px-tall viewport.
const lastVisibleRow = 10;

// --- parsers: foreign snapshot text in, [ReportedNode]s out ------------------

final _fdRect = RegExp(r'\(([-\d.]+),([-\d.]+)\s+([-\d.]+)x([-\d.]+)\)');
final _fdLabel = RegExp(r'"([^"]*)"');
final _fdRef = RegExp(r'^s\d+\s*');
const _fdRoles = {
  'header',
  'button',
  'textField',
  'checkbox',
  'slider',
  'scrollable',
};

/// flutter_driving's `snapshot`: one node a line,
/// `s12 slider = "50%" [increase decrease] (152,308 48x48)`.
List<ReportedNode> parseFlutterDriving(String text) {
  final nodes = <ReportedNode>[];
  for (final raw in const LineSplitter().convert(text)) {
    final line = raw.trim();
    final rect = _fdRect.firstMatch(line);
    if (rect == null) continue;
    final afterRef = line.replaceFirst(_fdRef, '');
    final firstWord = afterRef.split(RegExp(r'\s')).first;
    nodes.add(
      ReportedNode(
        role: _fdRoles.contains(firstWord) ? firstWord : null,
        label: _fdLabel.firstMatch(line)?[1],
        bounds: Bounds(
          double.parse(rect[1]!),
          double.parse(rect[2]!),
          double.parse(rect[3]!),
          double.parse(rect[4]!),
        ),
      ),
    );
  }
  return nodes;
}

final _marType = RegExp(r'Type:\s*([^,]+)');
final _marText = RegExp(r'Text:\s*"([^"]*)"');
final _marLabel = RegExp(r'(?:^|,)\s*label:\s*"([^"]*)"');
final _marKey = RegExp(r'Key:\s*"([^"]*)"');
final _marBounds = RegExp(
  r'bounds:\s*\{"x":([-\d.]+),"y":([-\d.]+),"width":([-\d.]+),"height":([-\d.]+)\}',
);

/// marionette's `get_interactive_elements`: one element a line,
/// `Type: GestureDetector, Key: "favourite", bounds: {"x":142,...}`.
List<ReportedNode> parseMarionette(String text) {
  final nodes = <ReportedNode>[];
  for (final raw in const LineSplitter().convert(text)) {
    final line = raw.trim();
    final bounds = _marBounds.firstMatch(line);
    if (bounds == null) continue;
    nodes.add(
      ReportedNode(
        role: _marType.firstMatch(line)?[1]?.trim(),
        label: _marText.firstMatch(line)?[1] ?? _marLabel.firstMatch(line)?[1],
        key: _marKey.firstMatch(line)?[1],
        bounds: Bounds(
          double.parse(bounds[1]!),
          double.parse(bounds[2]!),
          double.parse(bounds[3]!),
          double.parse(bounds[4]!),
        ),
      ),
    );
  }
  return nodes;
}

/// mcp_toolkit's `fmt_semantic_snapshot`: a JSON object with a `nodes` array.
List<ReportedNode> parseMcpToolkit(String text) {
  final root = JsonObject.decode(text);
  return root.strictly((r) {
    final nodes = r.objects('nodes');
    for (final k in root.keys) {
      r.raw(k);
    }
    return [for (final node in nodes) _mcpNode(node)];
  });
}

ReportedNode _mcpNode(JsonObject node) => node.strictly((r) {
  final result = ReportedNode(
    role: r.stringOrNull('type'),
    label: r.stringOrNull('label'),
    visibleInViewport: r.booleanOrNull('visibleInViewport'),
    actions: r.stringsOrNull('actions') ?? const [],
    bounds: _mcpBounds(r.object('bounds')),
  );
  for (final k in node.keys) {
    r.raw(k);
  }
  return result;
});

Bounds _mcpBounds(JsonObject bounds) => bounds.strictly((r) {
  final result = Bounds(
    r.number('left').toDouble(),
    r.number('top').toDouble(),
    r.number('width').toDouble(),
    r.number('height').toDouble(),
  );
  for (final k in bounds.keys) {
    r.raw(k);
  }
  return result;
});
