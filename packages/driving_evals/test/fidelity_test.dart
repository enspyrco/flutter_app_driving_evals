import 'dart:typed_data';

import 'package:driving_evals/src/fidelity.dart';
import 'package:test/test.dart';

/// Bytes that start like a PNG: the 8-byte signature, a 13-byte IHDR length,
/// `IHDR`, then [width] and [height] as big-endian uint32s. pngSize only reads
/// up to byte 24, so the rest of a real chunk is not needed.
Uint8List pngHeader(int width, int height) {
  final b = BytesBuilder();
  b.add(const [137, 80, 78, 71, 13, 10, 26, 10]);
  b.add(const [0, 0, 0, 13]);
  b.add('IHDR'.codeUnits);
  void be32(int v) =>
      b.add([(v >> 24) & 0xff, (v >> 16) & 0xff, (v >> 8) & 0xff, v & 0xff]);
  be32(width);
  be32(height);
  return b.toBytes();
}

void main() {
  group('pngSize', () {
    test('reads width and height from a PNG header', () {
      expect(pngSize(pngHeader(800, 600)), (width: 800, height: 600));
      expect(pngSize(pngHeader(1600, 1200)), (width: 1600, height: 1200));
    });

    test('is null for bytes too short to hold an IHDR', () {
      expect(pngSize(const [137, 80, 78, 71]), isNull);
    });

    test('is null when the signature is wrong', () {
      final bytes = pngHeader(10, 10)..[0] = 0;
      expect(pngSize(bytes), isNull);
    });
  });

  group('semanticCarriesPaintedTotal', () {
    test('false for a snapshot that does not mention the painted total', () {
      expect(
        semanticCarriesPaintedTotal('header "Invoice" (0,0 800x56)'),
        isFalse,
      );
    });

    test('true only if the painted total string is present', () {
      expect(
        semanticCarriesPaintedTotal('text "Total: $paintedTotal"'),
        isTrue,
      );
    });
  });

  group('recall', () {
    test('a target is hit when a node centre falls inside its rect', () {
      final nodes = [
        const ReportedNode(bounds: Bounds(750, 2, 60, 50)), // in search
        const ReportedNode(bounds: Bounds(400, 400, 10, 10)), // nowhere
      ];
      final hits = recall(controlsTargets, nodes);
      expect(hits['search'], isTrue);
      expect(hits['saveDraft'], isFalse);
    });
  });

  group('reportedRows', () {
    test('collapses repeated rows and keeps the visibility flag', () {
      final nodes = [
        const ReportedNode(bounds: Bounds(0, 0, 10, 10), label: 'Item 3'),
        const ReportedNode(
          bounds: Bounds(0, 0, 10, 10),
          label: 'Item 3',
          visibleInViewport: false,
        ),
        const ReportedNode(bounds: Bounds(0, 0, 10, 10), label: 'not a row'),
      ];
      final rows = reportedRows(nodes);
      expect(rows.length, 1);
      expect(rows.single.index, 3);
      expect(rows.single.visibleInViewport, isFalse);
    });
  });
}
