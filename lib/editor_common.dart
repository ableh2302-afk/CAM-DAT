import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:path_provider/path_provider.dart';

const MethodChannel kEditChannel = MethodChannel('camera_dokumentasi/media_store');

/// Minta Galeri Android memperbarui daftarnya.
Future<void> scanMediaPaths(List<String> paths) async {
  if (!Platform.isAndroid || paths.isEmpty) return;
  try {
    await kEditChannel.invokeMethod('scanFiles', <String, dynamic>{'paths': paths});
  } catch (_) {}
}

String sanitizeName(String s) => s.replaceAll(RegExp(r'[\\/:*?"<>|]'), '').trim();

/// Dialog nama file. Mengembalikan nama tanpa ekstensi, atau null bila dibatalkan.
class RenameDialog extends StatefulWidget {
  final String title;
  final String initial;
  final String suffix;
  final String okLabel;
  const RenameDialog({super.key, required this.title, required this.initial, required this.suffix, this.okLabel = 'SIMPAN'});
  @override
  State<RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends State<RenameDialog> {
  late final TextEditingController _c = TextEditingController(text: widget.initial);

  @override
  void initState() {
    super.initState();
    _c.selection = TextSelection(baseOffset: 0, extentOffset: _c.text.length);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  void _ok() {
    final n = sanitizeName(_c.text);
    Navigator.pop(context, n.isEmpty ? widget.initial : n);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _c,
        autofocus: true,
        keyboardType: TextInputType.text,
        textInputAction: TextInputAction.done,
        decoration: InputDecoration(labelText: 'Nama file', suffixText: widget.suffix, border: const OutlineInputBorder()),
        onSubmitted: (_) => _ok(),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('BATAL')),
        FilledButton(onPressed: _ok, child: Text(widget.okLabel)),
      ],
    );
  }
}

// ───────────────────────── Overlay (teks / stiker / watermark) ─────────────────────────

class OverlayItem {
  OverlayItem({
    required this.kind,
    this.text = '',
    this.image,
    this.pos = const Offset(.5, .5),
    this.size = .1,
    this.color = Colors.white,
    this.opacity = 1,
    this.rotation = 0,
    this.bold = true,
  });

  /// 'text' | 'sticker' | 'watermark' | 'logo'
  String kind;
  String text;
  ui.Image? image;
  Offset pos; // pusat, relatif 0..1 terhadap frame
  double size; // relatif terhadap sisi terpendek frame
  Color color;
  double opacity;
  double rotation; // derajat
  bool bold;

  OverlayItem copy() => OverlayItem(kind: kind, text: text, image: image, pos: pos, size: size, color: color, opacity: opacity, rotation: rotation, bold: bold);
}

TextPainter _painterFor(OverlayItem it, double shortSide) {
  final fs = math.max(6.0, shortSide * it.size);
  final sticker = it.kind == 'sticker';
  return TextPainter(
    text: TextSpan(
      text: it.text,
      style: TextStyle(
        fontSize: fs,
        color: sticker ? Colors.white : it.color.withValues(alpha: it.opacity),
        fontWeight: it.bold ? FontWeight.w800 : FontWeight.w500,
        shadows: sticker ? null : [Shadow(blurRadius: fs * .08, color: Colors.black.withValues(alpha: .7 * it.opacity), offset: Offset(fs * .03, fs * .03))],
      ),
    ),
    textDirection: TextDirection.ltr,
    textAlign: TextAlign.center,
  )..layout();
}

Size _sizeOf(OverlayItem it, double shortSide) {
  if (it.kind == 'shape') return Size(shortSide * it.size, shortSide * it.size);
  final im = it.image;
  if (im != null) {
    final w = shortSide * it.size;
    return Size(w, w * im.height / im.width);
  }
  return _painterFor(it, shortSide).size;
}

void paintOverlays(Canvas canvas, Size size, List<OverlayItem> items, {int selected = -1}) {
  final s = size.shortestSide;
  for (var i = 0; i < items.length; i++) {
    final it = items[i];
    final sz = _sizeOf(it, s);
    canvas.save();
    canvas.translate(it.pos.dx * size.width, it.pos.dy * size.height);
    canvas.rotate(it.rotation * math.pi / 180);
    final im = it.image;
    if (it.kind == 'shape') {
      _drawShape(canvas, it.text, sz.width, it.color.withValues(alpha: it.opacity.clamp(0.0, 1.0).toDouble()));
    } else if (im != null) {
      final paint = Paint()
        ..color = Color.fromRGBO(255, 255, 255, it.opacity.clamp(0.0, 1.0).toDouble())
        ..filterQuality = FilterQuality.high;
      canvas.drawImageRect(
        im,
        Rect.fromLTWH(0, 0, im.width.toDouble(), im.height.toDouble()),
        Rect.fromCenter(center: Offset.zero, width: sz.width, height: sz.height),
        paint,
      );
    } else {
      final tp = _painterFor(it, s);
      tp.paint(canvas, Offset(-tp.width / 2, -tp.height / 2));
    }
    if (i == selected) {
      canvas.drawRect(
        Rect.fromCenter(center: Offset.zero, width: sz.width, height: sz.height).inflate(6),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = Colors.lightBlueAccent,
      );
    }
    canvas.restore();
  }
}

class _OverlayPainter extends CustomPainter {
  final List<OverlayItem> items;
  final int selected;
  _OverlayPainter(this.items, this.selected);
  @override
  void paint(Canvas canvas, Size size) => paintOverlays(canvas, size, items, selected: selected);
  @override
  bool shouldRepaint(covariant _OverlayPainter old) => true;
}

/// Lapisan di atas preview: geser untuk memindah, cubit untuk memperbesar/memutar.
class OverlayCanvas extends StatefulWidget {
  final List<OverlayItem> items;
  final int selected;
  final bool interactive;
  final ValueChanged<int> onSelect;
  final VoidCallback onChanged;
  const OverlayCanvas({super.key, required this.items, required this.selected, required this.onSelect, required this.onChanged, this.interactive = true});
  @override
  State<OverlayCanvas> createState() => _OverlayCanvasState();
}

class _OverlayCanvasState extends State<OverlayCanvas> {
  Size _size = Size.zero;
  int _active = -1;
  Offset _startPos = Offset.zero;
  double _startSize = .1;
  double _startRot = 0;
  Offset _startFocal = Offset.zero;

  int _hit(Offset p) {
    final s = _size.shortestSide;
    for (var i = widget.items.length - 1; i >= 0; i--) {
      final it = widget.items[i];
      final sz = _sizeOf(it, s);
      final c = Offset(it.pos.dx * _size.width, it.pos.dy * _size.height);
      final d = p - c;
      final a = -it.rotation * math.pi / 180;
      final lx = d.dx * math.cos(a) - d.dy * math.sin(a);
      final ly = d.dx * math.sin(a) + d.dy * math.cos(a);
      if (lx.abs() <= sz.width / 2 + 14 && ly.abs() <= sz.height / 2 + 14) return i;
    }
    return -1;
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        _size = c.biggest;
        final paint = CustomPaint(size: c.biggest, painter: _OverlayPainter(widget.items, widget.interactive ? widget.selected : -1));
        if (!widget.interactive) return IgnorePointer(child: paint);
        return GestureDetector(
          behavior: HitTestBehavior.translucent,
          onScaleStart: (d) {
            final hit = _hit(d.localFocalPoint);
            _active = hit;
            if (hit >= 0) {
              widget.onSelect(hit);
              final it = widget.items[hit];
              _startPos = it.pos;
              _startSize = it.size;
              _startRot = it.rotation;
              _startFocal = d.localFocalPoint;
            }
          },
          onScaleUpdate: (d) {
            if (_active < 0 || _active >= widget.items.length || _size.isEmpty) return;
            final it = widget.items[_active];
            final delta = d.localFocalPoint - _startFocal;
            it.pos = Offset(
              (_startPos.dx + delta.dx / _size.width).clamp(0.0, 1.0).toDouble(),
              (_startPos.dy + delta.dy / _size.height).clamp(0.0, 1.0).toDouble(),
            );
            if (d.pointerCount >= 2) {
              it.size = (_startSize * d.scale).clamp(.02, 1.2).toDouble();
              it.rotation = _startRot + d.rotation * 180 / math.pi;
            }
            widget.onChanged();
          },
          child: paint,
        );
      },
    );
  }
}

Future<Uint8List> renderOverlayPng(List<OverlayItem> items, int w, int h) async {
  final rec = ui.PictureRecorder();
  final canvas = Canvas(rec, Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()));
  paintOverlays(canvas, Size(w.toDouble(), h.toDouble()), items);
  final pic = rec.endRecording();
  final image = await pic.toImage(w, h);
  final bd = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  pic.dispose();
  if (bd == null) throw Exception('Gagal membuat lapisan teks/stiker');
  return bd.buffer.asUint8List(bd.offsetInBytes, bd.lengthInBytes);
}

Uint8List _encodeRgbaJob(Map<String, dynamic> a) {
  final data = Uint8List.fromList(a['rgba'] as Uint8List);
  final im = img.Image.fromBytes(width: a['w'] as int, height: a['h'] as int, bytes: data.buffer, numChannels: 4);
  return Uint8List.fromList(img.encodeJpg(im, quality: a['q'] as int));
}

Future<Uint8List> encodeRgbaToJpeg(Uint8List rgba, int w, int h, int quality) =>
    compute(_encodeRgbaJob, <String, dynamic>{'rgba': rgba, 'w': w, 'h': h, 'q': quality});

/// Menempelkan teks/stiker/watermark ke foto JPEG beresolusi penuh.
Future<Uint8List> burnOverlaysOnJpeg(Uint8List jpg, List<OverlayItem> items) async {
  final codec = await ui.instantiateImageCodec(jpg);
  final frame = await codec.getNextFrame();
  final base = frame.image;
  final w = base.width;
  final h = base.height;
  final rec = ui.PictureRecorder();
  final canvas = Canvas(rec, Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()));
  canvas.drawImage(base, Offset.zero, Paint());
  paintOverlays(canvas, Size(w.toDouble(), h.toDouble()), items);
  final pic = rec.endRecording();
  final out = await pic.toImage(w, h);
  final bd = await out.toByteData(format: ui.ImageByteFormat.rawRgba);
  base.dispose();
  out.dispose();
  pic.dispose();
  codec.dispose();
  if (bd == null) throw Exception('Gagal menempelkan teks/stiker');
  return compute(_encodeRgbaJob, <String, dynamic>{
    'rgba': bd.buffer.asUint8List(bd.offsetInBytes, bd.lengthInBytes),
    'w': w,
    'h': h,
    'q': 95,
  });
}

Future<ui.Image?> loadUiImage(String path, {int maxWidth = 640}) async {
  try {
    final bytes = await File(path).readAsBytes();
    final codec = await ui.instantiateImageCodec(bytes, targetWidth: maxWidth);
    return (await codec.getNextFrame()).image;
  } catch (_) {
    return null;
  }
}


const List<(String, String)> kShapes = [
  ('arrow', 'Panah'),
  ('star', 'Bintang'),
  ('heart', 'Hati'),
  ('bubble', 'Balon'),
  ('check', 'Centang'),
  ('cross', 'Silang'),
  ('warning', 'Peringatan'),
  ('circle', 'Lingkaran'),
  ('ring', 'Cincin'),
  ('bolt', 'Kilat'),
  ('pin', 'Pin'),
  ('flag', 'Bendera'),
  ('diamond', 'Belah ketupat'),
  ('triangle', 'Segitiga'),
  ('badge', 'Lencana'),
  ('plus', 'Plus'),
];

Path _poly(List<double> pts, double u) {
  final p = Path()..moveTo(pts[0] * u, pts[1] * u);
  for (var i = 2; i < pts.length; i += 2) {
    p.lineTo(pts[i] * u, pts[i + 1] * u);
  }
  return p..close();
}

/// Gambar bentuk di pusat kanvas (sudah di-translate) dengan lebar/tinggi [side].
void _drawShape(Canvas canvas, String id, double side, Color color) {
  final u = side / 2; // setengah sisi
  final fill = Paint()
    ..color = color
    ..style = PaintingStyle.fill
    ..isAntiAlias = true;
  final stroke = Paint()
    ..color = color
    ..style = PaintingStyle.stroke
    ..strokeWidth = side * .16
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round
    ..isAntiAlias = true;
  final edge = Paint()
    ..color = const Color(0x66000000)
    ..style = PaintingStyle.stroke
    ..strokeWidth = math.max(1.0, side * .02)
    ..isAntiAlias = true;
  Path? body;
  switch (id) {
    case 'arrow':
      body = _poly([-1, -.3, .1, -.3, .1, -.75, 1, 0, .1, .75, .1, .3, -1, .3], u);
      break;
    case 'star':
      final path = Path();
      for (var i = 0; i < 10; i++) {
        final r = i.isEven ? 1.0 : .42;
        final a = -math.pi / 2 + i * math.pi / 5;
        final x = math.cos(a) * r * u;
        final y = math.sin(a) * r * u;
        if (i == 0) {
          path.moveTo(x, y);
        } else {
          path.lineTo(x, y);
        }
      }
      body = path..close();
      break;
    case 'heart':
      body = Path()
        ..moveTo(0, .9 * u)
        ..cubicTo(-1.35 * u, .1 * u, -.75 * u, -.95 * u, 0, -.35 * u)
        ..cubicTo(.75 * u, -.95 * u, 1.35 * u, .1 * u, 0, .9 * u)
        ..close();
      break;
    case 'bubble':
      body = Path()
        ..addRRect(RRect.fromRectAndRadius(Rect.fromLTRB(-u, -.75 * u, u, .45 * u), Radius.circular(.3 * u)))
        ..moveTo(-.55 * u, .4 * u)
        ..lineTo(-.7 * u, .95 * u)
        ..lineTo(-.1 * u, .4 * u)
        ..close();
      break;
    case 'check':
      canvas.drawPath(Path()..moveTo(-.7 * u, 0)..lineTo(-.2 * u, .55 * u)..lineTo(.8 * u, -.6 * u), stroke);
      return;
    case 'cross':
      canvas.drawPath(Path()..moveTo(-.7 * u, -.7 * u)..lineTo(.7 * u, .7 * u)..moveTo(.7 * u, -.7 * u)..lineTo(-.7 * u, .7 * u), stroke);
      return;
    case 'plus':
      canvas.drawPath(Path()..moveTo(-.75 * u, 0)..lineTo(.75 * u, 0)..moveTo(0, -.75 * u)..lineTo(0, .75 * u), stroke);
      return;
    case 'circle':
      body = Path()..addOval(Rect.fromCircle(center: Offset.zero, radius: .95 * u));
      break;
    case 'ring':
      canvas.drawCircle(Offset.zero, .8 * u, stroke);
      return;
    case 'bolt':
      body = _poly([.2, -1, -.6, .1, -.05, .1, -.3, 1, .7, -.15, .1, -.15], u);
      break;
    case 'diamond':
      body = _poly([0, -1, .75, 0, 0, 1, -.75, 0], u);
      break;
    case 'triangle':
      body = _poly([0, -.9, 1, .8, -1, .8], u);
      break;
    case 'warning':
      body = _poly([0, -.9, 1, .8, -1, .8], u);
      canvas.drawPath(body, fill);
      canvas.drawPath(body, edge);
      final w = Paint()..color = Colors.white;
      canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTRB(-.08 * u, -.35 * u, .08 * u, .35 * u), Radius.circular(.08 * u)), w);
      canvas.drawCircle(Offset(0, .52 * u), .09 * u, w);
      return;
    case 'pin':
      body = Path()
        ..addOval(Rect.fromCircle(center: Offset(0, -.3 * u), radius: .62 * u))
        ..moveTo(-.5 * u, .05 * u)
        ..lineTo(0, .95 * u)
        ..lineTo(.5 * u, .05 * u)
        ..close();
      canvas.drawPath(body, fill);
      canvas.drawPath(body, edge);
      canvas.drawCircle(Offset(0, -.3 * u), .24 * u, Paint()..color = Colors.white);
      return;
    case 'flag':
      canvas.drawLine(Offset(-.7 * u, -.95 * u), Offset(-.7 * u, .95 * u), stroke..strokeWidth = side * .09);
      body = _poly([-.7, -.9, .85, -.55, -.7, -.15], u);
      break;
    case 'badge':
      canvas.drawCircle(Offset.zero, .95 * u, fill);
      canvas.drawCircle(Offset.zero, .95 * u, edge);
      canvas.drawCircle(Offset.zero, .68 * u, Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = side * .05);
      return;
  }
  if (body != null) {
    canvas.drawPath(body, fill);
    canvas.drawPath(body, edge);
  }
}

/// Stiker gambar yang diimpor pengguna (disimpan di penyimpanan aplikasi).
class StickerStore {
  static Future<Directory> _dir() async {
    final d = Directory('${(await getApplicationDocumentsDirectory()).path}/stickers');
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  static Future<List<File>> list() async {
    final d = await _dir();
    final files = d.listSync().whereType<File>().where((f) {
      final l = f.path.toLowerCase();
      return l.endsWith('.png') || l.endsWith('.webp') || l.endsWith('.jpg') || l.endsWith('.jpeg') || l.endsWith('.gif');
    }).toList();
    files.sort((a, b) => b.statSync().modified.compareTo(a.statSync().modified));
    return files;
  }

  /// Pilih gambar dari HP lalu simpan sebagai stiker. Mengembalikan jumlah yang ditambahkan.
  static Future<int> importPicked() async {
    final res = await FilePicker.platform.pickFiles(type: FileType.image, allowMultiple: true);
    if (res == null) return 0;
    final d = await _dir();
    var n = 0;
    for (final f in res.files) {
      final path = f.path;
      if (path == null) continue;
      final name = path.split(Platform.pathSeparator).last;
      var dest = File('${d.path}/$name');
      var i = 1;
      while (await dest.exists()) {
        final dot = name.lastIndexOf('.');
        dest = File('${d.path}/${dot < 0 ? name : name.substring(0, dot)}_$i${dot < 0 ? '' : name.substring(dot)}');
        i++;
      }
      await File(path).copy(dest.path);
      n++;
    }
    return n;
  }

  static Future<void> remove(File f) async {
    try {
      await f.delete();
    } catch (_) {}
  }
}

const Map<String, List<String>> kEmojiGroups = {
  'Wajah': ['😀', '😁', '😂', '🤣', '😊', '😍', '😎', '🤩', '🥳', '😮', '😱', '😭', '😡', '🤔', '😴', '🤯', '😷', '🤕', '🥵', '🥶', '😬', '🙄', '😇', '😈', '🤡', '💀', '👻', '👽', '🤖', '💩'],
  'Tangan': ['👍', '👎', '👌', '✌️', '🤞', '🤝', '👏', '🙌', '🙏', '💪', '👆', '👇', '👈', '👉', '☝️', '✋', '🖐️', '🤙', '👊', '✊', '🫵', '🫶', '👀', '👁️'],
  'Simbol': ['⚠️', '❌', '✅', '❗', '❓', '‼️', '⭕', '🚫', '⛔', '✔️', '➕', '➖', '💯', '🔴', '🟠', '🟡', '🟢', '🔵', '🟣', '⚫', '⚪', '🟥', '🟧', '🟨', '🟩', '🟦', '🔺', '🔻', '🔶', '🔷'],
  'Panah': ['➡️', '⬅️', '⬆️', '⬇️', '↗️', '↘️', '↙️', '↖️', '↔️', '↕️', '🔄', '🔁', '↩️', '↪️', '⤴️', '⤵️', '🔝', '🔙', '🔜', '🔛'],
  'Angka': ['0️⃣', '1️⃣', '2️⃣', '3️⃣', '4️⃣', '5️⃣', '6️⃣', '7️⃣', '8️⃣', '9️⃣', '🔟', '🅰️', '🅱️', '🆗', '🆕', '🆓', '🆒', '🔠', '🔤', '#️⃣'],
  'Hati': ['❤️', '🧡', '💛', '💚', '💙', '💜', '🖤', '🤍', '🤎', '💔', '❣️', '💕', '💞', '💓', '💗', '💖', '💘', '💝', '⭐', '🌟', '✨', '💫', '🔥', '💥'],
  'Objek': ['🔧', '🛠️', '🔨', '⚙️', '🔩', '📦', '📌', '📍', '📷', '🎥', '📱', '💻', '🔍', '🔎', '💡', '🔋', '🔌', '🧰', '🪜', '🧱', '🪟', '🚪', '🔑', '🔒', '📏', '📐', '✂️', '📎', '🧪', '🧯'],
  'Alam': ['🌈', '☀️', '🌤️', '⛅', '☁️', '🌧️', '⛈️', '❄️', '💧', '🌊', '🌸', '🌹', '🌻', '🌴', '🌳', '🍀', '🍁', '🐶', '🐱', '🐭', '🦋', '🐝', '🐞', '🐢'],
  'Makanan': ['🍎', '🍌', '🍇', '🍉', '🍓', '🍍', '🥭', '🍔', '🍕', '🍟', '🌭', '🍗', '🍜', '🍚', '🍣', '🍩', '🍰', '🎂', '☕', '🍵', '🥤', '🍺', '🥗', '🌶️'],
  'Acara': ['🎉', '🎊', '🎁', '🎈', '🏆', '🥇', '🥈', '🥉', '🏅', '🎯', '🎬', '🎵', '🎶', '🔔', '📢', '🚩', '🏁', '🎀', '👑', '💎', '🛒', '💰', '🏠', '🚗'],
};

/// Pilihan stiker: Bentuk (vektor berwarna), Emoji (per kategori), dan stiker milik sendiri (impor).
class _StickerPicker extends StatefulWidget {
  final void Function(OverlayItem) onAdd;
  const _StickerPicker({required this.onAdd});
  @override
  State<_StickerPicker> createState() => _StickerPickerState();
}

class _StickerPickerState extends State<_StickerPicker> {
  String _tab = 'Bentuk'; // Bentuk, Emoji, Saya
  String _group = 'Wajah';
  Color _shapeColor = Colors.redAccent;
  List<File> _mine = [];

  @override
  void initState() {
    super.initState();
    _loadMine();
  }

  Future<void> _loadMine() async {
    final l = await StickerStore.list();
    if (mounted) setState(() => _mine = l);
  }

  @override
  Widget build(BuildContext context) {
    final tabs = ['Bentuk', 'Emoji', 'Saya'];
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
      SizedBox(
        height: 38,
        child: ListView(scrollDirection: Axis.horizontal, children: [
          for (final t in tabs)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(label: Text(t == 'Saya' ? 'Stiker saya (${_mine.length})' : t), selected: _tab == t, onSelected: (_) => setState(() => _tab = t)),
            ),
        ]),
      ),
      const SizedBox(height: 4),
      if (_tab == 'Bentuk') ...[
        SizedBox(
          height: 34,
          child: ListView(scrollDirection: Axis.horizontal, children: [
            for (final c in [Colors.redAccent, Colors.yellow, Colors.white, Colors.black, Colors.lightBlueAccent, Colors.lightGreenAccent, Colors.orange, Colors.pinkAccent, Colors.purpleAccent])
              GestureDetector(
                onTap: () => setState(() => _shapeColor = c),
                child: Container(
                  width: 28,
                  height: 28,
                  margin: const EdgeInsets.only(right: 10, top: 3),
                  decoration: BoxDecoration(color: c, shape: BoxShape.circle, border: Border.all(color: _shapeColor == c ? Colors.lightBlueAccent : Colors.white38, width: 3)),
                ),
              ),
          ]),
        ),
        SizedBox(
          height: 58,
          child: ListView(scrollDirection: Axis.horizontal, children: [
            for (final sh in kShapes)
              InkWell(
                onTap: () => widget.onAdd(OverlayItem(kind: 'shape', text: sh.$1, color: _shapeColor, size: .2)),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: CustomPaint(size: const Size(46, 46), painter: _ShapeThumb(sh.$1, _shapeColor)),
                ),
              ),
          ]),
        ),
      ],
      if (_tab == 'Emoji') ...[
        SizedBox(
          height: 36,
          child: ListView(scrollDirection: Axis.horizontal, children: [
            for (final g in kEmojiGroups.keys)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChoiceChip(visualDensity: VisualDensity.compact, label: Text(g), selected: _group == g, onSelected: (_) => setState(() => _group = g)),
              ),
          ]),
        ),
        SizedBox(
          height: 52,
          child: ListView(scrollDirection: Axis.horizontal, children: [
            for (final e in kEmojiGroups[_group]!)
              InkWell(
                onTap: () => widget.onAdd(OverlayItem(kind: 'sticker', text: e, size: .16)),
                child: Padding(padding: const EdgeInsets.symmetric(horizontal: 7), child: Center(child: Text(e, style: const TextStyle(fontSize: 30)))),
              ),
          ]),
        ),
      ],
      if (_tab == 'Saya')
        SizedBox(
          height: 66,
          child: ListView(scrollDirection: Axis.horizontal, children: [
            InkWell(
              onTap: () async {
                final n = await StickerStore.importPicked();
                await _loadMine();
                if (mounted && n > 0) {
                  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$n stiker diimpor.')));
                }
              },
              child: Container(
                width: 60,
                margin: const EdgeInsets.only(right: 8),
                decoration: BoxDecoration(color: Colors.white12, borderRadius: BorderRadius.circular(10), border: Border.all(color: Colors.white30)),
                child: const Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Icon(Icons.add_photo_alternate_outlined, color: Colors.white),
                  Text('Impor', style: TextStyle(color: Colors.white70, fontSize: 10)),
                ]),
              ),
            ),
            for (final f in _mine)
              GestureDetector(
                onTap: () async {
                  final im = await loadUiImage(f.path, maxWidth: 800);
                  if (im != null) widget.onAdd(OverlayItem(kind: 'logo', image: im, size: .28, opacity: 1));
                },
                onLongPress: () async {
                  final yes = await showDialog<bool>(
                    context: context,
                    builder: (ctx) => AlertDialog(
                      title: const Text('Hapus stiker ini?'),
                      actions: [
                        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('BATAL')),
                        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('HAPUS')),
                      ],
                    ),
                  );
                  if (yes == true) {
                    await StickerStore.remove(f);
                    await _loadMine();
                  }
                },
                child: Container(
                  width: 60,
                  margin: const EdgeInsets.only(right: 8),
                  decoration: BoxDecoration(color: Colors.white10, borderRadius: BorderRadius.circular(10)),
                  child: Padding(padding: const EdgeInsets.all(4), child: Image.file(f, fit: BoxFit.contain, cacheWidth: 160, errorBuilder: (_, __, ___) => const Icon(Icons.broken_image, color: Colors.white38))),
                ),
              ),
          ]),
        ),
      if (_tab == 'Saya' && _mine.isEmpty) const Text('Impor gambar PNG/WebP (transparan lebih bagus). Tekan lama untuk menghapus.', style: TextStyle(color: Colors.white38, fontSize: 10.5)),
    ]);
  }
}

class _ShapeThumb extends CustomPainter {
  final String id;
  final Color color;
  _ShapeThumb(this.id, this.color);
  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    _drawShape(canvas, id, size.width * .9, color);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _ShapeThumb old) => old.id != id || old.color != color;
}

const List<String> kStickers = [
  '⚠️', '❌', '✅', '❗', '❓', '🔴', '🟡', '🟢', '⭐', '👍', '👎', '💥',
  '🚫', '🔍', '🔧', '🛠️', '📦', '📌', '📷', '⏱️', '➡️', '⬅️', '⬆️', '⬇️',
  '1️⃣', '2️⃣', '3️⃣', '4️⃣', '5️⃣', '🧱', '💧', '🔥',
];

const List<Color> kOverlayColors = [Colors.white, Colors.yellow, Colors.redAccent, Colors.black, Colors.cyanAccent, Colors.lightGreenAccent];

/// Panel alat untuk teks / stiker / watermark (dipakai editor foto & video).
class OverlayPanel extends StatelessWidget {
  final String mode; // 'text' | 'sticker' | 'watermark'
  final List<OverlayItem> items;
  final int selected;
  final ValueChanged<int> onSelect;
  final VoidCallback onChanged;
  const OverlayPanel({super.key, required this.mode, required this.items, required this.selected, required this.onSelect, required this.onChanged});

  void _add(OverlayItem it) {
    items.add(it);
    onSelect(items.length - 1);
    onChanged();
  }

  Future<String?> _askText(BuildContext context, String title, String hint, {String initial = ''}) async {
    return showDialog<String>(
      context: context,
      builder: (_) => _TextDialog(title: title, hint: hint, initial: initial),
    );
  }

  String _stamp() {
    final n = DateTime.now();
    String t(int v) => v.toString().padLeft(2, '0');
    return '${t(n.day)}/${t(n.month)}/${n.year} ${t(n.hour)}:${t(n.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final sel = (selected >= 0 && selected < items.length) ? items[selected] : null;
    final children = <Widget>[];
    switch (mode) {
      case 'text':
        children.add(
          Row(children: [
            Expanded(
              child: FilledButton.icon(
                onPressed: () async {
                  final t = await _askText(context, 'Tambahkan teks', 'Contoh: RETAK / PECAH / PENYOK');
                  if (t == null || t.isEmpty) return;
                  _add(OverlayItem(kind: 'text', text: t, size: .08, color: Colors.white));
                },
                icon: const Icon(Icons.title),
                label: const Text('TAMBAH TEKS'),
              ),
            ),
            if (sel != null && sel.kind == 'text') ...[
              const SizedBox(width: 8),
              OutlinedButton.icon(
                onPressed: () async {
                  final t = await _askText(context, 'Ubah teks', '', initial: sel.text);
                  if (t == null || t.isEmpty) return;
                  sel.text = t;
                  onChanged();
                },
                icon: const Icon(Icons.edit, size: 18),
                label: const Text('UBAH'),
              ),
            ],
          ]),
        );
        break;
      case 'sticker':
        children.add(_StickerPicker(onAdd: _add));
        break;
      default:
        children.add(
          Wrap(spacing: 8, runSpacing: 6, children: [
            OutlinedButton.icon(
              onPressed: () async {
                final t = await _askText(context, 'Teks watermark', 'Contoh: Camera Dokumentasi', initial: 'Camera Dokumentasi');
                if (t == null || t.isEmpty) return;
                _add(OverlayItem(kind: 'watermark', text: t, size: .05, opacity: .65, pos: const Offset(.72, .94), bold: false));
              },
              icon: const Icon(Icons.branding_watermark, size: 18),
              label: const Text('TEKS'),
            ),
            OutlinedButton.icon(
              onPressed: () => _add(OverlayItem(kind: 'watermark', text: _stamp(), size: .045, opacity: .8, pos: const Offset(.72, .94), color: Colors.yellow)),
              icon: const Icon(Icons.schedule, size: 18),
              label: const Text('TANGGAL & JAM'),
            ),
            OutlinedButton.icon(
              onPressed: () async {
                final res = await FilePicker.platform.pickFiles(type: FileType.image);
                final path = res?.files.single.path;
                if (path == null) return;
                final im = await loadUiImage(path);
                if (im == null) return;
                _add(OverlayItem(kind: 'logo', image: im, size: .2, opacity: .7, pos: const Offset(.8, .88)));
              },
              icon: const Icon(Icons.image_outlined, size: 18),
              label: const Text('LOGO'),
            ),
          ]),
        );
    }
    if (sel != null) {
      children.add(const SizedBox(height: 4));
      children.add(
        Row(children: [
          const SizedBox(width: 58, child: Text('Ukuran', style: TextStyle(color: Colors.white70, fontSize: 12))),
          Expanded(
            child: Slider(
              value: sel.size.clamp(.02, .8).toDouble(),
              min: .02,
              max: .8,
              onChanged: (v) {
                sel.size = v;
                onChanged();
              },
            ),
          ),
          IconButton(
            tooltip: 'Hapus',
            onPressed: () {
              items.removeAt(selected);
              onSelect(-1);
              onChanged();
            },
            icon: const Icon(Icons.delete_outline, color: Colors.redAccent),
          ),
        ]),
      );
      if (sel.kind != 'sticker') {
        children.add(
          Row(children: [
            const SizedBox(width: 58, child: Text('Transp.', style: TextStyle(color: Colors.white70, fontSize: 12))),
            Expanded(
              child: Slider(
                value: sel.opacity.clamp(.1, 1.0).toDouble(),
                min: .1,
                max: 1,
                onChanged: (v) {
                  sel.opacity = v;
                  onChanged();
                },
              ),
            ),
            if (sel.image == null)
              for (final c in kOverlayColors.take(4))
                GestureDetector(
                  onTap: () {
                    sel.color = c;
                    onChanged();
                  },
                  child: Container(
                    width: 22,
                    height: 22,
                    margin: const EdgeInsets.only(left: 6),
                    decoration: BoxDecoration(color: c, shape: BoxShape.circle, border: Border.all(color: sel.color == c ? Colors.lightBlueAccent : Colors.white38, width: 2)),
                  ),
                ),
          ]),
        );
      }
    } else if (items.isNotEmpty) {
      children.add(const Padding(padding: EdgeInsets.only(top: 4), child: Text('Ketuk item pada gambar untuk memilih. Geser = pindah, cubit = ukuran & putar.', style: TextStyle(color: Colors.white54, fontSize: 11))));
    }
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: children);
  }
}

class _TextDialog extends StatefulWidget {
  final String title;
  final String hint;
  final String initial;
  const _TextDialog({required this.title, required this.hint, required this.initial});
  @override
  State<_TextDialog> createState() => _TextDialogState();
}

class _TextDialogState extends State<_TextDialog> {
  late final TextEditingController _c = TextEditingController(text: widget.initial);
  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(controller: _c, autofocus: true, keyboardType: TextInputType.text, decoration: InputDecoration(hintText: widget.hint)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('BATAL')),
        FilledButton(onPressed: () => Navigator.pop(context, _c.text.trim()), child: const Text('OK')),
      ],
    );
  }
}
