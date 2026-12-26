import 'dart:math';
import 'dart:typed_data';

/// Baseline JFIF, 4:4:4 for legible coloured text. The quantizer is scaled to
/// quality 80. Fixed canonical Huffman codes avoid a second pass over the image.
Uint8List encodeStudyImage((Uint8List, int, int) input) {
  final (rgba, width, height) = input;
  final out = BytesBuilder();
  void byte(int n) => out.addByte(n & 255);
  void word(int n) {
    byte(n >> 8);
    byte(n);
  }

  void segment(int marker, List<int> body) {
    word(0xff00 | marker);
    word(body.length + 2);
    out.add(body);
  }

  const zigzag = [
    0,
    1,
    8,
    16,
    9,
    2,
    3,
    10,
    17,
    24,
    32,
    25,
    18,
    11,
    4,
    5,
    12,
    19,
    26,
    33,
    40,
    48,
    41,
    34,
    27,
    20,
    13,
    6,
    7,
    14,
    21,
    28,
    35,
    42,
    49,
    56,
    57,
    50,
    43,
    36,
    29,
    22,
    15,
    23,
    30,
    37,
    44,
    51,
    58,
    59,
    52,
    45,
    38,
    31,
    39,
    46,
    53,
    60,
    61,
    54,
    47,
    55,
    62,
    63
  ];
  const base = [
    16,
    11,
    10,
    16,
    24,
    40,
    51,
    61,
    12,
    12,
    14,
    19,
    26,
    58,
    60,
    55,
    14,
    13,
    16,
    24,
    40,
    57,
    69,
    56,
    14,
    17,
    22,
    29,
    51,
    87,
    80,
    62,
    18,
    22,
    37,
    58,
    68,
    109,
    103,
    77,
    24,
    35,
    55,
    64,
    81,
    104,
    113,
    92,
    49,
    64,
    78,
    87,
    103,
    121,
    120,
    101,
    72,
    92,
    95,
    98,
    112,
    100,
    103,
    99
  ];
  final quant = [for (final q in base) (q * .4).round()];
  word(0xffd8);
  segment(0xe0, [74, 70, 73, 70, 0, 1, 1, 0, 0, 1, 0, 1, 0, 0]);
  segment(0xdb, [0, for (final i in zigzag) quant[i]]);
  segment(0xc0, [
    8,
    height >> 8,
    height & 255,
    width >> 8,
    width & 255,
    3,
    1,
    17,
    0,
    2,
    17,
    0,
    3,
    17,
    0
  ]);
  segment(0xc4, [
    0,
    for (int n = 1; n <= 16; n++) n == 4 ? 12 : 0,
    for (int i = 0; i < 12; i++) i,
    16,
    for (int n = 1; n <= 16; n++) n == 8 ? 162 : 0,
    0,
    240,
    for (int run = 0; run < 16; run++)
      for (int size = 1; size <= 10; size++) run * 16 + size
  ]);
  segment(0xda, [3, 1, 0, 2, 0, 3, 0, 0, 63, 0]);
  int bits = 0, used = 0;
  void put(int value, int length) {
    bits = (bits << length) | (value & ((1 << length) - 1));
    used += length;
    while (used >= 8) {
      used -= 8;
      final b = (bits >> used) & 255;
      byte(b);
      if (b == 255) byte(0);
    }
    bits &= (1 << used) - 1;
  }

  final basis = Float64List.fromList([
    for (int k = 0; k < 8; k++)
      for (int x = 0; x < 8; x++)
        (k == 0 ? sqrt(.125) : .5) * cos((2 * x + 1) * k * pi / 16)
  ]);
  final blocks = List.generate(3, (_) => Float64List(64));
  final temp = Float64List(64), coeff = Int32List(64), previous = Int32List(3);
  for (int top = 0; top < height; top += 8) {
    for (int left = 0; left < width; left += 8) {
      for (int i = 0; i < 64; i++) {
        final offset = 4 *
            (min<int>(height - 1, top + (i >> 3)) * width +
                min<int>(width - 1, left + (i & 7)));
        // rawRgba is premultiplied, so flatten transparent backgrounds onto white.
        final white = 255 - rgba[offset + 3];
        final r = rgba[offset] + white,
            g = rgba[offset + 1] + white,
            b = rgba[offset + 2] + white;
        blocks[0][i] = .299 * r + .587 * g + .114 * b - 128;
        blocks[1][i] = -.168736 * r - .331264 * g + .5 * b;
        blocks[2][i] = .5 * r - .418688 * g - .081312 * b;
      }
      for (int channel = 0; channel < 3; channel++) {
        final pixels = blocks[channel];
        for (int y = 0; y < 8; y++) {
          for (int u = 0; u < 8; u++) {
            double value = 0;
            for (int x = 0; x < 8; x++) {
              value += pixels[8 * y + x] * basis[8 * u + x];
            }
            temp[8 * y + u] = value;
          }
        }
        for (int v = 0; v < 8; v++) {
          for (int u = 0; u < 8; u++) {
            double value = 0;
            for (int y = 0; y < 8; y++) {
              value += temp[8 * y + u] * basis[8 * v + y];
            }
            final i = 8 * v + u;
            coeff[i] = (value / quant[i]).round();
          }
        }
        final dc = coeff[0] - previous[channel];
        previous[channel] = coeff[0];
        final size = dc.abs().bitLength;
        put(size, 4);
        put(dc < 0 ? dc - 1 : dc, size);
        int run = 0;
        for (int k = 1; k < 64; k++) {
          final ac = coeff[zigzag[k]];
          if (ac == 0) {
            run++;
            continue;
          }
          while (run >= 16) {
            put(1, 8);
            run -= 16;
          }
          final length = ac.abs().bitLength;
          put(1 + run * 10 + length, 8);
          put(ac < 0 ? ac - 1 : ac, length);
          run = 0;
        }
        if (run > 0) put(0, 8);
      }
    }
  }
  if (used > 0) put(255, 8 - used);
  word(0xffd9);
  return out.takeBytes();
}
