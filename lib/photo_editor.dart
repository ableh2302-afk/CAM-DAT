import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'editor_common.dart';
import 'video_editor.dart' show CropBox;

// ───────────────────────── Matriks warna (4x5) ─────────────────────────

List<double> _ident() => [1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0];

/// Hasil = a dikalikan b (b diterapkan lebih dulu, lalu a).
List<double> _mul(List<double> a, List<double> b) {
  final r = List<double>.filled(20, 0);
  for (var i = 0; i < 4; i++) {
    for (var j = 0; j < 5; j++) {
      var v = 0.0;
      for (var k = 0; k < 4; k++) {
        v += a[i * 5 + k] * b[k * 5 + j];
      }
      if (j == 4) v += a[i * 5 + 4];
      r[i * 5 + j] = v;
    }
  }
  return r;
}

List<double> _lerpM(List<double> a, List<double> b, double t) => [for (var i = 0; i < 20; i++) a[i] + (b[i] - a[i]) * t];
List<double> _scaleM(double r, double g, double b) => [r, 0, 0, 0, 0, 0, g, 0, 0, 0, 0, 0, b, 0, 0, 0, 0, 0, 1, 0];
List<double> _offsetM(double o) => [1, 0, 0, 0, o, 0, 1, 0, 0, o, 0, 0, 1, 0, o, 0, 0, 0, 1, 0];
List<double> _contrastM(double k) => [k, 0, 0, 0, 128 * (1 - k), 0, k, 0, 0, 128 * (1 - k), 0, 0, k, 0, 128 * (1 - k), 0, 0, 0, 1, 0];

List<double> _satM(double s) {
  const lr = .2126, lg = .7152, lb = .0722;
  final a = lr * (1 - s), b = lg * (1 - s), c = lb * (1 - s);
  return [a + s, b, c, 0, 0, a, b + s, c, 0, 0, a, b, c + s, 0, 0, 0, 0, 0, 1, 0];
}

bool _isIdentity(List<double> m) {
  final id = _ident();
  for (var i = 0; i < 20; i++) {
    if ((m[i] - id[i]).abs() > 0.002) return false;
  }
  return true;
}

class _PFilter {
  final String id;
  final String label;
  final List<double> matrix;
  _PFilter(this.id, this.label, this.matrix);
}

final List<_PFilter> _pFilters = [
  _PFilter('normal', 'Normal', _ident()),
  _PFilter('vivid', 'Cerah', _mul(_contrastM(1.1), _satM(1.35))),
  _PFilter('warm', 'Hangat', _scaleM(1.1, 1.0, .88)),
  _PFilter('cool', 'Dingin', _scaleM(.9, 1.0, 1.12)),
  _PFilter('mono', 'Mono', _satM(0)),
  _PFilter('noir', 'Noir', _mul(_offsetM(-12), _mul(_contrastM(1.35), _satM(0)))),
  _PFilter('sepia', 'Sepia', [.393, .769, .189, 0, 0, .349, .686, .168, 0, 0, .272, .534, .131, 0, 0, 0, 0, 0, 1, 0]),
  _PFilter('vintage', 'Vintage', _mul(_offsetM(12), _mul(_scaleM(1.05, 1.0, .85), _satM(.7)))),
  _PFilter('fade', 'Pudar', _mul(_offsetM(22), _mul(_contrastM(.85), _satM(.85)))),
  _PFilter('dokumen', 'Dokumen', _mul(_offsetM(25), _mul(_contrastM(1.7), _satM(0)))),
  _PFilter('dramatis', 'Dramatis', _mul(_offsetM(-8), _mul(_contrastM(1.3), _satM(.8)))),
  _PFilter('negatif', 'Negatif', [-1, 0, 0, 0, 255, 0, -1, 0, 0, 255, 0, 0, -1, 0, 255, 0, 0, 0, 1, 0]),
];

List<double> _filterMatrix(String id) => _pFilters.firstWhere((f) => f.id == id, orElse: () => _pFilters.first).matrix;

// ───────────────────────── Model edit ─────────────────────────

class _Mark {
  _Mark({required this.type, required this.pts, required this.color, required this.width, this.number = 0});
  String type; // pen, marker, line, arrow, rect, ellipse, number
  List<Offset> pts;
  Color color;
  double width; // relatif terhadap sisi terpendek
  int number;
  _Mark copy() => _Mark(type: type, pts: List.of(pts), color: color, width: width, number: number);
}

class _Region {
  _Region(this.rect, this.type);
  Rect rect; // relatif 0..1 terhadap hasil akhir
  int type; // 0 = blur, 1 = mosaik
  _Region copy() => _Region(rect, type);
}

class _BgMask {
  _BgMask(this.w, this.h, this.alpha, this.img, this.feather);
  final int w;
  final int h;
  final Uint8List alpha; // 0..255 (255 = pertahankan)
  final ui.Image img; // versi sudah dihaluskan, siap digambar
  final int feather;
}

Uint8List _boxBlur(Uint8List src, int w, int h, int r) {
  final tmp = Uint8List(w * h);
  final out = Uint8List(w * h);
  final win = 2 * r + 1;
  for (var y = 0; y < h; y++) {
    var sum = 0;
    for (var x = -r; x <= r; x++) {
      sum += src[y * w + x.clamp(0, w - 1)];
    }
    for (var x = 0; x < w; x++) {
      tmp[y * w + x] = sum ~/ win;
      sum += src[y * w + (x + r + 1).clamp(0, w - 1)] - src[y * w + (x - r).clamp(0, w - 1)];
    }
  }
  for (var x = 0; x < w; x++) {
    var sum = 0;
    for (var y = -r; y <= r; y++) {
      sum += tmp[y.clamp(0, h - 1) * w + x];
    }
    for (var y = 0; y < h; y++) {
      out[y * w + x] = sum ~/ win;
      sum += tmp[(y + r + 1).clamp(0, h - 1) * w + x] - tmp[(y - r).clamp(0, h - 1) * w + x];
    }
  }
  return out;
}

Uint8List _maskRgbaJob(Map<String, dynamic> a) {
  final alpha = a['alpha'] as Uint8List;
  final w = a['w'] as int;
  final h = a['h'] as int;
  final r = a['r'] as int;
  var m = alpha;
  if (r > 0) {
    m = _boxBlur(m, w, h, r);
    m = _boxBlur(m, w, h, r);
  }
  final rgba = Uint8List(w * h * 4);
  for (var i = 0; i < w * h; i++) {
    rgba[i * 4] = 255;
    rgba[i * 4 + 1] = 255;
    rgba[i * 4 + 2] = 255;
    rgba[i * 4 + 3] = m[i];
  }
  return rgba;
}

Future<ui.Image> _rgbaToImage(Uint8List rgba, int w, int h) {
  final c = Completer<ui.Image>();
  ui.decodeImageFromPixels(rgba, w, h, ui.PixelFormat.rgba8888, c.complete);
  return c.future;
}

Future<_BgMask> _buildBgMask(Uint8List alpha, int w, int h, int feather) async {
  final rgba = await compute(_maskRgbaJob, <String, dynamic>{'alpha': alpha, 'w': w, 'h': h, 'r': feather});
  return _BgMask(w, h, alpha, await _rgbaToImage(rgba, w, h), feather);
}

Future<ui.Image> _selectionOverlay(Uint8List sel, int w, int h) {
  final rgba = Uint8List(w * h * 4);
  for (var i = 0; i < w * h; i++) {
    if (sel[i] > 127) {
      rgba[i * 4] = 255;
      rgba[i * 4 + 1] = 40;
      rgba[i * 4 + 2] = 60;
      rgba[i * 4 + 3] = 120;
    }
  }
  return _rgbaToImage(rgba, w, h);
}

Uint8List _resampleMask(Uint8List m, int mw, int mh, int w, int h) {
  if (mw == w && mh == h) return Uint8List.fromList(m);
  final out = Uint8List(w * h);
  for (var y = 0; y < h; y++) {
    final sy = math.min(mh - 1, y * mh ~/ h);
    for (var x = 0; x < w; x++) {
      out[y * w + x] = m[sy * mw + math.min(mw - 1, x * mw ~/ w)];
    }
  }
  return out;
}

void _stamp(Uint8List m, int w, int h, double cx, double cy, double r, int value) {
  final x0 = math.max(0, (cx - r).floor());
  final x1 = math.min(w - 1, (cx + r).ceil());
  final y0 = math.max(0, (cy - r).floor());
  final y1 = math.min(h - 1, (cy + r).ceil());
  final r2 = r * r;
  for (var y = y0; y <= y1; y++) {
    for (var x = x0; x <= x1; x++) {
      final dx = x - cx;
      final dy = y - cy;
      if (dx * dx + dy * dy <= r2) m[y * w + x] = value;
    }
  }
}

class _Edit {
  int quarter = 0;
  bool flipX = false;
  bool flipY = false;
  double angle = 0;
  Rect crop = const Rect.fromLTRB(0, 0, 1, 1);
  String filter = 'normal';
  double fStrength = 1;
  Map<String, double> adj = {};
  int version = 0; // versi gambar dasar (bertambah setiap hapus objek)
  _BgMask? lmask; // mask penyesuaian lokal
  Map<String, double> local = {}; // efek yang hanya berlaku pada area mask
  _BgMask? bg; // mask latar (null = latar asli)
  Color? bgColor; // null + bg != null = transparan
  List<_Mark> marks = [];
  List<_Region> regions = [];
  List<OverlayItem> items = [];

  double a(String k) => adj[k] ?? 0;
  double av(String k, double d) => adj[k] ?? d;

  _Edit copy() {
    final e = _Edit()
      ..quarter = quarter
      ..flipX = flipX
      ..flipY = flipY
      ..angle = angle
      ..crop = crop
      ..filter = filter
      ..fStrength = fStrength
      ..adj = Map.of(adj)
      ..version = version
      ..bg = bg
      ..lmask = lmask
      ..local = Map.of(local)
      ..bgColor = bgColor
      ..marks = [for (final m in marks) m.copy()]
      ..regions = [for (final r in regions) r.copy()]
      ..items = [for (final i in items) i.copy()];
    return e;
  }

  List<double> _adjustMatrix() {
    var m = _ident();
    final ex = a('exposure');
    if (ex != 0) {
      final k = math.pow(2, ex).toDouble();
      m = _mul(_scaleM(k, k, k), m);
    }
    if (a('brightness') != 0) m = _mul(_offsetM(a('brightness') * 80), m);
    if (a('contrast') != 0) m = _mul(_contrastM(1 + a('contrast') * .8), m);
    if (a('saturation') != 0) m = _mul(_satM(1 + a('saturation')), m);
    final w = a('warmth');
    if (w != 0) m = _mul(_scaleM(1 + .18 * w, 1, 1 - .18 * w), m);
    final t = a('tint');
    if (t != 0) m = _mul(_scaleM(1 + .08 * t, 1 - .12 * t, 1 + .08 * t), m);
    final f = a('fade');
    if (f != 0) m = _mul(_offsetM(30 * f), _mul(_contrastM(1 - .2 * f), m));
    return m;
  }

  bool get hasLocalEffect => local.entries.any((e) => e.key != 'intensity' && e.value != 0);

  List<double> localMatrix() => (_Edit()..adj = Map.of(local))._adjustMatrix();

  List<double>? colorMatrix() {
    var m = _lerpM(_ident(), _filterMatrix(filter), fStrength);
    m = _mul(_adjustMatrix(), m);
    return _isIdentity(m) ? null : m;
  }
}

// ───────────────────────── Render (preview & ekspor memakai fungsi yang sama) ─────────────────────────

void _drawBase(Canvas canvas, Size size, ui.Image src, ui.Image? lowres, _Edit e, Rect crop, Paint paint, {bool original = false, ui.Image? mask}) {
  final sw = src.width.toDouble();
  final sh = src.height.toDouble();
  final quarter = original ? 0 : e.quarter;
  final odd = quarter.isOdd;
  final rw = odd ? sh : sw;
  final rh = odd ? sw : sh;
  canvas.save();
  canvas.scale(size.width / (rw * crop.width), size.height / (rh * crop.height));
  canvas.translate(-crop.left * rw, -crop.top * rh);
  canvas.translate(rw / 2, rh / 2);
  if (!original) {
    final th = e.angle * math.pi / 180;
    canvas.rotate(th);
    final ta = th.abs();
    final s = math.cos(ta) + math.sin(ta) * math.max(rw / rh, rh / rw);
    canvas.scale(s, s);
    canvas.scale(e.flipX ? -1 : 1, e.flipY ? -1 : 1);
  }
  canvas.rotate(quarter * math.pi / 2);
  canvas.translate(-sw / 2, -sh / 2);
  if (mask != null) {
    // Hanya bagian foreground (mask) yang tampil; sisanya transparan / diganti warna latar.
    canvas.saveLayer(Rect.fromLTWH(0, 0, sw, sh), Paint());
  }
  if (lowres != null) {
    canvas.drawImageRect(lowres, Rect.fromLTWH(0, 0, lowres.width.toDouble(), lowres.height.toDouble()), Rect.fromLTWH(0, 0, sw, sh), paint);
  } else {
    canvas.drawImage(src, Offset.zero, paint);
  }
  if (mask != null) {
    canvas.drawImageRect(
      mask,
      Rect.fromLTWH(0, 0, mask.width.toDouble(), mask.height.toDouble()),
      Rect.fromLTWH(0, 0, sw, sh),
      Paint()
        ..blendMode = BlendMode.dstIn
        ..filterQuality = FilterQuality.medium,
    );
    canvas.restore();
  }
  canvas.restore();
}

void _paintMark(Canvas canvas, Size size, _Mark m) {
  final s = size.shortestSide;
  final w = math.max(1.5, m.width * s);
  final p = Paint()
    ..color = m.type == 'marker' ? m.color.withValues(alpha: .38) : m.color
    ..style = PaintingStyle.stroke
    ..strokeWidth = w
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round
    ..isAntiAlias = true;
  Offset pt(int i) => Offset(m.pts[i].dx * size.width, m.pts[i].dy * size.height);
  final last = m.pts.length - 1;
  switch (m.type) {
    case 'pen':
    case 'marker':
      final path = Path()..moveTo(pt(0).dx, pt(0).dy);
      for (var i = 1; i <= last; i++) {
        path.lineTo(pt(i).dx, pt(i).dy);
      }
      canvas.drawPath(path, p);
      break;
    case 'line':
      canvas.drawLine(pt(0), pt(last), p);
      break;
    case 'arrow':
      final a = pt(0);
      final b = pt(last);
      canvas.drawLine(a, b, p);
      final ang = math.atan2(b.dy - a.dy, b.dx - a.dx);
      final head = w * 4.5;
      for (final d in [-0.45, 0.45]) {
        canvas.drawLine(b, Offset(b.dx - head * math.cos(ang + d), b.dy - head * math.sin(ang + d)), p);
      }
      break;
    case 'rect':
      canvas.drawRect(Rect.fromPoints(pt(0), pt(last)), p);
      break;
    case 'ellipse':
      canvas.drawOval(Rect.fromPoints(pt(0), pt(last)), p);
      break;
    case 'number':
      final r = math.max(11.0, m.width * s * 3.2);
      final c = pt(0);
      canvas.drawCircle(c, r, Paint()..color = m.color);
      canvas.drawCircle(
        c,
        r,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = r * .12
          ..color = Colors.white,
      );
      final tp = TextPainter(
        text: TextSpan(text: '${m.number}', style: TextStyle(color: Colors.white, fontSize: r * 1.15, fontWeight: FontWeight.w800)),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, c - Offset(tp.width / 2, tp.height / 2));
      break;
  }
}

void _paintEdit(
  Canvas canvas,
  Size size,
  ui.Image src,
  ui.Image mosaic,
  _Edit e, {
  bool original = false,
  bool fullFrame = false,
  bool skipItems = false,
  bool rawView = false,
  bool rawLocal = false,
}) {
  const full = Rect.fromLTRB(0, 0, 1, 1);
  final geomRaw = original || rawView;
  final crop = (geomRaw || fullFrame) ? full : e.crop;
  final matrix = geomRaw ? null : e.colorMatrix();
  final bgMask = original ? null : e.bg?.img;
  final soft = (geomRaw || fullFrame) ? 0.0 : e.a('softEdge');
  final whole = Offset.zero & size;
  if (soft > 0) canvas.saveLayer(whole, Paint());
  if (!original && e.bg != null && e.bgColor != null) {
    canvas.drawRect(whole, Paint()..color = e.bgColor!);
  } else if (soft > 0 && e.bg == null) {
    canvas.drawRect(whole, Paint()..color = Colors.white); // tepi lembut memudar ke putih
  }
  Paint basePaint(FilterQuality q) {
    final p = Paint()
      ..filterQuality = q
      ..isAntiAlias = true;
    if (matrix != null) p.colorFilter = ColorFilter.matrix(matrix);
    return p;
  }

  final keep = e.a('bgKeep');
  if (!original && e.bg != null && keep > 0) {
    // opasitas: latar asli tetap terlihat sebagian di balik objek
    _drawBase(canvas, size, src, null, e, crop, basePaint(FilterQuality.high)..color = Color.fromRGBO(255, 255, 255, keep), original: geomRaw);
  }
  _drawBase(canvas, size, src, null, e, crop, basePaint(FilterQuality.high), original: geomRaw, mask: bgMask);
  final lm = e.lmask;
  if (lm != null && !original && (!geomRaw || rawLocal) && e.hasLocalEffect) {
    final blur = e.local['blur'] ?? 0;
    final inten = (e.local['intensity'] ?? 1).clamp(0.0, 1.0).toDouble();
    canvas.saveLayer(whole, Paint()..color = Color.fromRGBO(255, 255, 255, inten));
    final lp = Paint()
      ..filterQuality = FilterQuality.high
      ..isAntiAlias = true
      ..colorFilter = ColorFilter.matrix(_mul(e.localMatrix(), matrix ?? _ident()));
    if (blur > 0) {
      final sg = math.max(1.0, size.shortestSide * .03 * blur);
      canvas.saveLayer(whole, Paint()..imageFilter = ui.ImageFilter.blur(sigmaX: sg, sigmaY: sg, tileMode: TileMode.clamp));
    }
    _drawBase(canvas, size, src, null, e, crop, lp, original: geomRaw, mask: lm.img);
    if (blur > 0) canvas.restore();
    canvas.restore();
  }
  if (geomRaw || fullFrame) return;

  for (final r in e.regions) {
    final rect = Rect.fromLTRB(r.rect.left * size.width, r.rect.top * size.height, r.rect.right * size.width, r.rect.bottom * size.height);
    canvas.save();
    canvas.clipRect(rect);
    if (r.type == 0) {
      final sigma = math.max(2.0, size.shortestSide * .028);
      canvas.saveLayer(rect, Paint()..imageFilter = ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma, tileMode: TileMode.clamp));
      _drawBase(canvas, size, src, null, e, crop, basePaint(FilterQuality.medium), mask: bgMask);
      canvas.restore();
    } else {
      _drawBase(canvas, size, src, mosaic, e, crop, basePaint(FilterQuality.none), mask: bgMask);
    }
    canvas.restore();
  }

  // Blur tepi: bagian pinggir foto menjadi kabur, tengah tetap tajam.
  final eb = e.a('edgeBlur');
  if (eb > 0) {
    final sigma = math.max(1.0, size.shortestSide * .035 * eb);
    canvas.saveLayer(whole, Paint());
    canvas.saveLayer(whole, Paint()..imageFilter = ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma, tileMode: TileMode.clamp));
    _drawBase(canvas, size, src, null, e, crop, basePaint(FilterQuality.medium), mask: bgMask);
    canvas.restore();
    final shader = ui.Gradient.radial(
      Offset(size.width / 2, size.height / 2),
      size.longestSide * .72,
      [const Color(0x00000000), const Color(0xFF000000)],
      [.3, 1.0],
    );
    canvas.drawRect(whole, Paint()..shader = shader..blendMode = BlendMode.dstIn);
    canvas.restore();
  }

  // Vinyet: intensitas, ukuran, dan kelembutan (feather) bisa diatur.
  final v = e.a('vignette');
  if (v > 0) {
    final long = size.longestSide;
    final rin = e.av('vigSize', .55) * long * .75;
    final rout = rin + (.06 + e.av('vigFeather', .5)) * long * .8;
    final shader = ui.Gradient.radial(
      Offset(size.width / 2, size.height / 2),
      rout,
      [const Color(0x00000000), Color.fromRGBO(0, 0, 0, .85 * v)],
      [(rin / rout).clamp(0.0, .98).toDouble(), 1.0],
    );
    canvas.drawRect(whole, Paint()..shader = shader);
  }

  // Tepi lembut (soft edge): pinggir foto memudar ke latar.
  if (soft > 0) {
    final fw = soft * .22 * size.width;
    final fh = soft * .22 * size.height;
    const clear = Color(0x00000000);
    const solid = Color(0xFF000000);
    for (final g in [
      ui.Gradient.linear(Offset.zero, Offset(fw, 0), [clear, solid]),
      ui.Gradient.linear(Offset(size.width, 0), Offset(size.width - fw, 0), [clear, solid]),
      ui.Gradient.linear(Offset.zero, Offset(0, fh), [clear, solid]),
      ui.Gradient.linear(Offset(0, size.height), Offset(0, size.height - fh), [clear, solid]),
    ]) {
      canvas.drawRect(whole, Paint()..shader = g..blendMode = BlendMode.dstIn);
    }
    canvas.restore();
  }

  for (final m in e.marks) {
    _paintMark(canvas, size, m);
  }
  if (!skipItems) paintOverlays(canvas, size, e.items);
}

class _CompPainter extends CustomPainter {
  final ui.Image src;
  final ui.Image mosaic;
  final _Edit e;
  final bool original;
  final bool fullFrame;
  final bool skipItems;
  final bool rawView;
  final bool rawLocal;
  _CompPainter(this.src, this.mosaic, this.e, this.original, this.fullFrame, this.skipItems, this.rawView, this.rawLocal);
  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    _paintEdit(canvas, size, src, mosaic, e, original: original, fullFrame: fullFrame, skipItems: skipItems, rawView: rawView, rawLocal: rawLocal);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _CompPainter old) => true;
}

class _LassoPainter extends CustomPainter {
  final List<Offset> pts;
  _LassoPainter(this.pts);
  @override
  void paint(Canvas canvas, Size size) {
    if (pts.length < 2) return;
    final path = Path()..moveTo(pts.first.dx * size.width, pts.first.dy * size.height);
    for (final p in pts.skip(1)) {
      path.lineTo(p.dx * size.width, p.dy * size.height);
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = Colors.lightBlueAccent
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
    canvas.drawPath((Path.from(path))..close(), Paint()..color = const Color(0x2229B6F6));
  }

  @override
  bool shouldRepaint(covariant _LassoPainter old) => true;
}

class _CheckerPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    const cell = 14.0;
    final a = Paint()..color = const Color(0xFFFFFFFF);
    final b = Paint()..color = const Color(0xFFCFCFCF);
    for (var y = 0.0; y < size.height; y += cell) {
      for (var x = 0.0; x < size.width; x += cell) {
        final alt = ((x / cell).floor() + (y / cell).floor()).isEven;
        canvas.drawRect(Rect.fromLTWH(x, y, cell, cell), alt ? a : b);
      }
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter old) => false;
}

// ───────────────────────── Util gambar ─────────────────────────

Future<ui.Image> _decode(File f, int maxSide) async {
  final bytes = await f.readAsBytes();
  final buf = await ui.ImmutableBuffer.fromUint8List(bytes);
  final d = await ui.ImageDescriptor.encoded(buf);
  buf.dispose();
  int? tw;
  int? th;
  if (math.max(d.width, d.height) > maxSide) {
    if (d.width >= d.height) {
      tw = maxSide;
    } else {
      th = maxSide;
    }
  }
  final codec = await d.instantiateCodec(targetWidth: tw, targetHeight: th);
  final frame = await codec.getNextFrame();
  d.dispose();
  codec.dispose();
  return frame.image;
}

/// Versi sangat kecil dari foto untuk efek mosaik (±36 kotak pada sisi terpanjang).
Future<ui.Image> _makeMosaic(ui.Image src) async {
  final long = math.max(src.width, src.height);
  final k = 36 / long;
  final w = math.max(2, (src.width * k).round());
  final h = math.max(2, (src.height * k).round());
  final rec = ui.PictureRecorder();
  final canvas = Canvas(rec, Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()));
  canvas.drawImageRect(
    src,
    Rect.fromLTWH(0, 0, src.width.toDouble(), src.height.toDouble()),
    Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
    Paint()..filterQuality = FilterQuality.medium,
  );
  final pic = rec.endRecording();
  final out = await pic.toImage(w, h);
  pic.dispose();
  return out;
}

// ───────────────────────── Halaman editor ─────────────────────────

class _ScanData {
  _ScanData(this.w, this.h, this.labels, this.fg, this.count, this.source, this.version);
  final int w;
  final int h;
  final Uint8List labels; // 0 = bukan objek, 1..n = nomor objek
  final Uint8List fg; // keyakinan foreground 0..255
  final int count;
  final String source;
  final int version;
}

enum _PTool { crop, filter, adjust, local, erase, bg, draw, text, sticker, watermark, blur }

class PhotoEditorPage extends StatefulWidget {
  final File file;
  final Directory? saveDirectory; // null = folder yang sama dengan file asal
  const PhotoEditorPage({super.key, required this.file, this.saveDirectory});
  @override
  State<PhotoEditorPage> createState() => _PhotoEditorPageState();
}

class _PhotoEditorPageState extends State<PhotoEditorPage> {
  ui.Image? _src;
  ui.Image? _mosaic;
  String? _error;

  _Edit _e = _Edit();
  final List<_Edit> _hist = [_Edit()];
  int _hi = 0;
  Timer? _timer;

  _PTool _tool = _PTool.crop;
  double? _cropAspect;
  String _adjKey = 'brightness';
  bool _original = false;
  bool _saving = false;
  int _sel = -1;

  String _drawType = 'pen';
  Color _drawColor = Colors.redAccent;
  double _drawWidth = .008;
  _Mark? _cur;
  _Region? _curRegion;
  int _regionType = 0;
  Offset _regionStart = Offset.zero;

  // Versi gambar dasar (hapus objek bersifat destruktif, tetapi bisa di-undo)
  final Map<int, ui.Image> _srcImgs = {};
  final Map<int, ui.Image> _mosaics = {};
  final Map<int, String> _srcPaths = {};
  int _nextVersion = 1;
  final List<ui.Image> _extraImgs = [];

  // Hapus objek & Latar
  int _selW = 1;
  int _selH = 1;
  Uint8List? _selMask;
  ui.Image? _selImg;
  bool _selBuilding = false;
  bool _selPending = false;
  _ScanData? _scan;
  bool _scanning = false;
  String? _scanError;
  Uint8List? _labelsSel;
  String _eraseMode = 'lasso'; // lasso, auto, wand, add, sub
  double _sens = 50;
  double _grow = .008;
  List<Offset> _lassoPts = [];
  String _bgMode = 'ai'; // ai, color, erase, restore
  double _wandTol = 40;
  double _brush = .035;
  double _bgFeather = 2;
  bool _working = false;
  String _workText = '';
  double _workProgress = 0;
  Uint8List? _bgWork;
  Offset? _lastBrushPt;
  bool _bgBuilding = false;
  bool _bgPending = false;
  String _localMode = 'paint'; // paint, erase
  String _localKey = 'exposure';
  double _localFeather = 4;
  Uint8List? _localWork;
  bool _lBuilding = false;
  bool _lPending = false;
  _BgMask? _lTemp;

  // (kunci, nama, min, maks, bawaan)
  static const _adjustDefs = <(String, String, double, double, double)>[
    ('exposure', 'Eksposur', -1.0, 1.0, 0.0),
    ('brightness', 'Kecerahan', -1.0, 1.0, 0.0),
    ('contrast', 'Kontras', -1.0, 1.0, 0.0),
    ('saturation', 'Saturasi', -1.0, 1.0, 0.0),
    ('warmth', 'Kehangatan', -1.0, 1.0, 0.0),
    ('tint', 'Tint', -1.0, 1.0, 0.0),
    ('fade', 'Pudar', 0.0, 1.0, 0.0),
    ('vignette', 'Vinyet', 0.0, 1.0, 0.0),
    ('vigSize', 'Ukuran vinyet', 0.0, 1.0, 0.55),
    ('vigFeather', 'Feather vinyet', 0.0, 1.0, 0.5),
    ('edgeBlur', 'Blur tepi', 0.0, 1.0, 0.0),
    ('softEdge', 'Tepi lembut', 0.0, 1.0, 0.0),
  ];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _timer?.cancel();
    for (final i in _srcImgs.values) {
      i.dispose();
    }
    for (final i in _mosaics.values) {
      i.dispose();
    }
    for (final i in _extraImgs) {
      i.dispose();
    }
    _selImg?.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final im = await _decode(widget.file, 2048);
      final mos = await _makeMosaic(im);
      if (!mounted) {
        im.dispose();
        mos.dispose();
        return;
      }
      _srcImgs[0] = im;
      _mosaics[0] = mos;
      setState(() {
        _src = im;
        _mosaic = mos;
      });
    } catch (e) {
      if (mounted) setState(() => _error = 'Gagal membuka foto: $e');
    }
  }

  // ───────────── Riwayat (undo / redo) ─────────────

  void _changed() {
    setState(() {});
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 450), _commit);
  }

  void _commit() {
    _timer?.cancel();
    if (_hi < _hist.length - 1) _hist.removeRange(_hi + 1, _hist.length);
    _hist.add(_e.copy());
    if (_hist.length > 60) _hist.removeAt(0);
    _hi = _hist.length - 1;
    if (mounted) setState(() {});
  }

  void _flush() {
    if (_timer?.isActive == true) _commit();
  }

  void _undo() {
    _flush();
    if (_hi <= 0) return;
    setState(() {
      _hi--;
      _e = _hist[_hi].copy();
      _sel = -1;
      _syncSrc();
    });
  }

  void _redo() {
    _flush();
    if (_hi >= _hist.length - 1) return;
    setState(() {
      _hi++;
      _e = _hist[_hi].copy();
      _sel = -1;
      _syncSrc();
    });
  }

  // ───────────── Geometri ─────────────

  Size get _frame {
    final s = _src!;
    final odd = _e.quarter.isOdd;
    return Size((odd ? s.height : s.width).toDouble(), (odd ? s.width : s.height).toDouble());
  }

  void _setCropAspect(double? a) {
    _cropAspect = a;
    if (a == null) {
      _e.crop = const Rect.fromLTRB(0, 0, 1, 1);
      _changed();
      return;
    }
    final fa = _frame.width / _frame.height;
    double fw;
    double fh;
    if (fa > a) {
      fh = 1;
      fw = a / fa;
    } else {
      fw = 1;
      fh = fa / a;
    }
    _e.crop = Rect.fromLTWH((1 - fw) / 2, (1 - fh) / 2, fw, fh);
    _changed();
  }

  void _rotate(int dq) {
    _e.quarter = ((_e.quarter + dq) % 4 + 4) % 4;
    _e.crop = const Rect.fromLTRB(0, 0, 1, 1);
    _cropAspect = null;
    _changed();
  }

  Offset _norm(Offset p, Size s) => Offset((p.dx / s.width).clamp(0.0, 1.0).toDouble(), (p.dy / s.height).clamp(0.0, 1.0).toDouble());

  // ───────────── Simpan ─────────────

  Future<void> _save() async {
    if (_saving || _src == null) return;
    _flush();
    final fileName = widget.file.path.split(Platform.pathSeparator).last;
    final stem = fileName.replaceFirst(RegExp(r'\.[^.]+$'), '');
    final transparent = _e.bg != null && _e.bgColor == null;
    final ext = transparent ? 'png' : 'jpg';
    final name = await showDialog<String>(
      context: context,
      builder: (_) => RenameDialog(title: 'Simpan hasil edit', initial: '${stem}_EDIT', suffix: '.$ext'),
    );
    if (name == null || !mounted) return;
    setState(() => _saving = true);
    ui.Image? full;
    ui.Image? mos;
    var owned = false;
    try {
      if (_e.version == 0) {
        full = await _decode(widget.file, 4096);
        mos = await _makeMosaic(full);
        owned = true;
      } else {
        full = _srcImgs[_e.version]!;
        mos = _mosaics[_e.version]!;
      }
      final odd = _e.quarter.isOdd;
      final rw = (odd ? full.height : full.width).toDouble();
      final rh = (odd ? full.width : full.height).toDouble();
      var ow = rw * _e.crop.width;
      var oh = rh * _e.crop.height;
      final k = math.min(1.0, 4096 / math.max(ow, oh));
      ow *= k;
      oh *= k;
      final w = math.max(1, ow.round());
      final h = math.max(1, oh.round());
      final rec = ui.PictureRecorder();
      final canvas = Canvas(rec, Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()));
      _paintEdit(canvas, Size(w.toDouble(), h.toDouble()), full, mos, _e);
      final pic = rec.endRecording();
      final out = await pic.toImage(w, h);
      Uint8List bytes;
      if (transparent) {
        final bd = await out.toByteData(format: ui.ImageByteFormat.png);
        if (bd == null) throw Exception('Gagal merender foto');
        bytes = bd.buffer.asUint8List(bd.offsetInBytes, bd.lengthInBytes);
      } else {
        final bd = await out.toByteData(format: ui.ImageByteFormat.rawRgba);
        if (bd == null) throw Exception('Gagal merender foto');
        bytes = await encodeRgbaToJpeg(bd.buffer.asUint8List(bd.offsetInBytes, bd.lengthInBytes), w, h, 95);
      }
      out.dispose();
      pic.dispose();
      final dir = (widget.saveDirectory ?? widget.file.parent).path;
      var target = File('$dir/$name.$ext');
      var n = 1;
      while (await target.exists()) {
        target = File('$dir/${name}_$n.$ext');
        n++;
      }
      await target.writeAsBytes(bytes, flush: true);
      await scanMediaPaths([target.path]);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(transparent ? 'Tersimpan sebagai PNG transparan.' : 'Foto hasil edit berhasil disimpan.')));
        Navigator.pop(context, true);
      }
    } catch (e) {
      _toast('Gagal menyimpan: $e');
    } finally {
      if (owned) {
        full?.dispose();
        mos?.dispose();
      }
      if (mounted) setState(() => _saving = false);
    }
  }

  void _toast(String t) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(t)));
  }

  // ───────────── UI ─────────────

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_saving,
      child: Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
          backgroundColor: Colors.black,
          foregroundColor: Colors.white,
          title: const Text('EDIT FOTO', style: TextStyle(fontWeight: FontWeight.w800)),
          actions: [
            IconButton(tooltip: 'Urungkan', onPressed: _hi > 0 || _timer?.isActive == true ? _undo : null, icon: const Icon(Icons.undo)),
            IconButton(tooltip: 'Ulangi', onPressed: _hi < _hist.length - 1 ? _redo : null, icon: const Icon(Icons.redo)),
            GestureDetector(
              onTapDown: (_) => setState(() => _original = true),
              onTapUp: (_) => setState(() => _original = false),
              onTapCancel: () => setState(() => _original = false),
              child: const Padding(padding: EdgeInsets.symmetric(horizontal: 10), child: Tooltip(message: 'Tahan untuk melihat foto asli', child: Icon(Icons.compare))),
            ),
            IconButton(tooltip: 'Simpan', onPressed: _saving || _src == null ? null : _save, icon: const Icon(Icons.save_outlined)),
          ],
        ),
        body: _error != null
            ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_error!, style: const TextStyle(color: Colors.white70))))
            : _src == null
                ? const Center(child: CircularProgressIndicator())
                : Stack(
                    children: [
                      Column(
                        children: [
                          Expanded(child: _canvasArea()),
                          Container(
                            color: const Color(0xFF101114),
                            child: SafeArea(
                              top: false,
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    SizedBox(
                                      height: 64,
                                      child: ListView(
                                        scrollDirection: Axis.horizontal,
                                        children: [
                                          _tab(_PTool.crop, Icons.crop_rotate, 'Potong'),
                                          _tab(_PTool.filter, Icons.auto_awesome, 'Filter'),
                                          _tab(_PTool.adjust, Icons.tune, 'Sesuaikan'),
                                          _tab(_PTool.local, Icons.brush, 'Lokal'),
                                          _tab(_PTool.erase, Icons.auto_fix_high, 'Hapus Objek'),
                                          _tab(_PTool.bg, Icons.layers_clear, 'Latar'),
                                          _tab(_PTool.draw, Icons.draw_outlined, 'Gambar'),
                                          _tab(_PTool.text, Icons.title, 'Teks'),
                                          _tab(_PTool.sticker, Icons.emoji_emotions_outlined, 'Stiker'),
                                          _tab(_PTool.watermark, Icons.branding_watermark, 'Watermark'),
                                          _tab(_PTool.blur, Icons.blur_on, 'Sensor'),
                                        ],
                                      ),
                                    ),
                                    const Divider(color: Colors.white12, height: 1),
                                    const SizedBox(height: 6),
                                    ConstrainedBox(
                                      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .3),
                                      child: SingleChildScrollView(child: _panel()),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (_saving)
                        const Positioned.fill(
                          child: ColoredBox(
                            color: Color(0xCC000000),
                            child: Center(
                              child: Card(
                                child: Padding(
                                  padding: EdgeInsets.all(22),
                                  child: Column(mainAxisSize: MainAxisSize.min, children: [CircularProgressIndicator(), SizedBox(height: 14), Text('Menyimpan foto...')]),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
      ),
    );
  }

  // ───────────── Hapus objek & Latar ─────────────

  int get _bgW => _e.bg?.w ?? _selW;
  int get _bgH => _e.bg?.h ?? _selH;

  void _disposeLater(ui.Image? im) {
    if (im == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => im.dispose());
  }

  void _syncSrc() {
    final s = _srcImgs[_e.version];
    if (s != null) {
      _src = s;
      _mosaic = _mosaics[_e.version];
    }
    _selMask = null;
    _disposeLater(_selImg);
    _selImg = null;
    _labelsSel = null;
  }

  void _initGrid() {
    final s = _src!;
    final long = math.max(s.width, s.height);
    final k = math.min(1.0, 1024 / long);
    final nw = math.max(1, (s.width * k).round());
    final nh = math.max(1, (s.height * k).round());
    if (nw != _selW || nh != _selH || _selMask == null) {
      _selW = nw;
      _selH = nh;
      _selMask = Uint8List(nw * nh);
      _disposeLater(_selImg);
      _selImg = null;
      if (_scan != null) _labelsSel = _resampleMask(_scan!.labels, _scan!.w, _scan!.h, nw, nh);
    }
  }

  void _enterMaskTool() {
    _initGrid();
    if (_scan == null || _scan!.version != _e.version) _scanObjects();
  }

  Future<String> _ensureSrcPath() async {
    final v = _e.version;
    final cached = _srcPaths[v];
    if (cached != null && File(cached).existsSync()) return cached;
    final bd = await _src!.toByteData(format: ui.ImageByteFormat.png);
    if (bd == null) throw Exception('Gagal menyiapkan foto');
    final tmp = await getTemporaryDirectory();
    final path = '${tmp.path}/pe_src_${DateTime.now().millisecondsSinceEpoch}_$v.png';
    await File(path).writeAsBytes(bd.buffer.asUint8List(bd.offsetInBytes, bd.lengthInBytes), flush: true);
    _srcPaths[v] = path;
    return path;
  }

  Future<void> _withWork(String text, Future<void> Function() fn) async {
    if (_working) return;
    setState(() {
      _working = true;
      _workText = text;
      _workProgress = 0;
    });
    try {
      await fn();
    } on PlatformException catch (e) {
      _toast(e.message ?? e.code);
    } catch (e) {
      _toast('$e');
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _scanObjects() async {
    if (_scanning || _src == null) return;
    setState(() {
      _scanning = true;
      _scanError = null;
    });
    try {
      final path = await _ensureSrcPath();
      final v = _e.version;
      final r = await kEditChannel.invokeMethod<Map>('segmentObjects', <String, dynamic>{'path': path, 'maxSide': 1024});
      if (r == null) throw Exception('Tidak ada hasil');
      final w = r['w'] as int;
      final h = r['h'] as int;
      _scan = _ScanData(w, h, r['labels'] as Uint8List, r['fg'] as Uint8List, (r['count'] as int?) ?? 0, (r['source'] as String?) ?? '', v);
      _initGrid();
      _labelsSel = _resampleMask(_scan!.labels, w, h, _selW, _selH);
    } on PlatformException catch (e) {
      _scanError = e.message ?? 'tidak tersedia';
    } catch (e) {
      _scanError = '$e';
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  Future<void> _refreshSelOverlay() async {
    if (_selBuilding) {
      _selPending = true;
      return;
    }
    _selBuilding = true;
    try {
      do {
        _selPending = false;
        final m = _selMask;
        if (m == null) break;
        final im = await _selectionOverlay(m, _selW, _selH);
        if (!mounted) {
          im.dispose();
          return;
        }
        final old = _selImg;
        setState(() => _selImg = im);
        _disposeLater(old);
      } while (_selPending);
    } finally {
      _selBuilding = false;
    }
  }

  void _applyRegion(Uint8List region, bool remove) {
    final m = _selMask ??= Uint8List(_selW * _selH);
    for (var i = 0; i < m.length && i < region.length; i++) {
      if (region[i] > 127) m[i] = remove ? 0 : 255;
    }
    _refreshSelOverlay();
  }

  Uint8List _fillPolygon(List<Offset> pts, int w, int h) {
    final m = Uint8List(w * h);
    final n = pts.length;
    for (var y = 0; y < h; y++) {
      final yy = (y + .5) / h;
      final xs = <double>[];
      for (var i = 0; i < n; i++) {
        final a = pts[i];
        final b = pts[(i + 1) % n];
        if ((a.dy <= yy && b.dy > yy) || (b.dy <= yy && a.dy > yy)) {
          xs.add(a.dx + (yy - a.dy) / (b.dy - a.dy) * (b.dx - a.dx));
        }
      }
      xs.sort();
      for (var k = 0; k + 1 < xs.length; k += 2) {
        final x0 = (xs[k] * w).floor().clamp(0, w - 1).toInt();
        final x1 = (xs[k + 1] * w).ceil().clamp(0, w - 1).toInt();
        for (var x = x0; x <= x1; x++) {
          m[y * w + x] = 255;
        }
      }
    }
    return m;
  }

  Future<void> _finishLasso() async {
    final pts = List<Offset>.from(_lassoPts);
    setState(() => _lassoPts = []);
    if (pts.length < 8) return;
    await _withWork('Mencocokkan bentuk objek...', () async {
      _initGrid();
      final lasso = _fillPolygon(pts, _selW, _selH);
      final path = await _ensureSrcPath();
      final r = await kEditChannel.invokeMethod<Map>('refineObject', <String, dynamic>{
        'path': path,
        'mask': lasso,
        'mw': _selW,
        'mh': _selH,
        'sens': _sens.round(),
        'maxSide': 1024,
      });
      if (r == null) return;
      final obj = _resampleMask(r['mask'] as Uint8List, r['w'] as int, r['h'] as int, _selW, _selH);
      if (!obj.any((v) => v > 127)) {
        _toast('Tidak ada objek yang berbeda dari latar di dalam lingkaran. Naikkan Kepekaan atau lingkari lebih luas.');
        return;
      }
      _applyRegion(obj, false);
    });
  }

  Future<void> _tapErase(Offset n) async {
    _initGrid();
    final gx = (n.dx * _selW).floor().clamp(0, _selW - 1).toInt();
    final gy = (n.dy * _selH).floor().clamp(0, _selH - 1).toInt();
    final idx = gy * _selW + gx;
    final labels = _labelsSel;
    if (labels != null && labels[idx] > 0) {
      final lab = labels[idx];
      final region = Uint8List(_selW * _selH);
      for (var i = 0; i < region.length; i++) {
        if (labels[i] == lab) region[i] = 255;
      }
      _applyRegion(region, _selMask![idx] > 127);
      return;
    }
    await _wandAt(n); // di luar objek terdeteksi: pilih berdasarkan warna
  }

  Future<void> _wandAt(Offset n) async {
    await _withWork('Memilih area...', () async {
      _initGrid();
      final path = await _ensureSrcPath();
      final r = await kEditChannel.invokeMethod<Map>('wandSelect', <String, dynamic>{
        'path': path,
        'x': n.dx,
        'y': n.dy,
        'tol': _wandTol.round(),
        'fill': true,
        'maxSide': 1024,
      });
      if (r == null) return;
      final region = _resampleMask(r['mask'] as Uint8List, r['w'] as int, r['h'] as int, _selW, _selH);
      var count = 0;
      for (final v in region) {
        if (v > 127) count++;
      }
      if (count > region.length * .4) {
        _toast('Area terpilih terlalu luas (seperti seluruh dinding). Kecilkan toleransi atau pakai mode Lingkari.');
        return;
      }
      final gx = (n.dx * _selW).floor().clamp(0, _selW - 1).toInt();
      final gy = (n.dy * _selH).floor().clamp(0, _selH - 1).toInt();
      _applyRegion(region, _selMask![gy * _selW + gx] > 127);
    });
  }

  void _brushAt(Offset n, Uint8List target, int w, int h, int value) {
    final cx = n.dx * w;
    final cy = n.dy * h;
    final r = math.max(2.0, _brush * math.min(w, h));
    final last = _lastBrushPt;
    if (last != null) {
      final dist = (Offset(cx, cy) - last).distance;
      final steps = math.max(1, (dist / (r * .5)).ceil());
      for (var i = 1; i <= steps; i++) {
        final t = i / steps;
        _stamp(target, w, h, last.dx + (cx - last.dx) * t, last.dy + (cy - last.dy) * t, r, value);
      }
    } else {
      _stamp(target, w, h, cx, cy, r, value);
    }
    _lastBrushPt = Offset(cx, cy);
  }

  Future<void> _runInpaint() async {
    final sel = _selMask;
    if (sel == null || !sel.any((v) => v > 127)) {
      _toast('Pilih objek yang ingin dihapus dulu.');
      return;
    }
    _flush();
    await _withWork('Menghapus objek...', () async {
      Timer? poll;
      try {
        poll = Timer.periodic(const Duration(milliseconds: 400), (_) async {
          try {
            final p = await kEditChannel.invokeMethod<int>('toolProgress');
            if (mounted && p != null && p >= 0) setState(() => _workProgress = p / 100);
          } catch (_) {}
        });
        final path = await _ensureSrcPath();
        final tmp = await getTemporaryDirectory();
        final out = '${tmp.path}/pe_inpaint_${DateTime.now().millisecondsSinceEpoch}.png';
        await kEditChannel.invokeMethod<Map>('inpaintObject', <String, dynamic>{
          'path': path,
          'mask': sel,
          'mw': _selW,
          'mh': _selH,
          'out': out,
          'maxSide': 1800,
          'grow': _grow,
        });
        final im = await _decode(File(out), 4096);
        final mos = await _makeMosaic(im);
        final v = _nextVersion++;
        _srcImgs[v] = im;
        _mosaics[v] = mos;
        _srcPaths[v] = out;
        if (!mounted) return;
        setState(() {
          _src = im;
          _mosaic = mos;
          _e.version = v;
          _selMask = null;
          _disposeLater(_selImg);
          _selImg = null;
          _scan = null;
          _labelsSel = null;
        });
        _commit();
      } finally {
        poll?.cancel();
      }
    });
    if (mounted && _scan == null) {
      _initGrid();
      _scanObjects(); // siap untuk objek berikutnya
    }
  }

  // ---- Latar ----

  void _bgBrushStart() {
    _initGrid();
    final m = _e.bg;
    _bgWork = m != null ? Uint8List.fromList(m.alpha) : (Uint8List(_selW * _selH)..fillRange(0, _selW * _selH, 255));
    _lastBrushPt = null;
  }

  _BgMask? _bgTemp;

  Future<void> _scheduleBgRebuild() async {
    if (_bgBuilding) {
      _bgPending = true;
      return;
    }
    _bgBuilding = true;
    try {
      do {
        _bgPending = false;
        final work = _bgWork;
        if (work == null) break;
        final m = await _buildBgMask(Uint8List.fromList(work), _bgW, _bgH, _bgFeather.round());
        if (!mounted) {
          m.img.dispose();
          return;
        }
        final old = _bgTemp;
        _bgTemp = m;
        setState(() {
          _e.bg = m;
          _e.bgColor ??= Colors.white;
        });
        if (old != null && !_hist.any((h) => identical(h.bg, old))) _disposeLater(old.img);
      } while (_bgPending);
    } finally {
      _bgBuilding = false;
    }
  }

  Future<void> _bgBrushEnd() async {
    _lastBrushPt = null;
    await _scheduleBgRebuild();
    final fin = _bgTemp;
    if (fin != null) _extraImgs.add(fin.img);
    _bgTemp = null; // hasil akhir stroke dipertahankan di riwayat
    _changed();
  }

  Future<void> _setBgMask(Uint8List alpha, int w, int h) async {
    final m = await _buildBgMask(alpha, w, h, _bgFeather.round());
    _extraImgs.add(m.img);
    if (!mounted) return;
    setState(() {
      _e.bg = m;
      _e.bgColor ??= Colors.white;
    });
    _changed();
  }

  /// Pemotong latar: warna latar dipelajari dari tepi foto + segmentasi mengikuti tepi gambar.
  /// Hasil AI (bila tersedia) dipakai sebagai petunjuk objek.
  Future<Uint8List> _cutout({Uint8List? ai, Uint8List? bg}) async {
    final path = await _ensureSrcPath();
    final r = await kEditChannel.invokeMethod<Map>('cutoutBackground', <String, dynamic>{
      'path': path,
      'ai': ai,
      'aw': _selW,
      'ah': _selH,
      'bg': bg,
      'bw': _selW,
      'bh': _selH,
      'tol': _wandTol.round(),
      'maxSide': 1024,
    });
    if (r == null) throw Exception('Tidak ada hasil');
    return _resampleMask(r['mask'] as Uint8List, r['w'] as int, r['h'] as int, _selW, _selH);
  }

  Future<void> _bgAuto() async {
    await _withWork('Memotong latar...', () async {
      _initGrid();
      if (_scan == null || _scan!.version != _e.version) await _scanObjects(); // AI opsional
      Uint8List? ai;
      final sc = _scan;
      if (sc != null) ai = _resampleMask(sc.fg, sc.w, sc.h, _selW, _selH);
      final alpha = await _cutout(ai: ai);
      await _setBgMask(alpha, _selW, _selH);
    });
  }

  Future<void> _bgColorTap(Offset n) async {
    await _withWork('Memilih latar...', () async {
      _initGrid();
      final path = await _ensureSrcPath();
      final r = await kEditChannel.invokeMethod<Map>('wandSelect', <String, dynamic>{
        'path': path,
        'x': n.dx,
        'y': n.dy,
        'tol': _wandTol.round(),
        'fill': false,
        'maxSide': 1024,
      });
      if (r == null) return;
      final sel = _resampleMask(r['mask'] as Uint8List, r['w'] as int, r['h'] as int, _selW, _selH);
      final alpha = await _cutout(bg: sel);
      final cur = _e.bg;
      if (cur != null && cur.w == _selW && cur.h == _selH) {
        for (var i = 0; i < alpha.length; i++) {
          alpha[i] = math.min(alpha[i], cur.alpha[i]);
        }
      }
      await _setBgMask(alpha, _selW, _selH);
    });
  }

  Future<void> _rebuildFeather() async {
    final m = _e.bg;
    if (m == null) return;
    await _setBgMask(Uint8List.fromList(m.alpha), m.w, m.h);
  }

  void _passportCrop() {
    final m = _e.bg;
    if (m == null) {
      _toast('Hapus latar dulu (Otomatis / Warna / Kuas).');
      return;
    }
    var x0 = m.w, y0 = m.h, x1 = -1;
    for (var y = 0; y < m.h; y++) {
      for (var x = 0; x < m.w; x++) {
        if (m.alpha[y * m.w + x] > 128) {
          if (x < x0) x0 = x;
          if (x > x1) x1 = x;
          if (y < y0) y0 = y;
        }
      }
    }
    if (x1 < 0) {
      _toast('Tidak ada objek pada mask.');
      return;
    }
    final src = _src!;
    final sw = src.width.toDouble();
    final sh = src.height.toDouble();
    final bx0 = x0 / m.w * sw;
    final bx1 = (x1 + 1) / m.w * sw;
    final by0 = y0 / m.h * sh;
    var cw = math.min(sw, (bx1 - bx0) * 1.15);
    var ch = cw * 4 / 3;
    if (ch > sh) {
      ch = sh;
      cw = ch * 3 / 4;
    }
    final left = ((bx0 + bx1) / 2 - cw / 2).clamp(0.0, sw - cw).toDouble();
    final top = (by0 - .08 * ch).clamp(0.0, sh - ch).toDouble();
    _e.quarter = 0;
    _e.flipX = false;
    _e.flipY = false;
    _e.angle = 0;
    _cropAspect = 3 / 4;
    _e.crop = Rect.fromLTWH(left / sw, top / sh, cw / sw, ch / sh);
    _changed();
    _toast('Dipotong rasio 3×4. Atur lagi di tab Potong bila perlu.');
  }

  Future<Color?> _pickBgColor() {
    var c = _e.bgColor ?? Colors.white;
    return showDialog<Color>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: const Text('Warna latar'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            Container(height: 48, decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(8), border: Border.all(color: Colors.black26))),
            for (final ch in const ['R', 'G', 'B'])
              Row(children: [
                SizedBox(width: 18, child: Text(ch)),
                Expanded(
                  child: Slider(
                    value: (ch == 'R' ? c.r : ch == 'G' ? c.g : c.b) * 255,
                    min: 0,
                    max: 255,
                    onChanged: (v) => setD(() {
                      final r = ch == 'R' ? v : c.r * 255;
                      final g = ch == 'G' ? v : c.g * 255;
                      final b = ch == 'B' ? v : c.b * 255;
                      c = Color.fromARGB(255, r.round(), g.round(), b.round());
                    }),
                  ),
                ),
              ]),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('BATAL')),
            FilledButton(onPressed: () => Navigator.pop(ctx, c), child: const Text('PAKAI')),
          ],
        ),
      ),
    );
  }

  // ---- Penyesuaian lokal (masking) ----

  int get _lw => _e.lmask?.w ?? _selW;
  int get _lh => _e.lmask?.h ?? _selH;

  void _localBrushStart() {
    _initGrid();
    final m = _e.lmask;
    _localWork = m != null ? Uint8List.fromList(m.alpha) : Uint8List(_selW * _selH);
    _lastBrushPt = null;
  }

  Future<void> _scheduleLocalRebuild() async {
    if (_lBuilding) {
      _lPending = true;
      return;
    }
    _lBuilding = true;
    try {
      do {
        _lPending = false;
        final work = _localWork;
        if (work == null) break;
        final m = await _buildBgMask(Uint8List.fromList(work), _lw, _lh, _localFeather.round());
        if (!mounted) {
          m.img.dispose();
          return;
        }
        final old = _lTemp;
        _lTemp = m;
        setState(() => _e.lmask = m);
        if (old != null && !_hist.any((h) => identical(h.lmask, old))) _disposeLater(old.img);
      } while (_lPending);
    } finally {
      _lBuilding = false;
    }
  }

  Future<void> _localBrushEnd() async {
    _lastBrushPt = null;
    await _scheduleLocalRebuild();
    final fin = _lTemp;
    if (fin != null) _extraImgs.add(fin.img);
    _lTemp = null;
    _changed();
  }

  Future<void> _setLocalMask(Uint8List alpha) async {
    _initGrid();
    final m = await _buildBgMask(alpha, _lw, _lh, _localFeather.round());
    _extraImgs.add(m.img);
    if (!mounted) return;
    setState(() => _e.lmask = m);
    _changed();
  }

  Widget _localPanel() {
    const defs = <(String, String, double, double)>[
      ('exposure', 'Eksposur', -1.0, 1.0),
      ('brightness', 'Kecerahan', -1.0, 1.0),
      ('contrast', 'Kontras', -1.0, 1.0),
      ('saturation', 'Saturasi', -1.0, 1.0),
      ('warmth', 'Kehangatan', -1.0, 1.0),
      ('blur', 'Blur', 0.0, 1.0),
    ];
    final def = defs.firstWhere((d) => d.$1 == _localKey);
    final has = _e.lmask != null;
    final value = _e.local[_localKey] ?? 0.0;
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        ChoiceChip(avatar: const Icon(Icons.brush, size: 16), label: const Text('Kuas'), selected: _localMode == 'paint', onSelected: (_) => setState(() => _localMode = 'paint')),
        const SizedBox(width: 8),
        ChoiceChip(avatar: const Icon(Icons.cleaning_services, size: 16), label: const Text('Hapus'), selected: _localMode == 'erase', onSelected: (_) => setState(() => _localMode = 'erase')),
        const Spacer(),
        TextButton(onPressed: () => _setLocalMask(Uint8List(_selW * _selH)..fillRange(0, _selW * _selH, 255)), child: const Text('SEMUA')),
        TextButton(
          onPressed: has
              ? () {
                  final inv = Uint8List.fromList(_e.lmask!.alpha);
                  for (var i = 0; i < inv.length; i++) {
                    inv[i] = 255 - inv[i];
                  }
                  _setLocalMask(inv);
                }
              : null,
          child: const Text('BALIK'),
        ),
        TextButton(
          onPressed: has
              ? () {
                  _e.lmask = null;
                  _e.local = {};
                  _changed();
                }
              : null,
          child: const Text('RESET'),
        ),
      ]),
      Row(children: [
        const SizedBox(width: 70, child: Text('Ukuran kuas', style: TextStyle(color: Colors.white70, fontSize: 11))),
        Expanded(child: Slider(value: _brush, min: .01, max: .15, onChanged: (v) => setState(() => _brush = v))),
      ]),
      Row(children: [
        const SizedBox(width: 70, child: Text('Tepi lembut', style: TextStyle(color: Colors.white70, fontSize: 11))),
        Expanded(
          child: Slider(
            value: _localFeather,
            min: 0,
            max: 12,
            divisions: 12,
            label: _localFeather.round().toString(),
            onChanged: (v) => setState(() => _localFeather = v),
            onChangeEnd: (_) {
              final m = _e.lmask;
              if (m != null) _setLocalMask(Uint8List.fromList(m.alpha));
            },
          ),
        ),
      ]),
      SizedBox(
        height: 40,
        child: ListView(scrollDirection: Axis.horizontal, children: [
          for (final d in defs)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(label: Text(d.$2 + ((_e.local[d.$1] ?? 0) != 0 ? ' •' : '')), selected: _localKey == d.$1, onSelected: (_) => setState(() => _localKey = d.$1)),
            ),
        ]),
      ),
      Row(children: [
        Expanded(
          child: Slider(
            value: value.clamp(def.$3, def.$4).toDouble(),
            min: def.$3,
            max: def.$4,
            onChanged: (v) {
              _e.local[_localKey] = double.parse(v.toStringAsFixed(2));
              _changed();
            },
          ),
        ),
        SizedBox(width: 36, child: Text((value * 100).round().toString(), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700))),
      ]),
      Row(children: [
        const SizedBox(width: 70, child: Text('Opasitas efek', style: TextStyle(color: Colors.white70, fontSize: 11))),
        Expanded(
          child: Slider(
            value: (_e.local['intensity'] ?? 1.0).clamp(0.0, 1.0).toDouble(),
            min: 0,
            max: 1,
            onChanged: (v) {
              _e.local['intensity'] = double.parse(v.toStringAsFixed(2));
              _changed();
            },
          ),
        ),
      ]),
      Text(has ? 'Area merah = yang terkena efek. Atur slider untuk efek hanya pada area itu.' : 'Kuaskan area yang ingin diubah (misalnya wajah atau langit), lalu atur efeknya.', style: const TextStyle(color: Colors.white54, fontSize: 11)),
    ]);
  }

  Widget _erasePanel() {
    final has = _selMask?.any((v) => v > 127) ?? false;
    const modes = <(String, String)>[('lasso', 'Lingkari'), ('auto', 'Otomatis'), ('wand', 'Warna'), ('add', 'Kuas +'), ('sub', 'Kuas −')];
    String status;
    if (_scanning) {
      status = 'Memindai objek...';
    } else if (_scanError != null) {
      status = 'Pemindai AI tidak tersedia ($_scanError). Pakai mode Warna atau Kuas.';
    } else if (_scan != null) {
      status = _scan!.count > 0 ? '${_scan!.count} objek terdeteksi. Ketuk objek yang ingin dihapus.' : 'Tidak ada objek utama terdeteksi. Pakai Warna atau Kuas.';
    } else {
      status = '';
    }
    final brush = _eraseMode == 'add' || _eraseMode == 'sub';
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
      SizedBox(
        height: 42,
        child: ListView(scrollDirection: Axis.horizontal, children: [
          for (final m in modes)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(label: Text(m.$2), selected: _eraseMode == m.$1, onSelected: (_) => setState(() => _eraseMode = m.$1)),
            ),
        ]),
      ),
      Row(children: [
        if (_scanning) const Padding(padding: EdgeInsets.only(right: 8), child: SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))),
        Expanded(child: Text(status, style: const TextStyle(color: Colors.white60, fontSize: 11.5))),
      ]),
      if (_eraseMode == 'lasso')
        const Text('Lingkari objek beserta bayangannya dengan jari. Aplikasi mencocokkan bentuk objek secara otomatis.', style: TextStyle(color: Colors.white70, fontSize: 11.5)),
      if (_eraseMode == 'lasso')
        Row(children: [
          const SizedBox(width: 78, child: Text('Kepekaan', style: TextStyle(color: Colors.white70, fontSize: 11))),
          Expanded(child: Slider(value: _sens, min: 0, max: 100, onChanged: (v) => setState(() => _sens = v))),
        ]),
      if (_eraseMode == 'wand' || _eraseMode == 'auto')
        Row(children: [
          const SizedBox(width: 78, child: Text('Toleransi warna', style: TextStyle(color: Colors.white70, fontSize: 11))),
          Expanded(child: Slider(value: _wandTol, min: 10, max: 90, onChanged: (v) => setState(() => _wandTol = v))),
        ]),
      if (brush)
        Row(children: [
          const SizedBox(width: 78, child: Text('Ukuran kuas', style: TextStyle(color: Colors.white70, fontSize: 11))),
          Expanded(child: Slider(value: _brush, min: .01, max: .12, onChanged: (v) => setState(() => _brush = v))),
        ]),
      Row(children: [
        const SizedBox(width: 78, child: Text('Perluas area', style: TextStyle(color: Colors.white70, fontSize: 11))),
        Expanded(child: Slider(value: _grow, min: .002, max: .03, onChanged: (v) => setState(() => _grow = v))),
      ]),
      Row(children: [
        Expanded(
          child: FilledButton.icon(
            onPressed: has && !_working ? _runInpaint : null,
            icon: const Icon(Icons.auto_fix_high),
            label: const Text('HAPUS OBJEK'),
          ),
        ),
        const SizedBox(width: 8),
        OutlinedButton(
          onPressed: has
              ? () {
                  setState(() {
                    _selMask = Uint8List(_selW * _selH);
                    _disposeLater(_selImg);
                    _selImg = null;
                  });
                }
              : null,
          child: const Text('BERSIHKAN'),
        ),
      ]),
      const Text('Area yang dihapus diisi dengan tekstur latar di sekitarnya (bukan blur). Hasil terbaik pada latar bertekstur: dinding, lantai, rumput, ubin.', style: TextStyle(color: Colors.white38, fontSize: 10.5)),
    ]);
  }

  Widget _bgPanel() {
    const modes = <(String, String)>[('ai', 'Otomatis'), ('color', 'Warna'), ('erase', 'Kuas hapus'), ('restore', 'Kuas pulih')];
    final palette = <(Color?, String)>[
      (null, 'Transparan'),
      (const Color(0xFFFFFFFF), 'Putih'),
      (const Color(0xFFDB1B1B), 'Merah'),
      (const Color(0xFF1E5BD8), 'Biru'),
      (const Color(0xFFD9D9D9), 'Abu'),
      (const Color(0xFF2E9E4F), 'Hijau'),
    ];
    final has = _e.bg != null;
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
      SizedBox(
        height: 42,
        child: ListView(scrollDirection: Axis.horizontal, children: [
          for (final m in modes)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(label: Text(m.$2), selected: _bgMode == m.$1, onSelected: (_) => setState(() => _bgMode = m.$1)),
            ),
        ]),
      ),
      if (_bgMode == 'ai')
        Row(children: [
          Expanded(
            child: FilledButton.icon(
              onPressed: _working ? null : _bgAuto,
              icon: const Icon(Icons.person_search),
              label: Text(has ? 'DETEKSI ULANG' : 'HAPUS LATAR OTOMATIS'),
            ),
          ),
        ]),
      if (_bgMode == 'color' || _bgMode == 'ai')
        Row(children: [
          const SizedBox(width: 78, child: Text('Toleransi latar', style: TextStyle(color: Colors.white70, fontSize: 11))),
          Expanded(child: Slider(value: _wandTol, min: 10, max: 90, onChanged: (v) => setState(() => _wandTol = v))),
        ]),
      if (_bgMode == 'ai') const Text('Warna latar dipelajari dari tepi foto. Naikkan toleransi bila latar tidak rata, turunkan bila objek ikut terhapus.', style: TextStyle(color: Colors.white54, fontSize: 11)),
      if (_bgMode == 'color') const Text('Ketuk area latar (misalnya dinding polos). Ketuk lagi untuk menghapus area lain.', style: TextStyle(color: Colors.white54, fontSize: 11)),
      if (_bgMode == 'erase' || _bgMode == 'restore')
        Row(children: [
          const SizedBox(width: 78, child: Text('Ukuran kuas', style: TextStyle(color: Colors.white70, fontSize: 11))),
          Expanded(child: Slider(value: _brush, min: .01, max: .12, onChanged: (v) => setState(() => _brush = v))),
        ]),
      Row(children: [
        const SizedBox(width: 78, child: Text('Haluskan tepi', style: TextStyle(color: Colors.white70, fontSize: 11))),
        Expanded(
          child: Slider(
            value: _bgFeather,
            min: 0,
            max: 8,
            divisions: 8,
            label: _bgFeather.round().toString(),
            onChanged: (v) => setState(() => _bgFeather = v),
            onChangeEnd: (_) => _rebuildFeather(),
          ),
        ),
      ]),
      Row(children: [
        const SizedBox(width: 78, child: Text('Opasitas latar', style: TextStyle(color: Colors.white70, fontSize: 11))),
        Expanded(
          child: Slider(
            value: _e.a('bgKeep'),
            min: 0,
            max: 1,
            onChanged: has
                ? (v) {
                    _e.adj['bgKeep'] = double.parse(v.toStringAsFixed(2));
                    _changed();
                  }
                : null,
          ),
        ),
      ]),
      SizedBox(
        height: 46,
        child: ListView(scrollDirection: Axis.horizontal, children: [
          for (final p in palette)
            GestureDetector(
              onTap: has
                  ? () {
                      _e.bgColor = p.$1;
                      _changed();
                    }
                  : null,
              child: Container(
                width: 38,
                height: 38,
                margin: const EdgeInsets.only(right: 10, top: 4),
                decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: has && _e.bgColor == p.$1 ? Colors.lightBlueAccent : Colors.white38, width: 3)),
                child: ClipOval(child: p.$1 == null ? CustomPaint(painter: _CheckerPainter()) : ColoredBox(color: p.$1!)),
              ),
            ),
          GestureDetector(
            onTap: has
                ? () async {
                    final c = await _pickBgColor();
                    if (c != null) {
                      _e.bgColor = c;
                      _changed();
                    }
                  }
                : null,
            child: Container(
              width: 38,
              height: 38,
              margin: const EdgeInsets.only(right: 10, top: 4),
              decoration: BoxDecoration(shape: BoxShape.circle, color: Colors.white12, border: Border.all(color: Colors.white38, width: 2)),
              child: const Icon(Icons.palette_outlined, color: Colors.white, size: 20),
            ),
          ),
        ]),
      ),
      Row(children: [
        OutlinedButton.icon(onPressed: has ? _passportCrop : null, icon: const Icon(Icons.badge_outlined, size: 18), label: const Text('PAS FOTO 3×4')),
        const SizedBox(width: 8),
        TextButton(
          onPressed: has
              ? () {
                  _e.bg = null;
                  _e.bgColor = null;
                  _e.adj.remove('bgKeep');
                  _changed();
                }
              : null,
          child: const Text('RESET LATAR'),
        ),
      ]),
    ]);
  }

  Widget _tab(_PTool t, IconData icon, String label) {
    final on = _tool == t;
    return InkWell(
      onTap: () {
        setState(() {
          _tool = t;
          _sel = -1;
        });
        if (t == _PTool.erase || t == _PTool.bg) _enterMaskTool();
        if (t == _PTool.local) _initGrid();
      },
      child: SizedBox(
        width: 68,
        child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(color: on ? Colors.blue : Colors.white10, borderRadius: BorderRadius.circular(11)),
            child: Icon(icon, color: Colors.white, size: 20),
          ),
          const SizedBox(height: 4),
          Text(label, style: TextStyle(color: on ? Colors.white : Colors.white60, fontSize: 10, fontWeight: FontWeight.w700)),
        ]),
      ),
    );
  }

  Widget _canvasArea() {
    final src = _src!;
    final cropTool = _tool == _PTool.crop;
    final rawView = _tool == _PTool.erase || _tool == _PTool.bg || _tool == _PTool.local;
    final crop = (cropTool || rawView) ? const Rect.fromLTRB(0, 0, 1, 1) : _e.crop;
    final fs = rawView ? Size(src.width.toDouble(), src.height.toDouble()) : _frame;
    final aspect = (fs.width * crop.width) / (fs.height * crop.height);
    final overlayTool = _tool == _PTool.text || _tool == _PTool.sticker || _tool == _PTool.watermark;
    return LayoutBuilder(
      builder: (context, c) {
        final maxW = math.max(10.0, c.maxWidth - 16);
        final maxH = math.max(10.0, c.maxHeight - 16);
        var w = maxW;
        var h = w / aspect;
        if (h > maxH) {
          h = maxH;
          w = h * aspect;
        }
        final size = Size(w, h);
        return Center(
          child: SizedBox(
            width: w,
            height: h,
            child: Stack(
              children: [
                if (_e.bg != null && _e.bgColor == null && !_original) Positioned.fill(child: CustomPaint(painter: _CheckerPainter())),
                Positioned.fill(child: CustomPaint(painter: _CompPainter(src, _mosaic!, _e, _original, cropTool, overlayTool, rawView, _tool == _PTool.local))),
                if (!_original) ..._toolLayer(size, fs, overlayTool),
                if (_working)
                  Positioned.fill(
                    child: ColoredBox(
                      color: const Color(0x99000000),
                      child: Center(
                        child: Column(mainAxisSize: MainAxisSize.min, children: [
                          SizedBox(width: 160, child: LinearProgressIndicator(value: _workProgress > 0 ? _workProgress : null)),
                          const SizedBox(height: 10),
                          Text(_workText, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
                        ]),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  List<Widget> _toolLayer(Size size, Size frame, bool overlayTool) {
    switch (_tool) {
      case _PTool.crop:
        return [
          Positioned.fill(
            child: CropBox(
              rect: _e.crop,
              aspect: _cropAspect,
              frame: frame,
              onChanged: (r) {
                _e.crop = r;
                _changed();
              },
            ),
          ),
        ];
      case _PTool.text:
      case _PTool.sticker:
      case _PTool.watermark:
        return [
          Positioned.fill(
            child: OverlayCanvas(
              items: _e.items,
              selected: _sel,
              onSelect: (i) => setState(() => _sel = i),
              onChanged: _changed,
            ),
          ),
        ];
      case _PTool.draw:
        return [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanStart: (d) {
                if (_drawType == 'number') return;
                final p = _norm(d.localPosition, size);
                final m = _Mark(type: _drawType, pts: [p, p], color: _drawColor, width: _drawWidth * (_drawType == 'marker' ? 2.4 : 1));
                _cur = m;
                _e.marks.add(m);
                setState(() {});
              },
              onPanUpdate: (d) {
                final m = _cur;
                if (m == null) return;
                final p = _norm(d.localPosition, size);
                if (m.type == 'pen' || m.type == 'marker') {
                  m.pts.add(p);
                } else {
                  m.pts[1] = p;
                }
                setState(() {});
              },
              onPanEnd: (_) {
                if (_cur != null) {
                  _cur = null;
                  _changed();
                }
              },
              onTapUp: (d) {
                if (_drawType != 'number') return;
                final n = _e.marks.where((m) => m.type == 'number').length + 1;
                _e.marks.add(_Mark(type: 'number', pts: [_norm(d.localPosition, size)], color: _drawColor, width: _drawWidth, number: n));
                _changed();
              },
            ),
          ),
        ];
      case _PTool.blur:
        return [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanStart: (d) {
                _regionStart = _norm(d.localPosition, size);
                final r = _Region(Rect.fromPoints(_regionStart, _regionStart), _regionType);
                _curRegion = r;
                _e.regions.add(r);
                setState(() {});
              },
              onPanUpdate: (d) {
                final r = _curRegion;
                if (r == null) return;
                r.rect = Rect.fromPoints(_regionStart, _norm(d.localPosition, size));
                setState(() {});
              },
              onPanEnd: (_) {
                final r = _curRegion;
                if (r == null) return;
                _curRegion = null;
                if (r.rect.width < .02 || r.rect.height < .02) _e.regions.remove(r);
                _changed();
              },
            ),
          ),
        ];
      case _PTool.erase:
        final brush = _eraseMode == 'add' || _eraseMode == 'sub';
        final lasso = _eraseMode == 'lasso';
        return [
          if (_selImg != null) Positioned.fill(child: IgnorePointer(child: RawImage(image: _selImg, fit: BoxFit.fill))),
          if (lasso && _lassoPts.isNotEmpty) Positioned.fill(child: IgnorePointer(child: CustomPaint(painter: _LassoPainter(_lassoPts)))),
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: (d) {
                final n = _norm(d.localPosition, size);
                if (_eraseMode == 'auto') {
                  _tapErase(n);
                } else if (_eraseMode == 'wand') {
                  _wandAt(n);
                } else if (_eraseMode == 'lasso') {
                  _toast('Gambar lingkaran di sekeliling objek (tekan dan geser).');
                } else {
                  _initGrid();
                  _selMask ??= Uint8List(_selW * _selH);
                  _lastBrushPt = null;
                  _brushAt(n, _selMask!, _selW, _selH, _eraseMode == 'add' ? 255 : 0);
                  _lastBrushPt = null;
                  _refreshSelOverlay();
                }
              },
              onPanStart: brush
                  ? (d) {
                      _initGrid();
                      _selMask ??= Uint8List(_selW * _selH);
                      _lastBrushPt = null;
                      _brushAt(_norm(d.localPosition, size), _selMask!, _selW, _selH, _eraseMode == 'add' ? 255 : 0);
                      _refreshSelOverlay();
                    }
                  : lasso
                      ? (d) => setState(() => _lassoPts = [_norm(d.localPosition, size)])
                      : null,
              onPanUpdate: brush
                  ? (d) {
                      _brushAt(_norm(d.localPosition, size), _selMask!, _selW, _selH, _eraseMode == 'add' ? 255 : 0);
                      _refreshSelOverlay();
                    }
                  : lasso
                      ? (d) => setState(() => _lassoPts = [..._lassoPts, _norm(d.localPosition, size)])
                      : null,
              onPanEnd: brush
                  ? (_) => _lastBrushPt = null
                  : lasso
                      ? (_) => _finishLasso()
                      : null,
            ),
          ),
        ];
      case _PTool.local:
        return [
          if (_e.lmask != null) Positioned.fill(child: IgnorePointer(child: RawImage(image: _e.lmask!.img, color: const Color(0x55FF3D3D), colorBlendMode: BlendMode.srcIn, fit: BoxFit.fill))),
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: (d) {
                _localBrushStart();
                _brushAt(_norm(d.localPosition, size), _localWork!, _lw, _lh, _localMode == 'paint' ? 255 : 0);
                _localBrushEnd();
              },
              onPanStart: (d) {
                _localBrushStart();
                _brushAt(_norm(d.localPosition, size), _localWork!, _lw, _lh, _localMode == 'paint' ? 255 : 0);
                _scheduleLocalRebuild();
              },
              onPanUpdate: (d) {
                if (_localWork == null) return;
                _brushAt(_norm(d.localPosition, size), _localWork!, _lw, _lh, _localMode == 'paint' ? 255 : 0);
                _scheduleLocalRebuild();
              },
              onPanEnd: (_) => _localBrushEnd(),
            ),
          ),
        ];
      case _PTool.bg:
        final brush = _bgMode == 'erase' || _bgMode == 'restore';
        return [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: (d) {
                final n = _norm(d.localPosition, size);
                if (_bgMode == 'color') {
                  _bgColorTap(n);
                } else if (brush) {
                  _bgBrushStart();
                  _brushAt(n, _bgWork!, _bgW, _bgH, _bgMode == 'erase' ? 0 : 255);
                  _bgBrushEnd();
                }
              },
              onPanStart: brush
                  ? (d) {
                      _bgBrushStart();
                      _brushAt(_norm(d.localPosition, size), _bgWork!, _bgW, _bgH, _bgMode == 'erase' ? 0 : 255);
                      _scheduleBgRebuild();
                    }
                  : null,
              onPanUpdate: brush
                  ? (d) {
                      if (_bgWork == null) return;
                      _brushAt(_norm(d.localPosition, size), _bgWork!, _bgW, _bgH, _bgMode == 'erase' ? 0 : 255);
                      _scheduleBgRebuild();
                    }
                  : null,
              onPanEnd: brush ? (_) => _bgBrushEnd() : null,
            ),
          ),
        ];
      case _PTool.filter:
      case _PTool.adjust:
        return const [];
    }
  }

  // ───────────── Panel ─────────────

  Widget _panel() {
    switch (_tool) {
      case _PTool.crop:
        final presets = <(String, double?)>[('Bebas', null), ('1:1', 1.0), ('4:3', 4 / 3), ('3:4', 3 / 4), ('16:9', 16 / 9), ('9:16', 9 / 16)];
        return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(
            height: 42,
            child: ListView(scrollDirection: Axis.horizontal, children: [
              for (final p in presets)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(label: Text(p.$1), selected: _cropAspect == p.$2, onSelected: (_) => _setCropAspect(p.$2)),
                ),
            ]),
          ),
          Row(children: [
            IconButton(tooltip: 'Putar kiri', onPressed: () => _rotate(-1), icon: const Icon(Icons.rotate_left, color: Colors.white)),
            IconButton(tooltip: 'Putar kanan', onPressed: () => _rotate(1), icon: const Icon(Icons.rotate_right, color: Colors.white)),
            IconButton(
              tooltip: 'Cermin horizontal',
              onPressed: () {
                _e.flipX = !_e.flipX;
                _changed();
              },
              icon: Icon(Icons.flip, color: _e.flipX ? Colors.lightBlueAccent : Colors.white),
            ),
            IconButton(
              tooltip: 'Cermin vertikal',
              onPressed: () {
                _e.flipY = !_e.flipY;
                _changed();
              },
              icon: Transform.rotate(angle: math.pi / 2, child: Icon(Icons.flip, color: _e.flipY ? Colors.lightBlueAccent : Colors.white)),
            ),
            const Spacer(),
            TextButton(
              onPressed: () {
                _e.crop = const Rect.fromLTRB(0, 0, 1, 1);
                _e.angle = 0;
                _e.quarter = 0;
                _e.flipX = false;
                _e.flipY = false;
                _cropAspect = null;
                _changed();
              },
              child: const Text('RESET'),
            ),
          ]),
          Row(children: [
            const SizedBox(width: 58, child: Text('Luruskan', style: TextStyle(color: Colors.white70, fontSize: 12))),
            Expanded(
              child: Slider(
                value: _e.angle.clamp(-45.0, 45.0).toDouble(),
                min: -45,
                max: 45,
                onChanged: (v) {
                  _e.angle = double.parse(v.toStringAsFixed(1));
                  _changed();
                },
              ),
            ),
            SizedBox(width: 44, child: Text('${_e.angle.toStringAsFixed(1)}°', style: const TextStyle(color: Colors.white, fontSize: 12))),
          ]),
        ]);
      case _PTool.filter:
        return Column(mainAxisSize: MainAxisSize.min, children: [
          SizedBox(
            height: 92,
            child: ListView(scrollDirection: Axis.horizontal, children: [
              for (final f in _pFilters)
                GestureDetector(
                  onTap: () {
                    _e.filter = f.id;
                    _changed();
                  },
                  child: Container(
                    width: 70,
                    margin: const EdgeInsets.only(right: 8),
                    child: Column(children: [
                      Container(
                        width: 66,
                        height: 66,
                        decoration: BoxDecoration(borderRadius: BorderRadius.circular(10), border: Border.all(color: _e.filter == f.id ? Colors.blue : Colors.transparent, width: 3)),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(7),
                          child: ColorFiltered(
                            colorFilter: ColorFilter.matrix(f.matrix),
                            child: RawImage(image: _src, width: 66, height: 66, fit: BoxFit.cover),
                          ),
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(f.label, style: TextStyle(color: _e.filter == f.id ? Colors.white : Colors.white60, fontSize: 10.5, fontWeight: FontWeight.w700)),
                    ]),
                  ),
                ),
            ]),
          ),
          if (_e.filter != 'normal')
            Row(children: [
              const SizedBox(width: 58, child: Text('Intensitas', style: TextStyle(color: Colors.white70, fontSize: 12))),
              Expanded(
                child: Slider(
                  value: _e.fStrength,
                  min: 0,
                  max: 1,
                  onChanged: (v) {
                    _e.fStrength = v;
                    _changed();
                  },
                ),
              ),
            ]),
        ]);
      case _PTool.adjust:
        final def = _adjustDefs.firstWhere((d) => d.$1 == _adjKey);
        final value = _e.av(_adjKey, def.$5);
        return Column(mainAxisSize: MainAxisSize.min, children: [
          SizedBox(
            height: 42,
            child: ListView(scrollDirection: Axis.horizontal, children: [
              for (final d in _adjustDefs)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text(d.$2 + (_e.av(d.$1, d.$5) != d.$5 ? ' •' : '')),
                    selected: _adjKey == d.$1,
                    onSelected: (_) => setState(() => _adjKey = d.$1),
                  ),
                ),
            ]),
          ),
          Row(children: [
            Expanded(
              child: Slider(
                value: value.clamp(def.$3, def.$4).toDouble(),
                min: def.$3,
                max: def.$4,
                onChanged: (v) {
                  _e.adj[_adjKey] = double.parse(v.toStringAsFixed(2));
                  _changed();
                },
              ),
            ),
            SizedBox(width: 40, child: Text((value * 100).round().toString(), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700))),
          ]),
          Row(children: [
            OutlinedButton.icon(
              onPressed: () {
                _e.adj
                  ..['exposure'] = .05
                  ..['contrast'] = .18
                  ..['saturation'] = .22
                  ..['brightness'] = .03;
                _changed();
              },
              icon: const Icon(Icons.auto_fix_high, size: 18),
              label: const Text('OTOMATIS'),
            ),
            const SizedBox(width: 8),
            TextButton(
              onPressed: () {
                _e.adj = {};
                _changed();
              },
              child: const Text('RESET SEMUA'),
            ),
          ]),
        ]);
      case _PTool.local:
        return _localPanel();
      case _PTool.erase:
        return _erasePanel();
      case _PTool.bg:
        return _bgPanel();
      case _PTool.draw:
        const types = <(String, String)>[('pen', 'Pena'), ('marker', 'Marker'), ('line', 'Garis'), ('arrow', 'Panah'), ('rect', 'Kotak'), ('ellipse', 'Oval'), ('number', 'Nomor')];
        const colors = [Colors.redAccent, Colors.yellow, Colors.white, Colors.black, Colors.lightBlueAccent, Colors.lightGreenAccent, Colors.orange, Colors.pinkAccent];
        return Column(mainAxisSize: MainAxisSize.min, children: [
          SizedBox(
            height: 42,
            child: ListView(scrollDirection: Axis.horizontal, children: [
              for (final t in types)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(label: Text(t.$2), selected: _drawType == t.$1, onSelected: (_) => setState(() => _drawType = t.$1)),
                ),
            ]),
          ),
          SizedBox(
            height: 40,
            child: ListView(scrollDirection: Axis.horizontal, children: [
              for (final c in colors)
                GestureDetector(
                  onTap: () => setState(() => _drawColor = c),
                  child: Container(
                    width: 30,
                    height: 30,
                    margin: const EdgeInsets.only(right: 10, top: 5),
                    decoration: BoxDecoration(color: c, shape: BoxShape.circle, border: Border.all(color: _drawColor == c ? Colors.lightBlueAccent : Colors.white38, width: 3)),
                  ),
                ),
            ]),
          ),
          Row(children: [
            const SizedBox(width: 58, child: Text('Tebal', style: TextStyle(color: Colors.white70, fontSize: 12))),
            Expanded(child: Slider(value: _drawWidth, min: .003, max: .03, onChanged: (v) => setState(() => _drawWidth = v))),
          ]),
          const Text('Gambar langsung di foto. Gunakan tombol urungkan di atas untuk menghapus. Atur potongan lebih dulu.', style: TextStyle(color: Colors.white38, fontSize: 10.5)),
        ]);
      case _PTool.text:
      case _PTool.sticker:
      case _PTool.watermark:
        return OverlayPanel(
          mode: _tool == _PTool.text ? 'text' : (_tool == _PTool.sticker ? 'sticker' : 'watermark'),
          items: _e.items,
          selected: _sel,
          onSelect: (i) => setState(() => _sel = i),
          onChanged: _changed,
        );
      case _PTool.blur:
        return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            ChoiceChip(label: const Text('Blur'), selected: _regionType == 0, onSelected: (_) => setState(() => _regionType = 0)),
            const SizedBox(width: 8),
            ChoiceChip(label: const Text('Mosaik'), selected: _regionType == 1, onSelected: (_) => setState(() => _regionType = 1)),
            const Spacer(),
            TextButton(
              onPressed: _e.regions.isEmpty
                  ? null
                  : () {
                      _e.regions.removeLast();
                      _changed();
                    },
              child: const Text('HAPUS TERAKHIR'),
            ),
          ]),
          const Text('Seret pada foto untuk menutupi area (wajah, plat nomor, data pribadi).', style: TextStyle(color: Colors.white54, fontSize: 11)),
        ]);
    }
  }
}
