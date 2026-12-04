import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:video_player/video_player.dart';

import 'editor_common.dart';
import 'print_page.dart';

// ───────────────────────── Util ─────────────────────────

String _stamp() {
  final n = DateTime.now();
  String t(int v) => v.toString().padLeft(2, '0');
  return '${n.year}${t(n.month)}${t(n.day)}_${t(n.hour)}${t(n.minute)}${t(n.second)}';
}

Future<File> _uniqueIn(Directory dir, String stem, String ext) async {
  var f = File('${dir.path}/$stem.$ext');
  var i = 1;
  while (await f.exists()) {
    f = File('${dir.path}/${stem}_$i.$ext');
    i++;
  }
  return f;
}

/// Pilih foto dari aplikasi atau dari Galeri Android.
Future<List<File>> pickPhotos(BuildContext context, Future<List<File>> Function() loadMedia, {List<File> exclude = const []}) async {
  final src = await showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(leading: const Icon(Icons.photo_camera_back_outlined), title: const Text('Foto Cam Dat'), onTap: () => Navigator.pop(ctx, 'app')),
        ListTile(leading: const Icon(Icons.phone_android), title: const Text('Galeri Android'), onTap: () => Navigator.pop(ctx, 'device')),
      ]),
    ),
  );
  if (src == null || !context.mounted) return [];
  if (src == 'device') {
    final res = await FilePicker.platform.pickFiles(type: FileType.image, allowMultiple: true);
    if (res == null) return [];
    return [for (final f in res.files) if (f.path != null) File(f.path!)];
  }
  final all = await loadMedia();
  if (!context.mounted) return [];
  final have = exclude.map((f) => f.path).toSet();
  final candidates = all.where((f) => isImagePath(f.path) && !have.contains(f.path)).toList()..sort((a, b) => naturalCompare(fileNameOf(a), fileNameOf(b)));
  if (candidates.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Tidak ada foto lain di aplikasi.')));
    return [];
  }
  final picked = await showModalBottomSheet<List<File>>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (_) => AddPhotosSheet(candidates: candidates),
  );
  return picked ?? [];
}

Future<List<File>> pickVideos(BuildContext context, Future<List<File>> Function() loadMedia) async {
  final src = await showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(leading: const Icon(Icons.videocam_outlined), title: const Text('Video Cam Dat'), onTap: () => Navigator.pop(ctx, 'app')),
        ListTile(leading: const Icon(Icons.phone_android), title: const Text('Galeri Android'), onTap: () => Navigator.pop(ctx, 'device')),
      ]),
    ),
  );
  if (src == null || !context.mounted) return [];
  if (src == 'device') {
    final res = await FilePicker.platform.pickFiles(type: FileType.video, allowMultiple: true);
    if (res == null) return [];
    return [for (final f in res.files) if (f.path != null) File(f.path!)];
  }
  final all = (await loadMedia()).where((f) => isVideoPath(f.path)).toList()..sort((a, b) => naturalCompare(fileNameOf(a), fileNameOf(b)));
  if (!context.mounted) return [];
  if (all.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Belum ada video di aplikasi.')));
    return [];
  }
  final chosen = <File>[];
  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setD) => AlertDialog(
        title: const Text('Pilih video'),
        content: SizedBox(
          width: double.maxFinite,
          child: ListView(shrinkWrap: true, children: [
            for (final f in all)
              CheckboxListTile(
                dense: true,
                value: chosen.contains(f),
                title: Text(fileNameOf(f), maxLines: 1, overflow: TextOverflow.ellipsis),
                onChanged: (v) => setD(() => v == true ? chosen.add(f) : chosen.remove(f)),
              ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('SELESAI')),
        ],
      ),
    ),
  );
  return chosen;
}

Future<String?> pickMusic() async {
  final res = await FilePicker.platform.pickFiles(type: FileType.audio);
  return res?.files.single.path;
}

Future<ui.Image> _decodeUi(File f, int maxSide) async {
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
  final fr = await codec.getNextFrame();
  d.dispose();
  codec.dispose();
  return fr.image;
}

class _BusyOverlay extends StatelessWidget {
  final String text;
  final double? value;
  const _BusyOverlay({required this.text, this.value});
  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: ColoredBox(
        color: const Color(0xCC000000),
        child: Center(
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(22),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                SizedBox(width: 220, child: LinearProgressIndicator(value: value)),
                const SizedBox(height: 14),
                Text(text),
                const SizedBox(height: 4),
                const Text('Jangan tutup aplikasi', style: TextStyle(fontSize: 12, color: Colors.black54)),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

// ───────────────────────── Halaman menu Studio ─────────────────────────

class StudioPage extends StatelessWidget {
  final Future<List<File>> Function() loadMedia;
  final Future<Directory> Function() saveDir;
  const StudioPage({super.key, required this.loadMedia, required this.saveDir});

  Widget _tile(BuildContext context, IconData icon, Color color, String title, String sub, Future<void> Function() onTap) {
    return Card(
      margin: const EdgeInsets.fromLTRB(14, 8, 14, 0),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        leading: CircleAvatar(radius: 26, backgroundColor: color, child: Icon(icon, color: Colors.white, size: 28)),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w800)),
        subtitle: Text(sub),
        trailing: const Icon(Icons.chevron_right),
        onTap: onTap,
      ),
    );
  }

  Future<void> _go(BuildContext context, Widget Function(List<File>, Directory) build, {bool video = false}) async {
    final files = video ? await pickVideos(context, loadMedia) : await pickPhotos(context, loadMedia);
    if (files.isEmpty || !context.mounted) return;
    final dir = await saveDir();
    if (!context.mounted) return;
    await Navigator.push(context, MaterialPageRoute(builder: (_) => build(files, dir)));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('STUDIO KREATIF', style: TextStyle(fontWeight: FontWeight.w800))),
      body: ListView(children: [
        _tile(context, Icons.grid_view_rounded, Colors.deepPurple, 'Kolase / Grid Foto', '2–9 foto dalam satu gambar, atur layout, jarak, sudut, warna latar', () => _go(context, (f, d) => CollagePage(files: f, saveDir: d, loadMedia: loadMedia))),
        _tile(context, Icons.slideshow_rounded, Colors.indigo, 'Slideshow Video', 'Foto jadi video MP4 dengan efek slide & zoom', () => _go(context, (f, d) => SlideshowPage(files: f, saveDir: d, loadMedia: loadMedia, gif: false))),
        _tile(context, Icons.gif_box_rounded, Colors.pink, 'GIF Animasi', 'Buat GIF bergerak dari beberapa foto', () => _go(context, (f, d) => SlideshowPage(files: f, saveDir: d, loadMedia: loadMedia, gif: true))),
        _tile(context, Icons.animation_rounded, Colors.orange, 'GIF dari Video', 'Potong bagian video menjadi GIF', () async {
          final vids = await pickVideos(context, loadMedia);
          if (vids.isEmpty || !context.mounted) return;
          final dir = await saveDir();
          if (!context.mounted) return;
          await Navigator.push(context, MaterialPageRoute(builder: (_) => VideoGifPage(file: vids.first, saveDir: dir)));
        }),
        _tile(context, Icons.video_library_rounded, Colors.teal, 'Gabung Video', 'Satukan beberapa video menjadi satu', () => _go(context, (f, d) => MergeVideosPage(files: f, saveDir: d, loadMedia: loadMedia), video: true)),
        const Padding(
          padding: EdgeInsets.all(18),
          child: Text('Hasil disimpan di folder penyimpanan aplikasi (sesuai pengaturan lokasi penyimpanan).', style: TextStyle(color: Colors.black54, fontSize: 12)),
        ),
      ]),
    );
  }
}

// ───────────────────────── Kolase ─────────────────────────

class _Layout {
  final List<int> rows;
  final bool vertical;
  const _Layout(this.rows, [this.vertical = false]);
  List<Rect> rects() {
    final out = <Rect>[];
    final r = rows.length;
    for (var i = 0; i < r; i++) {
      final c = rows[i];
      for (var k = 0; k < c; k++) {
        out.add(vertical ? Rect.fromLTWH(i / r, k / c, 1 / r, 1 / c) : Rect.fromLTWH(k / c, i / r, 1 / c, 1 / r));
      }
    }
    return out;
  }
}

const Map<int, List<_Layout>> _layouts = {
  1: [_Layout([1])],
  2: [_Layout([2]), _Layout([2], true)],
  3: [_Layout([3]), _Layout([3], true), _Layout([1, 2]), _Layout([2, 1]), _Layout([1, 2], true), _Layout([2, 1], true)],
  4: [_Layout([2, 2]), _Layout([1, 3]), _Layout([3, 1]), _Layout([4]), _Layout([4], true), _Layout([1, 3], true)],
  5: [_Layout([2, 3]), _Layout([3, 2]), _Layout([1, 2, 2]), _Layout([2, 1, 2]), _Layout([1, 4]), _Layout([2, 3], true)],
  6: [_Layout([3, 3]), _Layout([2, 2, 2]), _Layout([2, 4]), _Layout([1, 2, 3]), _Layout([3, 2, 1]), _Layout([3, 3], true)],
  7: [_Layout([3, 4]), _Layout([2, 3, 2]), _Layout([1, 3, 3]), _Layout([4, 3])],
  8: [_Layout([4, 4]), _Layout([3, 2, 3]), _Layout([2, 3, 3]), _Layout([4, 4], true)],
  9: [_Layout([3, 3, 3]), _Layout([4, 5]), _Layout([2, 3, 4]), _Layout([3, 3, 3], true)],
};

class _CellAdj {
  double scale = 1;
  double dx = 0;
  double dy = 0;
}

class CollagePage extends StatefulWidget {
  final List<File> files;
  final Directory saveDir;
  final Future<List<File>> Function() loadMedia;
  const CollagePage({super.key, required this.files, required this.saveDir, required this.loadMedia});
  @override
  State<CollagePage> createState() => _CollagePageState();
}

class _CollagePageState extends State<CollagePage> {
  late List<File> _files;
  late List<_CellAdj> _adj;
  int _layout = 0;
  double _gap = .012;
  double _radius = .02;
  Color _bg = Colors.white;
  double _aspect = 1;
  int _selCell = -1;
  bool _saving = false;
  double _baseScale = 1;

  @override
  void initState() {
    super.initState();
    _files = widget.files.take(9).toList();
    _adj = List.generate(_files.length, (_) => _CellAdj());
  }

  List<_Layout> get _options => _layouts[_files.length.clamp(1, 9).toInt()]!;

  Future<void> _add() async {
    if (_files.length >= 9) {
      _toast('Maksimal 9 foto.');
      return;
    }
    final more = await pickPhotos(context, widget.loadMedia, exclude: _files);
    if (more.isEmpty) return;
    setState(() {
      for (final f in more) {
        if (_files.length < 9) {
          _files.add(f);
          _adj.add(_CellAdj());
        }
      }
      _layout = 0;
      _selCell = -1;
    });
  }

  void _removeSel() {
    if (_selCell < 0 || _files.length <= 1) return;
    setState(() {
      _files.removeAt(_selCell);
      _adj.removeAt(_selCell);
      _selCell = -1;
      _layout = 0;
    });
  }

  void _toast(String t) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(t)));
  }

  Rect _cellRect(Rect unit, Size size) {
    final gap = _gap * size.width;
    return Rect.fromLTWH(unit.left * size.width, unit.top * size.height, unit.width * size.width, unit.height * size.height).deflate(gap / 2);
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      const longSide = 2048.0;
      final size = _aspect >= 1 ? Size(longSide, longSide / _aspect) : Size(longSide * _aspect, longSide);
      final rec = ui.PictureRecorder();
      final canvas = Canvas(rec, Offset.zero & size);
      canvas.drawRect(Offset.zero & size, Paint()..color = _bg);
      final rects = _options[_layout.clamp(0, _options.length - 1).toInt()].rects();
      for (var i = 0; i < _files.length && i < rects.length; i++) {
        final cell = _cellRect(rects[i], size);
        final im = await _decodeUi(_files[i], 1800);
        final a = _adj[i];
        final s = math.max(cell.width / im.width, cell.height / im.height) * a.scale;
        final dw = im.width * s;
        final dh = im.height * s;
        final left = cell.center.dx - dw / 2 + a.dx * cell.width;
        final top = cell.center.dy - dh / 2 + a.dy * cell.height;
        canvas.save();
        canvas.clipRRect(RRect.fromRectAndRadius(cell, Radius.circular(_radius * size.shortestSide)));
        canvas.drawImageRect(im, Rect.fromLTWH(0, 0, im.width.toDouble(), im.height.toDouble()), Rect.fromLTWH(left, top, dw, dh), Paint()..filterQuality = FilterQuality.high);
        canvas.restore();
        im.dispose();
      }
      final w = size.width.round();
      final h = size.height.round();
      final pic = rec.endRecording();
      final out = await pic.toImage(w, h);
      final bd = await out.toByteData(format: ui.ImageByteFormat.rawRgba);
      out.dispose();
      pic.dispose();
      if (bd == null) throw Exception('Gagal merender kolase');
      final jpg = await encodeRgbaToJpeg(bd.buffer.asUint8List(bd.offsetInBytes, bd.lengthInBytes), w, h, 94);
      final target = await _uniqueIn(widget.saveDir, 'Kolase_${_stamp()}', 'jpg');
      await target.writeAsBytes(jpg, flush: true);
      await scanMediaPaths([target.path]);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Kolase tersimpan: ${fileNameOf(target)}')));
        Navigator.pop(context, true);
      }
    } catch (e) {
      _toast('Gagal menyimpan kolase: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _preview() {
    final rects = _options[_layout.clamp(0, _options.length - 1).toInt()].rects();
    return AspectRatio(
      aspectRatio: _aspect,
      child: LayoutBuilder(builder: (ctx, c) {
        final size = Size(c.maxWidth, c.maxHeight);
        return Container(
          color: _bg,
          child: Stack(children: [
            for (var i = 0; i < _files.length && i < rects.length; i++) _cell(i, _cellRect(rects[i], size), size),
          ]),
        );
      }),
    );
  }

  Widget _cell(int i, Rect r, Size size) {
    final a = _adj[i];
    final sel = _selCell == i;
    return Positioned.fromRect(
      rect: r,
      child: GestureDetector(
        onTap: () => setState(() {
          if (_selCell < 0) {
            _selCell = i;
          } else if (_selCell == i) {
            _selCell = -1;
          } else {
            final j = _selCell;
            final tf = _files[i];
            _files[i] = _files[j];
            _files[j] = tf;
            final ta = _adj[i];
            _adj[i] = _adj[j];
            _adj[j] = ta;
            _selCell = -1;
          }
        }),
        onScaleStart: (_) => _baseScale = a.scale,
        onScaleUpdate: (d) => setState(() {
          a.scale = (_baseScale * d.scale).clamp(1.0, 4.0).toDouble();
          final lim = (a.scale - 1) / 2 + .02;
          a.dx = (a.dx + d.focalPointDelta.dx / r.width).clamp(-lim, lim).toDouble();
          a.dy = (a.dy + d.focalPointDelta.dy / r.height).clamp(-lim, lim).toDouble();
        }),
        child: Container(
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(_radius * size.shortestSide), border: sel ? Border.all(color: Colors.lightBlueAccent, width: 3) : null),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(_radius * size.shortestSide),
            child: Transform.translate(
              offset: Offset(a.dx * r.width, a.dy * r.height),
              child: Transform.scale(
                scale: a.scale,
                child: Image.file(_files[i], fit: BoxFit.cover, width: r.width, height: r.height, cacheWidth: 900, errorBuilder: (_, __, ___) => const ColoredBox(color: Colors.black12)),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final aspects = <(String, double)>[('1:1', 1), ('4:5', 4 / 5), ('3:4', 3 / 4), ('9:16', 9 / 16), ('4:3', 4 / 3), ('16:9', 16 / 9)];
    final colors = [Colors.white, Colors.black, const Color(0xFFEDEDED), const Color(0xFFDB1B1B), const Color(0xFF1E5BD8), const Color(0xFFFFE082), const Color(0xFF2E9E4F)];
    return Scaffold(
      appBar: AppBar(
        title: const Text('KOLASE FOTO', style: TextStyle(fontWeight: FontWeight.w800)),
        actions: [IconButton(tooltip: 'Simpan', onPressed: _saving ? null : _save, icon: const Icon(Icons.save_outlined))],
      ),
      body: Stack(children: [
        Column(children: [
          Expanded(
            child: Container(
              color: const Color(0xFFD7DADF),
              padding: const EdgeInsets.all(12),
              child: Center(child: _preview()),
            ),
          ),
          Container(
            color: Colors.white,
            padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
            child: SafeArea(
              top: false,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .36),
                child: SingleChildScrollView(
                  child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                    SizedBox(
                      height: 54,
                      child: ListView(scrollDirection: Axis.horizontal, children: [
                        for (var i = 0; i < _options.length; i++)
                          GestureDetector(
                            onTap: () => setState(() => _layout = i),
                            child: Container(
                              width: 46,
                              height: 46,
                              margin: const EdgeInsets.only(right: 8, top: 4),
                              decoration: BoxDecoration(border: Border.all(color: _layout == i ? Colors.blue : Colors.black26, width: _layout == i ? 3 : 1), borderRadius: BorderRadius.circular(8)),
                              child: CustomPaint(painter: _LayoutThumb(_options[i])),
                            ),
                          ),
                      ]),
                    ),
                    SizedBox(
                      height: 40,
                      child: ListView(scrollDirection: Axis.horizontal, children: [
                        for (final a in aspects)
                          Padding(padding: const EdgeInsets.only(right: 8), child: ChoiceChip(label: Text(a.$1), selected: _aspect == a.$2, onSelected: (_) => setState(() => _aspect = a.$2))),
                      ]),
                    ),
                    Row(children: [
                      const SizedBox(width: 58, child: Text('Jarak', style: TextStyle(fontSize: 12))),
                      Expanded(child: Slider(value: _gap, min: 0, max: .05, onChanged: (v) => setState(() => _gap = v))),
                    ]),
                    Row(children: [
                      const SizedBox(width: 58, child: Text('Sudut', style: TextStyle(fontSize: 12))),
                      Expanded(child: Slider(value: _radius, min: 0, max: .1, onChanged: (v) => setState(() => _radius = v))),
                    ]),
                    SizedBox(
                      height: 40,
                      child: ListView(scrollDirection: Axis.horizontal, children: [
                        for (final c in colors)
                          GestureDetector(
                            onTap: () => setState(() => _bg = c),
                            child: Container(
                              width: 30,
                              height: 30,
                              margin: const EdgeInsets.only(right: 10, top: 4),
                              decoration: BoxDecoration(color: c, shape: BoxShape.circle, border: Border.all(color: _bg == c ? Colors.blue : Colors.black26, width: _bg == c ? 3 : 1)),
                            ),
                          ),
                      ]),
                    ),
                    Row(children: [
                      OutlinedButton.icon(onPressed: _add, icon: const Icon(Icons.add_photo_alternate_outlined, size: 18), label: const Text('TAMBAH')),
                      const SizedBox(width: 8),
                      OutlinedButton.icon(onPressed: _selCell >= 0 && _files.length > 1 ? _removeSel : null, icon: const Icon(Icons.delete_outline, size: 18), label: const Text('HAPUS')),
                    ]),
                    const Padding(
                      padding: EdgeInsets.only(top: 4),
                      child: Text('Ketuk satu foto lalu foto lain untuk menukar posisi. Cubit & geser pada foto untuk zoom.', style: TextStyle(fontSize: 11, color: Colors.black54)),
                    ),
                  ]),
                ),
              ),
            ),
          ),
        ]),
        if (_saving) const _BusyOverlay(text: 'Membuat kolase...'),
      ]),
    );
  }
}

class _LayoutThumb extends CustomPainter {
  final _Layout l;
  _LayoutThumb(this.l);
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()..color = Colors.blueGrey;
    for (final r in l.rects()) {
      canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(r.left * size.width, r.top * size.height, r.width * size.width, r.height * size.height).deflate(2), const Radius.circular(2)), p);
    }
  }

  @override
  bool shouldRepaint(covariant _LayoutThumb old) => old.l != l;
}

// ───────────────────────── Slideshow & GIF ─────────────────────────

const List<(String, String)> _transitions = [
  ('random', 'Acak'),
  ('fade', 'Fade'),
  ('slideLeft', 'Geser kiri'),
  ('slideRight', 'Geser kanan'),
  ('slideUp', 'Geser atas'),
  ('slideDown', 'Geser bawah'),
  ('zoomIn', 'Zoom masuk'),
  ('zoomOut', 'Zoom keluar'),
  ('wipe', 'Tirai'),
  ('circle', 'Lingkaran'),
  ('blinds', 'Jendela'),
  ('flip', 'Balik'),
  ('spin', 'Putar'),
];

class SlideshowPage extends StatefulWidget {
  final List<File> files;
  final Directory saveDir;
  final Future<List<File>> Function() loadMedia;
  final bool gif;
  const SlideshowPage({super.key, required this.files, required this.saveDir, required this.loadMedia, required this.gif});
  @override
  State<SlideshowPage> createState() => _SlideshowPageState();
}

class _SlideshowPageState extends State<SlideshowPage> {
  late List<File> _files;
  late bool _gif;
  double _slideSec = 3;
  double _transSec = .8;
  String _transition = 'fade';
  bool _kenBurns = true;
  bool _cover = true;
  int _aspectIdx = 0;
  int _quality = 1;
  Color _bg = Colors.black;
  String? _music;
  bool _busy = false;
  double _progress = 0;

  @override
  void initState() {
    super.initState();
    _files = widget.files.where((f) => isImagePath(f.path)).toList();
    _gif = widget.gif;
    if (_gif) {
      _slideSec = 1.2;
      _transSec = .4;
      _quality = 0;
    }
  }

  static const _aspects = <(String, double)>[('16:9', 16 / 9), ('9:16', 9 / 16), ('1:1', 1), ('4:3', 4 / 3), ('3:4', 3 / 4)];

  int get _long {
    if (_gif) return const [360, 480, 640][_quality];
    return const [854, 1280, 1920][_quality];
  }

  Size get _outSize {
    final a = _aspects[_aspectIdx].$2;
    final l = _long.toDouble();
    var w = a >= 1 ? l : l * a;
    var h = a >= 1 ? l / a : l;
    int even(double v) => math.max(2, (v / 2).round() * 2);
    return Size(even(w).toDouble(), even(h).toDouble());
  }

  void _toast(String t) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(t)));
  }

  Future<void> _add() async {
    final more = await pickPhotos(context, widget.loadMedia, exclude: _files);
    if (more.isEmpty) return;
    setState(() => _files.addAll(more.where((f) => isImagePath(f.path))));
  }

  Future<void> _make() async {
    if (_busy) return;
    if (_files.length < 2) {
      _toast('Pilih minimal 2 foto.');
      return;
    }
    final fps = _gif ? 10 : 30;
    final totalSec = _files.length * _slideSec;
    if (_gif && totalSec > 30) {
      _toast('GIF terlalu panjang (${totalSec.round()} dtk). Kurangi foto atau durasi per foto (maks. 30 dtk).');
      return;
    }
    setState(() {
      _busy = true;
      _progress = 0;
    });
    Timer? poll;
    try {
      final ext = _gif ? 'gif' : 'mp4';
      final target = await _uniqueIn(widget.saveDir, '${_gif ? 'GIF' : 'Slide'}_${_stamp()}', ext);
      final withMusic = !_gif && _music != null;
      var phase = 0; // 0 = membuat slideshow, 1 = memasang musik
      poll = Timer.periodic(const Duration(milliseconds: 500), (_) async {
        try {
          final p = await kEditChannel.invokeMethod<int>(phase == 0 ? 'makeProgress' : 'editProgress');
          if (mounted && p != null && p >= 0) setState(() => _progress = withMusic ? (phase == 0 ? p / 100 * .8 : .8 + p / 100 * .2) : p / 100);
        } catch (_) {}
      });
      final size = _outSize;
      final videoOut = withMusic ? '${(await getTemporaryDirectory()).path}/slide_${_stamp()}.mp4' : target.path;
      await kEditChannel.invokeMethod<String>('makeSlideshow', <String, dynamic>{
        'images': [for (final f in _files) f.path],
        'dest': videoOut,
        'format': ext,
        'width': size.width.round(),
        'height': size.height.round(),
        'fps': fps,
        'slideSec': _slideSec,
        'transSec': _transSec,
        'transition': _transition,
        'kenBurns': _kenBurns,
        'fit': _cover ? 'cover' : 'contain',
        'bg': _bg.toARGB32(),
      });
      if (withMusic) {
        phase = 1;
        await kEditChannel.invokeMethod<String>('addMusic', <String, dynamic>{
          'video': videoOut,
          'music': _music,
          'dest': target.path,
          'keepVideoAudio': false,
        });
        try {
          await File(videoOut).delete();
        } catch (_) {}
      }
      poll.cancel();
      await scanMediaPaths([target.path]);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${_gif ? 'GIF' : 'Video'} tersimpan: ${fileNameOf(target)}')));
        Navigator.pop(context, true);
      }
    } on PlatformException catch (e) {
      _toast('Gagal membuat: ${e.message ?? e.code}');
    } catch (e) {
      _toast('Gagal membuat: $e');
    } finally {
      poll?.cancel();
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final total = _files.length * _slideSec;
    return Scaffold(
      appBar: AppBar(title: Text(_gif ? 'GIF ANIMASI' : 'SLIDESHOW VIDEO', style: const TextStyle(fontWeight: FontWeight.w800))),
      body: Stack(children: [
        ListView(padding: const EdgeInsets.fromLTRB(12, 8, 12, 24), children: [
          const Text('Urutan foto (tahan & geser untuk mengubah)', style: TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          SizedBox(
            height: 92,
            child: ReorderableListView.builder(
              scrollDirection: Axis.horizontal,
              buildDefaultDragHandles: true,
              itemCount: _files.length,
              onReorder: (a, b) => setState(() {
                if (b > a) b--;
                final f = _files.removeAt(a);
                _files.insert(b, f);
              }),
              itemBuilder: (_, i) => Container(
                key: ValueKey(_files[i].path),
                width: 86,
                margin: const EdgeInsets.only(right: 8),
                child: Stack(children: [
                  Positioned.fill(child: ClipRRect(borderRadius: BorderRadius.circular(8), child: Image.file(_files[i], fit: BoxFit.cover, cacheWidth: 220))),
                  Positioned(left: 4, top: 4, child: CircleAvatar(radius: 10, backgroundColor: Colors.black54, child: Text('${i + 1}', style: const TextStyle(fontSize: 11, color: Colors.white)))),
                  Positioned(
                    right: 0,
                    top: 0,
                    child: InkWell(
                      onTap: () => setState(() => _files.removeAt(i)),
                      child: const CircleAvatar(radius: 11, backgroundColor: Colors.black54, child: Icon(Icons.close, size: 14, color: Colors.white)),
                    ),
                  ),
                ]),
              ),
            ),
          ),
          Align(alignment: Alignment.centerLeft, child: TextButton.icon(onPressed: _add, icon: const Icon(Icons.add), label: const Text('TAMBAH FOTO'))),
          const Divider(),
          const Text('Efek transisi (slide)', style: TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          Wrap(spacing: 8, runSpacing: 4, children: [
            for (final t in _transitions) ChoiceChip(label: Text(t.$2), selected: _transition == t.$1, onSelected: (_) => setState(() => _transition = t.$1)),
          ]),
          Row(children: [
            const SizedBox(width: 120, child: Text('Durasi per foto')),
            Expanded(child: Slider(value: _slideSec, min: .6, max: 8, divisions: 74, label: '${_slideSec.toStringAsFixed(1)} dtk', onChanged: (v) => setState(() => _slideSec = v))),
            Text('${_slideSec.toStringAsFixed(1)}s'),
          ]),
          Row(children: [
            const SizedBox(width: 120, child: Text('Durasi transisi')),
            Expanded(child: Slider(value: _transSec.clamp(0.0, _slideSec * .8).toDouble(), min: 0, max: math.max(.2, _slideSec * .8), onChanged: (v) => setState(() => _transSec = v))),
            Text('${_transSec.toStringAsFixed(1)}s'),
          ]),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Animasi zoom perlahan (Ken Burns)'),
            value: _kenBurns,
            onChanged: (v) => setState(() => _kenBurns = v),
          ),
          const Divider(),
          const Text('Ukuran & tampilan', style: TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          Wrap(spacing: 8, children: [
            for (var i = 0; i < _aspects.length; i++) ChoiceChip(label: Text(_aspects[i].$1), selected: _aspectIdx == i, onSelected: (_) => setState(() => _aspectIdx = i)),
          ]),
          const SizedBox(height: 6),
          Wrap(spacing: 8, children: [
            for (var i = 0; i < 3; i++)
              ChoiceChip(
                label: Text(_gif ? '${const [360, 480, 640][i]} px' : const ['480p', '720p', '1080p'][i]),
                selected: _quality == i,
                onSelected: (_) => setState(() => _quality = i),
              ),
            ChoiceChip(label: const Text('Isi penuh'), selected: _cover, onSelected: (_) => setState(() => _cover = true)),
            ChoiceChip(label: const Text('Foto utuh'), selected: !_cover, onSelected: (_) => setState(() => _cover = false)),
          ]),
          if (!_cover)
            SizedBox(
              height: 44,
              child: ListView(scrollDirection: Axis.horizontal, children: [
                for (final c in [Colors.black, Colors.white, const Color(0xFF222222), const Color(0xFFDB1B1B), const Color(0xFF1E5BD8)])
                  GestureDetector(
                    onTap: () => setState(() => _bg = c),
                    child: Container(
                      width: 30,
                      height: 30,
                      margin: const EdgeInsets.only(right: 10, top: 8),
                      decoration: BoxDecoration(color: c, shape: BoxShape.circle, border: Border.all(color: _bg == c ? Colors.blue : Colors.black26, width: _bg == c ? 3 : 1)),
                    ),
                  ),
              ]),
            ),
          if (!_gif) ...[
            const Divider(),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.music_note),
              title: Text(_music == null ? 'Tambah musik latar' : _music!.split(Platform.pathSeparator).last, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(_music == null ? 'Pilih lagu dari HP (MP3/AAC/M4A). Dipotong sesuai durasi video.' : 'Ketuk untuk mengganti'),
              trailing: _music == null ? null : IconButton(icon: const Icon(Icons.close), onPressed: () => setState(() => _music = null)),
              onTap: () async {
                final m = await pickMusic();
                if (m != null) setState(() => _music = m);
              },
            ),
          ],
          const SizedBox(height: 10),
          Text('${_files.length} foto • ${total.toStringAsFixed(1)} detik • ${_outSize.width.round()}×${_outSize.height.round()}', style: const TextStyle(color: Colors.black54)),
          const SizedBox(height: 10),
          FilledButton.icon(
            onPressed: _busy ? null : _make,
            icon: Icon(_gif ? Icons.gif_box : Icons.movie_creation_outlined),
            label: Text(_gif ? 'BUAT GIF' : 'BUAT VIDEO SLIDESHOW'),
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
          ),
          if (!_gif && _music == null) const Padding(padding: EdgeInsets.only(top: 6), child: Text('Tanpa musik, video dibuat tanpa suara.', style: TextStyle(fontSize: 11, color: Colors.black54))),
        ]),
        if (_busy) _BusyOverlay(text: 'Membuat ${_gif ? 'GIF' : 'video'}... ${(_progress * 100).round()}%', value: _progress > 0 ? _progress : null),
      ]),
    );
  }
}

// ───────────────────────── Gabung video ─────────────────────────

class MergeVideosPage extends StatefulWidget {
  final List<File> files;
  final Directory saveDir;
  final Future<List<File>> Function() loadMedia;
  const MergeVideosPage({super.key, required this.files, required this.saveDir, required this.loadMedia});
  @override
  State<MergeVideosPage> createState() => _MergeVideosPageState();
}

class _MergeVideosPageState extends State<MergeVideosPage> {
  late List<File> _files;
  int _quality = 1;
  bool _mute = false;
  String? _music;
  List<bool> _audio = const [];
  bool _busy = false;
  double _progress = 0;

  @override
  void initState() {
    super.initState();
    _files = [...widget.files];
    _checkAudio();
  }

  Future<void> _checkAudio() async {
    try {
      final r = await kEditChannel.invokeMethod<List<dynamic>>('hasAudio', <String, dynamic>{'paths': [for (final f in _files) f.path]});
      if (mounted && r != null) setState(() => _audio = [for (final v in r) v == true]);
    } catch (_) {}
  }

  bool get _mixed => _audio.contains(true) && _audio.contains(false);

  void _toast(String t) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(t)));
  }

  Future<void> _add() async {
    final more = await pickVideos(context, widget.loadMedia);
    if (more.isEmpty) return;
    setState(() {
      for (final f in more) {
        if (!_files.any((x) => x.path == f.path)) _files.add(f);
      }
    });
    _checkAudio();
  }

  Future<void> _merge() async {
    if (_busy) return;
    if (_files.length < 2) {
      _toast('Pilih minimal 2 video.');
      return;
    }
    setState(() {
      _busy = true;
      _progress = 0;
    });
    Timer? poll;
    try {
      final target = await _uniqueIn(widget.saveDir, 'Gabungan_${_stamp()}', 'mp4');
      poll = Timer.periodic(const Duration(milliseconds: 500), (_) async {
        try {
          final p = await kEditChannel.invokeMethod<int>('editProgress');
          if (mounted && p != null && p >= 0) setState(() => _progress = p / 100);
        } catch (_) {}
      });
      await kEditChannel.invokeMethod<String>('mergeVideos', <String, dynamic>{
        'paths': [for (final f in _files) f.path],
        'dest': target.path,
        'maxSide': const [854, 1280, 1920, 4096][_quality],
        'mute': _mute,
        'music': _music,
      });
      poll.cancel();
      await scanMediaPaths([target.path]);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Video gabungan tersimpan: ${fileNameOf(target)}')));
        Navigator.pop(context, true);
      }
    } on PlatformException catch (e) {
      _toast('Gagal menggabungkan: ${e.message ?? e.code}');
    } catch (e) {
      _toast('Gagal menggabungkan: $e');
    } finally {
      poll?.cancel();
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('GABUNG VIDEO', style: TextStyle(fontWeight: FontWeight.w800))),
      body: Stack(children: [
        Column(children: [
          Expanded(
            child: ReorderableListView.builder(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
              itemCount: _files.length,
              onReorder: (a, b) => setState(() {
                if (b > a) b--;
                final f = _files.removeAt(a);
                _files.insert(b, f);
              }),
              itemBuilder: (_, i) => Card(
                key: ValueKey(_files[i].path),
                child: ListTile(
                  leading: CircleAvatar(child: Text('${i + 1}')),
                  title: Text(fileNameOf(_files[i]), maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text('${(_files[i].lengthSync() / 1048576).toStringAsFixed(1)} MB'),
                  trailing: IconButton(icon: const Icon(Icons.close), onPressed: () => setState(() => _files.removeAt(i))),
                ),
              ),
            ),
          ),
          Container(
            color: Colors.white,
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
            child: SafeArea(
              top: false,
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  OutlinedButton.icon(onPressed: _add, icon: const Icon(Icons.add), label: const Text('TAMBAH VIDEO')),
                  const Spacer(),
                  const Text('Tahan & geser untuk urutan', style: TextStyle(fontSize: 11, color: Colors.black54)),
                ]),
                Wrap(spacing: 8, children: [
                  for (var i = 0; i < 4; i++) ChoiceChip(label: Text(const ['480p', '720p', '1080p', 'Asli'][i]), selected: _quality == i, onSelected: (_) => setState(() => _quality = i)),
                ]),
                if (_mixed)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 4),
                    child: Text('Sebagian video tidak punya suara. Agar audio tidak rusak, hasil dibuat tanpa suara asli. Tambahkan musik latar bila perlu.', style: TextStyle(fontSize: 11.5, color: Colors.deepOrange)),
                  ),
                SwitchListTile(contentPadding: EdgeInsets.zero, dense: true, title: const Text('Hilangkan suara asli'), value: _mute || _mixed || _music != null, onChanged: _mixed || _music != null ? null : (v) => setState(() => _mute = v)),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  leading: const Icon(Icons.music_note),
                  title: Text(_music == null ? 'Tambah musik latar (opsional)' : _music!.split(Platform.pathSeparator).last, maxLines: 1, overflow: TextOverflow.ellipsis),
                  trailing: _music == null ? null : IconButton(icon: const Icon(Icons.close), onPressed: () => setState(() => _music = null)),
                  onTap: () async {
                    final m = await pickMusic();
                    if (m != null) setState(() => _music = m);
                  },
                ),
                FilledButton.icon(
                  onPressed: _busy ? null : _merge,
                  icon: const Icon(Icons.merge_type),
                  label: Text('GABUNGKAN ${_files.length} VIDEO'),
                  style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                ),
                const Padding(padding: EdgeInsets.only(top: 4), child: Text('Semua video diseragamkan ke ukuran video pertama.', style: TextStyle(fontSize: 11, color: Colors.black54))),
              ]),
            ),
          ),
        ]),
        if (_busy) _BusyOverlay(text: 'Menggabungkan video... ${(_progress * 100).round()}%', value: _progress > 0 ? _progress : null),
      ]),
    );
  }
}

// ───────────────────────── GIF dari video ─────────────────────────

class VideoGifPage extends StatefulWidget {
  final File file;
  final Directory saveDir;
  const VideoGifPage({super.key, required this.file, required this.saveDir});
  @override
  State<VideoGifPage> createState() => _VideoGifPageState();
}

class _VideoGifPageState extends State<VideoGifPage> {
  late final VideoPlayerController _vc;
  bool _ready = false;
  String? _error;
  double _durMs = 1;
  RangeValues _range = const RangeValues(0, 1);
  int _fps = 10;
  int _width = 360;
  bool _busy = false;
  double _progress = 0;

  @override
  void initState() {
    super.initState();
    _vc = VideoPlayerController.file(widget.file);
    _vc.addListener(_tick);
    _vc.initialize().then((_) {
      if (!mounted) return;
      _durMs = math.max(1, _vc.value.duration.inMilliseconds.toDouble());
      setState(() {
        _ready = true;
        _range = RangeValues(0, math.min(_durMs, 4000));
      });
    }).catchError((_) {
      if (mounted) setState(() => _error = 'Video tidak dapat dibuka.');
    });
  }

  @override
  void dispose() {
    _vc.removeListener(_tick);
    _vc.dispose();
    super.dispose();
  }

  void _tick() {
    if (!mounted || !_ready) return;
    if (_vc.value.isPlaying && _vc.value.position.inMilliseconds >= _range.end - 40) {
      _vc.seekTo(Duration(milliseconds: _range.start.round()));
    }
    setState(() {});
  }

  String _fmt(double ms) => (ms / 1000).toStringAsFixed(1);

  void _toast(String t) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(t)));
  }

  Future<void> _make() async {
    if (_busy) return;
    final durMs = (_range.end - _range.start).round();
    if (durMs / 1000 * _fps > 150) {
      _toast('Terlalu panjang. Maksimal 150 frame (mis. 15 dtk pada 10 fps). Perpendek bagian video atau turunkan fps.');
      return;
    }
    await _vc.pause();
    setState(() {
      _busy = true;
      _progress = 0;
    });
    Timer? poll;
    try {
      final target = await _uniqueIn(widget.saveDir, 'GIF_${_stamp()}', 'gif');
      poll = Timer.periodic(const Duration(milliseconds: 500), (_) async {
        try {
          final p = await kEditChannel.invokeMethod<int>('makeProgress');
          if (mounted && p != null && p >= 0) setState(() => _progress = p / 100);
        } catch (_) {}
      });
      await kEditChannel.invokeMethod<String>('videoToGif', <String, dynamic>{
        'path': widget.file.path,
        'dest': target.path,
        'startMs': _range.start.round(),
        'durationMs': durMs,
        'fps': _fps,
        'width': _width,
      });
      poll.cancel();
      await scanMediaPaths([target.path]);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('GIF tersimpan: ${fileNameOf(target)}')));
        Navigator.pop(context, true);
      }
    } on PlatformException catch (e) {
      _toast('Gagal membuat GIF: ${e.message ?? e.code}');
    } catch (e) {
      _toast('Gagal membuat GIF: $e');
    } finally {
      poll?.cancel();
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final durMs = _range.end - _range.start;
    return Scaffold(
      appBar: AppBar(title: const Text('GIF DARI VIDEO', style: TextStyle(fontWeight: FontWeight.w800))),
      body: _error != null
          ? Center(child: Text(_error!))
          : !_ready
              ? const Center(child: CircularProgressIndicator())
              : Stack(children: [
                  ListView(padding: const EdgeInsets.all(12), children: [
                    AspectRatio(
                      aspectRatio: _vc.value.aspectRatio,
                      child: GestureDetector(
                        onTap: () async {
                          if (_vc.value.isPlaying) {
                            await _vc.pause();
                          } else {
                            final pos = _vc.value.position.inMilliseconds;
                            if (pos < _range.start || pos >= _range.end - 60) await _vc.seekTo(Duration(milliseconds: _range.start.round()));
                            await _vc.play();
                          }
                        },
                        child: Stack(alignment: Alignment.center, children: [
                          VideoPlayer(_vc),
                          if (!_vc.value.isPlaying) const Icon(Icons.play_circle_fill, size: 64, color: Colors.white70),
                        ]),
                      ),
                    ),
                    const SizedBox(height: 8),
                    const Text('Bagian yang dijadikan GIF', style: TextStyle(fontWeight: FontWeight.w700)),
                    RangeSlider(
                      values: _range,
                      min: 0,
                      max: _durMs,
                      onChanged: (v) {
                        var r = v;
                        if (r.end - r.start > 15000) r = v.start != _range.start ? RangeValues(r.end - 15000, r.end) : RangeValues(r.start, r.start + 15000);
                        if (r.end - r.start < 500) r = RangeValues(r.start, math.min(_durMs, r.start + 500));
                        setState(() => _range = r);
                        _vc.seekTo(Duration(milliseconds: (v.start != _range.start ? r.start : r.end).round()));
                      },
                    ),
                    Text('Mulai ${_fmt(_range.start)} dtk • Durasi ${_fmt(durMs)} dtk • Akhir ${_fmt(_range.end)} dtk', style: const TextStyle(fontSize: 12, color: Colors.black54)),
                    const SizedBox(height: 10),
                    const Text('Kecepatan (frame per detik)', style: TextStyle(fontWeight: FontWeight.w700)),
                    Wrap(spacing: 8, children: [for (final f in const [6, 8, 10, 12, 15]) ChoiceChip(label: Text('$f fps'), selected: _fps == f, onSelected: (_) => setState(() => _fps = f))]),
                    const SizedBox(height: 8),
                    const Text('Lebar GIF', style: TextStyle(fontWeight: FontWeight.w700)),
                    Wrap(spacing: 8, children: [for (final w in const [240, 320, 360, 480]) ChoiceChip(label: Text('$w px'), selected: _width == w, onSelected: (_) => setState(() => _width = w))]),
                    const SizedBox(height: 6),
                    Text('${(durMs / 1000 * _fps).round()} frame', style: const TextStyle(color: Colors.black54)),
                    const SizedBox(height: 10),
                    FilledButton.icon(
                      onPressed: _busy ? null : _make,
                      icon: const Icon(Icons.gif_box),
                      label: const Text('BUAT GIF'),
                      style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
                    ),
                  ]),
                  if (_busy) _BusyOverlay(text: 'Membuat GIF... ${(_progress * 100).round()}%', value: _progress > 0 ? _progress : null),
                ]),
    );
  }
}
