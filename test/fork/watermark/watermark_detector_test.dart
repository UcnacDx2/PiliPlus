import 'dart:typed_data';

import 'package:PiliPlus/fork/watermark/bilibili_anchor_detector.dart';
import 'package:PiliPlus/fork/watermark/watermark_mode.dart';
import 'package:PiliPlus/fork/watermark/watermark_region.dart';
import 'package:PiliPlus/fork/watermark/watermark_detector.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('watermark mode migrates persisted indexes from the old enum', () {
    expect(WatermarkMode.fromStoredIndex(null), WatermarkMode.disabled);
    expect(WatermarkMode.fromStoredIndex(0), WatermarkMode.disabled);
    // Old "bilibili", "advanced" and "bilibiliAuto" all map to stroke.
    expect(WatermarkMode.fromStoredIndex(1), WatermarkMode.stroke);
    expect(WatermarkMode.fromStoredIndex(2), WatermarkMode.stroke);
    expect(WatermarkMode.fromStoredIndex(3), WatermarkMode.stroke);
    expect(WatermarkMode.fromStoredIndex(4), WatermarkMode.box);
    expect(
      WatermarkMode.selectableValues,
      [WatermarkMode.disabled, WatermarkMode.stroke, WatermarkMode.box],
    );
  });

  test('single first frame anchors a clear bilibili mark', () async {
    const width = 480;
    const height = 270;
    final pixels = Uint8List(width * height)..fillRange(0, width * height, 96);
    _drawLogo(pixels, width, 383, 8, 428, 26);
    _drawBilibiliTemplate(pixels, width, 435, 8);

    final region = await WatermarkDetector.detectBilibiliAnchor(
      WatermarkFrame(width: width, height: height, luma: pixels),
    );

    expect(region, isNotNull);
    expect(region!.left, closeTo(379 / width, 0.03));
    expect(region.top, lessThan(0.1));
    expect(region.right, greaterThan(0.95));
    expect(region.right - region.left, lessThan(0.28));
  });

  test('single first frame rejects ambiguous texture in every corner', () async {
    const width = 480;
    const height = 270;
    final pixels = Uint8List(width * height);
    for (var index = 0; index < pixels.length; index++) {
      pixels[index] = (index * 37 + (index ~/ width) * 17) & 255;
    }

    final region = await WatermarkDetector.detectBilibiliAnchor(
      WatermarkFrame(width: width, height: height, luma: pixels),
    );

    expect(region, isNull);
  });

  test('a mark-shaped block of coloured scene is not a watermark', () {
    // The edges line up with the word mark, but nothing under them is white:
    // a caption box or a game menu, not the mark.
    const width = 480;
    const height = 270;
    final pixels = Uint8List(width * height)..fillRange(0, width * height, 96);
    _drawLogo(pixels, width, 383, 8, 428, 26);
    _drawBilibiliTemplate(pixels, width, 435, 8);
    final whiteness = Uint8List(width * height)
      ..fillRange(0, width * height, 60);

    final anchor = BilibiliAnchorDetector.detectInFramesSync([
      WatermarkFrame(
        width: width,
        height: height,
        luma: pixels,
        whiteness: whiteness,
      ),
    ]);

    expect(anchor, isNull);
  });

  test('the same layout with white ink is still a watermark', () {
    const width = 480;
    const height = 270;
    final pixels = Uint8List(width * height)..fillRange(0, width * height, 96);
    _drawLogo(pixels, width, 383, 8, 428, 26);
    _drawBilibiliTemplate(pixels, width, 435, 8);
    final whiteness = Uint8List(width * height)..fillRange(0, width * height, 30);
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        if (pixels[y * width + x] != 96) whiteness[y * width + x] = 230;
      }
    }

    final anchor = BilibiliAnchorDetector.detectInFramesSync([
      WatermarkFrame(
        width: width,
        height: height,
        luma: pixels,
        whiteness: whiteness,
      ),
    ]);

    expect(anchor, isNotNull);
    expect(anchor!.corner, WatermarkCorner.topRight);
  });

  test('a coloured patch left of the nickname does not extend the region', () {
    // BV1pU1XznENc: the nickname sits on a dense leaf background whose edges
    // are as strong as a glyph's, so the leftward scan never found a gap and
    // ran to the width limit, smearing a third of the band for nothing.
    const width = 480;
    const height = 270;
    final pixels = Uint8List(width * height)..fillRange(0, width * height, 96);
    _drawLogo(pixels, width, 383, 8, 428, 26);
    _drawBilibiliTemplate(pixels, width, 435, 8);
    final whiteness = Uint8List(width * height)..fillRange(0, width * height, 30);
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        if (pixels[y * width + x] != 96) whiteness[y * width + x] = 230;
      }
    }

    BilibiliAnchor? detect(int patchWhiteness) {
      final luma = Uint8List.fromList(pixels);
      final ink = Uint8List.fromList(whiteness);
      // A saturated colour patch — foliage, a door frame — with luma edges as
      // strong as the nickname's, just left of it.
      for (var y = 8; y < 26; y++) {
        for (var x = 300; x < 370; x++) {
          final on = ((x - 300) ~/ 5 + (y - 8) ~/ 6).isEven;
          luma[y * width + x] = on ? 18 : 224;
          ink[y * width + x] = patchWhiteness;
        }
      }
      return BilibiliAnchorDetector.detectInFramesSync([
        WatermarkFrame(
          width: width,
          height: height,
          luma: luma,
          whiteness: ink,
        ),
      ]);
    }

    final coloured = detect(40);
    expect(coloured, isNotNull);
    expect(coloured!.corner, WatermarkCorner.topRight);
    // The nickname starts at 383; the patch at 300 must stay outside.
    expect(coloured.region.left, greaterThan(370 / width));

    // The same patch drawn in white ink is text as far as the scan can tell,
    // so the region does reach it.
    final white = detect(230);
    expect(white, isNotNull);
    expect(white!.region.left, lessThan(300 / width));
  });

  test('independent detectors merge substantially overlapping regions', () {    final regions = WatermarkDetector.mergeRegions(const [
      WatermarkRegion(
        left: 0.01,
        top: 0.01,
        right: 0.45,
        bottom: 0.12,
        confidence: 0.9,
      ),
      WatermarkRegion(
        left: 0.03,
        top: 0.02,
        right: 0.2,
        bottom: 0.1,
        confidence: 0.8,
      ),
      WatermarkRegion(
        left: 0.75,
        top: 0.02,
        right: 0.95,
        bottom: 0.1,
        confidence: 0.7,
      ),
    ]);

    expect(regions, hasLength(2));
    expect(regions.any((region) => region.left == 0.01), isTrue);
    expect(regions.any((region) => region.left == 0.75), isTrue);
  });








}

const _bilibiliTemplate = [
  '.###...............###...............',
  '#####........##...#####........##....',
  '#####.......####.######.......####...',
  '#####.......####..#####......#####...',
  '#####.....######.######.....######.#.',
  '#####....###########.##....#########.',
  '.####....##############....##########',
  '.####....##############....###.######',
  '.####.....####.#.#.####....##########',
  '.#######..###############..######.###',
  '.##.#########.###################.###',
  '.######################.########.####',
  '.###############################.####',
  '.################.#############.#####',
  '.###.################################',
  '..##########################.########',
  '..#######...#....#..#######...#...##.',
  '...###...............##..............',
];

void _drawBilibiliTemplate(
  Uint8List pixels,
  int stride,
  int left,
  int top,
) {
  for (var y = 0; y < _bilibiliTemplate.length; y++) {
    for (var x = 0; x < _bilibiliTemplate[y].length; x++) {
      if (_bilibiliTemplate[y].codeUnitAt(x) == 35) {
        pixels[(top + y) * stride + left + x] = (x * 37 + y * 17) & 255;
      }
    }
  }
}

void _drawLogo(
  Uint8List pixels,
  int stride,
  int left,
  int top,
  int right,
  int bottom,
) {
  for (var x = left; x < right; x += 8) {
    for (var y = top; y < bottom; y++) {
      for (var xx = x; xx < x + 4 && xx < right; xx++) {
        pixels[y * stride + xx] = 230;
      }
    }
  }
  for (var y = top + 5; y < bottom; y += 8) {
    for (var yy = y; yy < y + 3 && yy < bottom; yy++) {
      for (var x = left; x < right; x++) {
        pixels[yy * stride + x] = 230;
      }
    }
  }
}
