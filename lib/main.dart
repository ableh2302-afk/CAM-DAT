import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:excel/excel.dart' as excel;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:permission_handler/permission_handler.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';

import 'barang_picker.dart';
import 'editor_common.dart';
import 'photo_editor.dart';
import 'studio.dart';
import 'video_editor.dart';
import 'print_page.dart';

late List<CameraDescription> cameras;

const Color _accent = Color(0xFFFFC107);
const Color _sheetBg = Color(0xFF1B1D22);

final ThemeData _darkTheme = ThemeData(
  brightness: Brightness.dark,
  useMaterial3: true,
  colorSchemeSeed: const Color(0xFF1E6FE8),
);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  cameras = <CameraDescription>[];
  await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  runApp(const CamDatApp());
}

class CamDatApp extends StatelessWidget {
  const CamDatApp({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'Cam Dat',
      theme: ThemeData(
        useMaterial3: true,
        colorSchemeSeed: const Color(0xFF1E6FE8),
        scaffoldBackgroundColor: const Color(0xFFF5F7FA),
      ),
      home: const CameraHomePage(),
    );
  }
}

enum CameraRatio { full, r4x3, r16x9, r1x1 }

enum NamingMode { auto, manual }

enum AutoFormat { noName, nameOnly, noOnly }

enum FlashSetting { off, auto, on, torch }

class _QualityOption {
  final String key;
  final ResolutionPreset preset;
  final String title;
  final String subtitle;
  const _QualityOption(this.key, this.preset, this.title, this.subtitle);
}

const List<_QualityOption> _qualityOptions = [
  _QualityOption('hd', ResolutionPreset.high, 'HD', 'Ringan & cepat (±720p)'),
  _QualityOption('fhd', ResolutionPreset.veryHigh, 'Full HD', 'Seimbang (±1080p)'),
  _QualityOption('uhd', ResolutionPreset.ultraHigh, 'Tinggi (disarankan)', 'Tajam seperti kamera HP (±4K)'),
  _QualityOption('max', ResolutionPreset.max, 'Maksimal', 'Resolusi tertinggi sensor, simpan lebih lama'),
];

/// Berjalan di isolate terpisah agar UI tidak macet saat memproses foto
/// resolusi besar. Meluruskan orientasi lalu memotong sesuai rasio layar.
Uint8List _processPhotoJob(Map<String, dynamic> args) {
  final raw = args['bytes'] as Uint8List;
  final target = args['ratio'] as double;
  var image = img.decodeImage(raw);
  if (image == null) throw Exception('Foto tidak dapat dibaca.');
  image = img.bakeOrientation(image);
  final current = image.width / image.height;
  if (target > 0 && (current - target).abs() > .01) {
    var w = image.width;
    var h = image.height;
    if (current > target) {
      w = (image.height * target).round();
    } else {
      h = (image.width / target).round();
    }
    image = img.copyCrop(
      image,
      x: (image.width - w) ~/ 2,
      y: (image.height - h) ~/ 2,
      width: w,
      height: h,
    );
  }
  return Uint8List.fromList(img.encodeJpg(image, quality: 95));
}

const MethodChannel _nativeChannel = MethodChannel('camera_dokumentasi/media_store');

/// Nama folder penyimpanan (satu folder saja, baik di folder Android maupun di Pictures).
const String kFolderName = 'Camera Dokumentasi';

Future<void> _shareFilesNative(List<String> paths, String mime) =>
    _nativeChannel.invokeMethod('shareFiles', <String, dynamic>{'paths': paths, 'mime': mime});

Future<String?> _zipFilesNative(List<String> paths, String zipName) =>
    _nativeChannel.invokeMethod<String>('zipFiles', <String, dynamic>{'paths': paths, 'zipName': zipName});

/// Minta Galeri Android memperbarui daftarnya (file baru / file yang sudah dihapus).
Future<void> _scanPaths(List<String> paths) async {
  if (!Platform.isAndroid || paths.isEmpty) return;
  try {
    await _nativeChannel.invokeMethod('scanFiles', <String, dynamic>{'paths': paths});
  } catch (_) {}
}

final Map<String, Future<String?>> _videoThumbCache = {};

Future<String?> _videoThumbOf(String path) => _videoThumbCache.putIfAbsent(path, () async {
      try {
        return await _nativeChannel.invokeMethod<String>('videoThumbnail', <String, dynamic>{'path': path});
      } catch (_) {
        return null;
      }
    });

class _VideoThumb extends StatelessWidget {
  final File file;
  final int cacheWidth;
  const _VideoThumb({required this.file, this.cacheWidth = 300});
  @override
  Widget build(BuildContext context) {
    return FutureBuilder<String?>(
      future: _videoThumbOf(file.path),
      builder: (_, snap) {
        final p = snap.data;
        return Stack(
          fit: StackFit.expand,
          children: [
            const ColoredBox(color: Colors.black87),
            if (p != null) Image.file(File(p), fit: BoxFit.cover, cacheWidth: cacheWidth, errorBuilder: (_, __, ___) => const SizedBox.shrink()),
            const Center(child: Icon(Icons.play_circle_fill, color: Colors.white70, size: 34, shadows: [Shadow(blurRadius: 6, color: Colors.black54)])),
          ],
        );
      },
    );
  }
}

String _zipTimestampName() {
  final n = DateTime.now();
  String t(int v) => v.toString().padLeft(2, '0');
  return 'CamDat_${n.year}${t(n.month)}${t(n.day)}_${t(n.hour)}${t(n.minute)}${t(n.second)}.zip';
}

/// Dialog nama file ZIP. Mengembalikan nama (sudah berakhiran .zip) atau null bila dibatalkan.
class _ZipNameDialog extends StatefulWidget {
  final String initial;
  const _ZipNameDialog({required this.initial});
  @override
  State<_ZipNameDialog> createState() => _ZipNameDialogState();
}

class _ZipNameDialogState extends State<_ZipNameDialog> {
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
    var n = _c.text.replaceAll(RegExp(r'[\\/:*?"<>|]'), '').trim();
    n = n.replaceFirst(RegExp(r'\.zip$', caseSensitive: false), '').trim();
    if (n.isEmpty) n = widget.initial;
    Navigator.pop(context, '$n.zip');
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Nama file ZIP'),
      content: TextField(
        controller: _c,
        autofocus: true,
        keyboardType: TextInputType.text,
        textInputAction: TextInputAction.done,
        decoration: const InputDecoration(labelText: 'Nama sesuai keinginan Anda', suffixText: '.zip', border: OutlineInputBorder()),
        onSubmitted: (_) => _ok(),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('BATAL')),
        FilledButton(onPressed: _ok, child: const Text('BUAT ZIP')),
      ],
    );
  }
}

class CameraHomePage extends StatefulWidget {
  const CameraHomePage({super.key});
  @override
  State<CameraHomePage> createState() => _CameraHomePageState();
}

class _CameraHomePageState extends State<CameraHomePage> with WidgetsBindingObserver {
  CameraController? _camera;
  int _cameraIndex = 0;
  int _cameraInitToken = 0;
  bool _initializing = true;
  bool _slowInit = false;
  bool _cameraBusy = false;
  bool _permissionDenied = false;
  bool _capturing = false;
  bool _storagePictures = false; // false = folder Android, true = Pictures (tampil di Galeri)
  bool _videoMode = false;
  bool _recording = false;
  bool _micOk = false;
  int _recSeconds = 0;
  Timer? _recTimer;
  ({String base, String? key})? _recName;
  final FocusNode _noFocus = FocusNode();
  final FocusNode _nameFocus = FocusNode();
  bool? _noAlpha; // null = otomatis (angka bila semua NO berupa angka)
  bool _shutterFlash = false;
  int _savingCount = 0;
  int _countdown = 0;

  FlashSetting _flash = FlashSetting.off;
  bool _gridOn = false;
  int _timerSeconds = 0;

  double _zoom = 1.0;
  double _appliedZoom = 1.0;
  double _baseZoom = 1.0;
  double _minZoom = 1.0;
  double _maxZoom = 1.0;
  bool _zoomBusy = false;

  double _exposure = 0.0;
  double _minExposure = 0.0;
  double _maxExposure = 0.0;

  Offset? _focusPoint;
  bool _focusVisible = false;
  Timer? _focusTimer;

  CameraRatio _ratio = CameraRatio.full;
  String _qualityKey = 'uhd';
  double _viewportRatio = 0;

  NamingMode _naming = NamingMode.auto;
  AutoFormat _autoFormat = AutoFormat.noName;
  final _numberController = TextEditingController();
  final _fileNameController = TextEditingController();
  bool _nameEdited = false;
  final _nameController = TextEditingController();

  Map<String, String> _barang = {};
  Map<String, List<String>> _photoHistory = {};
  String? _latestPhoto;
  List<File> _photos = [];
  Future<void> _saveQueue = Future<void>.value();
  final Set<String> _pendingBases = {};
  bool _confirming = false;

  ResolutionPreset get _preset =>
      _qualityOptions.firstWhere((q) => q.key == _qualityKey, orElse: () => _qualityOptions[2]).preset;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _immersive();
    _start();
  }

  void _immersive() => SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);

  // ───────────────────────── Startup ─────────────────────────

  Future<void> _start() async {
    // Semua yang tidak bergantung pada kamera dijalankan paralel sehingga
    // kamera bisa dibuka secepat mungkin.
    final prefsFuture = _loadPreferences();
    final dataFuture = Future.wait([_loadDatabase(), _loadPhotoHistory()]);
    final granted = await _requestPermissions();
    await prefsFuture;

    if (!granted) {
      if (mounted) {
        setState(() {
          _permissionDenied = true;
          _initializing = false;
        });
      }
      return;
    }
    if (mounted && _permissionDenied) setState(() => _permissionDenied = false);

    try {
      cameras = await availableCameras();
    } catch (e) {
      cameras = <CameraDescription>[];
      if (mounted) _message('Kamera tidak tersedia: $e');
    }

    if (cameras.isNotEmpty && mounted) {
      final back = cameras.indexWhere((c) => c.lensDirection == CameraLensDirection.back);
      _cameraIndex = back < 0 ? 0 : back;
      await _initializeCamera();
    } else if (mounted) {
      setState(() => _initializing = false);
    }

    await dataFuture;
    if (mounted) setState(() {});
    unawaited(_refreshPhotos());
  }

  Future<bool> _requestPermissions() async {
    final status = await Permission.camera.request();
    _micOk = await Permission.microphone.isGranted;
    return status.isGranted;
  }

  Future<void> _loadPreferences() async {
    final p = await SharedPreferences.getInstance();
    _ratio = switch (p.getString('cam_ratio_v2')) {
      '4:3' => CameraRatio.r4x3,
      '16:9' => CameraRatio.r16x9,
      '1:1' => CameraRatio.r1x1,
      _ => CameraRatio.full,
    };
    final q = p.getString('cam_quality_v2');
    if (q != null && _qualityOptions.any((o) => o.key == q)) _qualityKey = q;
    _naming = p.getString('naming_mode') == 'manual' ? NamingMode.manual : NamingMode.auto;
    _autoFormat = switch (p.getString('auto_format')) {
      'name' => AutoFormat.nameOnly,
      'no' => AutoFormat.noOnly,
      _ => AutoFormat.noName,
    };
    _gridOn = p.getBool('cam_grid') ?? false;
    _timerSeconds = p.getInt('cam_timer') ?? 0;
    _storagePictures = p.getString('storage_mode') == 'pictures';
  }

  Future<void> _savePreferences() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('cam_ratio_v2', _ratioText);
    await p.setString('cam_quality_v2', _qualityKey);
    await p.setString('naming_mode', _naming == NamingMode.manual ? 'manual' : 'auto');
    await p.setString(
      'auto_format',
      switch (_autoFormat) { AutoFormat.nameOnly => 'name', AutoFormat.noOnly => 'no', _ => 'no_name' },
    );
    await p.setBool('cam_grid', _gridOn);
    await p.setInt('cam_timer', _timerSeconds);
    await p.setString('storage_mode', _storagePictures ? 'pictures' : 'app');
  }

  String get _ratioText => switch (_ratio) {
        CameraRatio.full => 'FULL',
        CameraRatio.r4x3 => '4:3',
        CameraRatio.r16x9 => '16:9',
        CameraRatio.r1x1 => '1:1',
      };

  /// Rasio lebar/tinggi jendela preview dalam orientasi portrait.
  double _portraitRatio(CameraRatio r) => switch (r) {
        CameraRatio.full => 0,
        CameraRatio.r4x3 => 3 / 4,
        CameraRatio.r16x9 => 9 / 16,
        CameraRatio.r1x1 => 1,
      };

  Future<void> _loadPhotoHistory() async {
    final p = await SharedPreferences.getInstance();
    final raw = p.getString('photo_history');
    if (raw == null || raw.isEmpty) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        _photoHistory = decoded.map(
          (k, v) => MapEntry(k.toString(), (v is List ? v.map((e) => e.toString()).toList() : <String>[])),
        );
      }
    } catch (_) {
      _photoHistory = {};
    }
  }

  Future<void> _savePhotoHistory() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('photo_history', jsonEncode(_photoHistory));
  }

  Future<void> _loadDatabase() async {
    final p = await SharedPreferences.getInstance();
    final raw = p.getString('excel_database');
    if (raw == null || raw.isEmpty) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        _barang = decoded.map((k, v) => MapEntry(k.toString(), v.toString()));
      }
    } catch (_) {
      _barang = {};
    }
  }

  // ───────────────────────── Camera ─────────────────────────

  FlashMode _flashMode(FlashSetting f) => switch (f) {
        FlashSetting.off => FlashMode.off,
        FlashSetting.auto => FlashMode.auto,
        FlashSetting.on => FlashMode.always,
        FlashSetting.torch => FlashMode.torch,
      };

  Future<void> _initializeCamera() async {
    if (cameras.isEmpty || _cameraBusy || !mounted) return;

    _cameraBusy = true;
    final token = ++_cameraInitToken;
    final selected = cameras[_cameraIndex.clamp(0, cameras.length - 1)];

    // Hanya boleh ada satu CameraController yang memegang kamera.
    final old = _camera;
    _camera = null;
    setState(() {
      _initializing = true;
      _slowInit = false;
    });
    // Spinner hanya muncul bila pembukaan kamera benar-benar lambat,
    // sehingga bukaan normal tidak berkedip.
    Future<void>.delayed(const Duration(milliseconds: 900), () {
      if (mounted && _initializing && token == _cameraInitToken) setState(() => _slowInit = true);
    });
    try {
      await old?.dispose();
    } catch (_) {}

    if (!mounted || token != _cameraInitToken) {
      _cameraBusy = false;
      return;
    }

    final controller = CameraController(
      selected,
      _preset,
      enableAudio: _micOk,
      imageFormatGroup: ImageFormatGroup.jpeg,
    );

    try {
      await controller.initialize();
      if (!mounted || token != _cameraInitToken) {
        await controller.dispose();
        _cameraBusy = false;
        return;
      }
      _camera = controller;
      _cameraBusy = false;
      setState(() {
        _initializing = false;
        _slowInit = false;
      });
      unawaited(_applyCameraSettings(controller, token));
    } catch (e) {
      try {
        await controller.dispose();
      } catch (_) {}
      _cameraBusy = false;
      if (mounted && token == _cameraInitToken) {
        setState(() {
          _initializing = false;
          _slowInit = false;
        });
        _message('Kamera gagal dibuka: $e');
      }
    }
  }

  Future<void> _applyCameraSettings(CameraController c, int token) async {
    bool valid() => mounted && token == _cameraInitToken && identical(_camera, c);

    // Pastikan auto-exposure & auto-focus aktif agar gambar tidak gelap.
    try {
      await c.setExposureMode(ExposureMode.auto);
    } catch (_) {}
    try {
      await c.setFocusMode(FocusMode.auto);
    } catch (_) {}

    try {
      final minZ = await c.getMinZoomLevel();
      final maxZ = await c.getMaxZoomLevel();
      if (!valid()) return;
      _minZoom = minZ;
      _maxZoom = maxZ;
      _zoom = math.min(math.max(1.0, minZ), maxZ);
      _appliedZoom = _zoom;
      await c.setZoomLevel(_zoom);
    } catch (_) {}

    try {
      final minE = await c.getMinExposureOffset();
      final maxE = await c.getMaxExposureOffset();
      if (!valid()) return;
      _minExposure = minE;
      _maxExposure = maxE;
      _exposure = 0;
      await c.setExposureOffset(0);
    } catch (_) {}

    if (_flash != FlashSetting.off) {
      try {
        await c.setFlashMode(_flashMode(_flash));
      } catch (_) {}
    }
    if (valid()) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _handleCameraPaused();
    } else if (state == AppLifecycleState.resumed) {
      _immersive();
      _handleCameraResumed();
    }
  }

  Future<void> _handleCameraPaused() async {
    if (_recording) await _stopRecording();
    ++_cameraInitToken;
    _cameraBusy = false;
    final camera = _camera;
    _camera = null;
    if (mounted) setState(() => _initializing = true);
    try {
      await camera?.dispose();
    } catch (_) {}
  }

  Future<void> _handleCameraResumed() async {
    if (!mounted) return;
    if (_permissionDenied) {
      await _start();
      return;
    }
    if (cameras.isEmpty || _camera != null || _cameraBusy) return;
    await Future<void>.delayed(const Duration(milliseconds: 60));
    if (!mounted || _camera != null || _cameraBusy) return;
    await _initializeCamera();
  }

  Future<void> _cycleFlash() async {
    final next = FlashSetting.values[(_flash.index + 1) % FlashSetting.values.length];
    final cam = _camera;
    setState(() => _flash = next);
    if (cam == null) return;
    try {
      await cam.setFlashMode(_flashMode(next));
    } catch (_) {
      if (mounted) setState(() => _flash = FlashSetting.off);
      _message('Flash tidak didukung kamera ini.');
    }
  }

  Future<void> _cycleTimer() async {
    const steps = [0, 3, 5, 10];
    setState(() => _timerSeconds = steps[(steps.indexOf(_timerSeconds) + 1) % steps.length]);
    await _savePreferences();
  }

  Future<void> _cycleRatio() async {
    setState(() => _ratio = CameraRatio.values[(_ratio.index + 1) % CameraRatio.values.length]);
    await _savePreferences();
  }

  Future<void> _switchCamera() async {
    if (_recording) return;
    if (cameras.length < 2 || _cameraBusy || !mounted) return;
    final current = cameras[_cameraIndex.clamp(0, cameras.length - 1)].lensDirection;
    var next = cameras.indexWhere((c) => c.lensDirection != current);
    if (next < 0) next = (_cameraIndex + 1) % cameras.length;
    _cameraIndex = next;
    await _initializeCamera();
  }

  Size _previewSize(CameraController c) {
    final ps = c.value.previewSize;
    if (ps == null || ps.width <= 0 || ps.height <= 0) return const Size(3, 4);
    return Size(math.min(ps.width, ps.height), math.max(ps.width, ps.height));
  }

  Offset _toSensorPoint(Offset local, Size viewport, Size preview) {
    final pa = preview.width / preview.height;
    final va = viewport.width / viewport.height;
    var nx = local.dx / viewport.width;
    var ny = local.dy / viewport.height;
    if (va < pa) {
      nx = 0.5 + (nx - 0.5) * (va / pa);
    } else {
      ny = 0.5 + (ny - 0.5) * (pa / va);
    }
    return Offset(nx.clamp(0.0, 1.0).toDouble(), ny.clamp(0.0, 1.0).toDouble());
  }

  void _bumpFocusTimer() {
    _focusTimer?.cancel();
    _focusTimer = Timer(const Duration(milliseconds: 3000), () {
      if (mounted) setState(() => _focusVisible = false);
    });
  }

  Future<void> _onTapFocus(Offset local, Size viewport) async {
    final cam = _camera;
    if (cam == null || !cam.value.isInitialized) return;
    setState(() {
      _focusPoint = local;
      _focusVisible = true;
    });
    _bumpFocusTimer();
    final p = _toSensorPoint(local, viewport, _previewSize(cam));
    try {
      await cam.setFocusPoint(p);
      await cam.setExposurePoint(p);
    } catch (_) {}
  }

  Future<void> _setZoom(double value) async {
    final cam = _camera;
    if (cam == null || !cam.value.isInitialized) return;
    final v = value.clamp(_minZoom, _maxZoom).toDouble();
    if ((v - _zoom).abs() < 0.005) return;
    setState(() => _zoom = v);
    if (_zoomBusy) return;
    _zoomBusy = true;
    try {
      while ((_appliedZoom - _zoom).abs() > 0.005) {
        final z = _zoom;
        try {
          await cam.setZoomLevel(z);
        } catch (_) {}
        _appliedZoom = z;
      }
    } finally {
      _zoomBusy = false;
    }
  }

  Future<void> _setExposure(double v) async {
    setState(() => _exposure = v);
    _bumpFocusTimer();
    try {
      await _camera?.setExposureOffset(v);
    } catch (_) {}
  }

  // ───────────────────────── Excel & penamaan ─────────────────────────

  String _normalizeNumber(String value) {
    final v = value.trim();
    if (v.isEmpty) return '';
    final noLeading = v.replaceFirst(RegExp(r'^0+'), '');
    return noLeading.isEmpty ? '0' : noLeading;
  }

  String? _findBarang(String input) {
    final wanted = _normalizeNumber(input);
    if (wanted.isEmpty) return null;
    final direct = _barang[input.trim()];
    if (direct != null) return direct;
    for (final entry in _barang.entries) {
      if (_normalizeNumber(entry.key) == wanted) return entry.value;
    }
    return null;
  }

  String _cellText(dynamic cell) {
    final v = cell?.value;
    if (v == null) return '';
    var s = v.toString().trim();
    final m = RegExp(r'^(-?\d+)\.0+$').firstMatch(s);
    if (m != null) s = m.group(1)!;
    return s;
  }

  Future<void> _importExcel() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['xlsx'],
      );
      if (result == null || result.files.single.path == null) return;
      final bytes = await File(result.files.single.path!).readAsBytes();
      final workbook = excel.Excel.decodeBytes(bytes);
      if (workbook.tables.isEmpty) {
        _message('Excel tidak memiliki sheet.');
        return;
      }
      final rows = workbook.tables.values.first.rows;
      final imported = <String, String>{};
      // Baris pertama dianggap judul kolom, kecuali kolom A-nya angka murni.
      var start = 0;
      if (rows.isNotEmpty && rows.first.isNotEmpty) {
        final first = _cellText(rows.first[0]);
        if (!RegExp(r'^\d+$').hasMatch(first)) start = 1;
      }
      for (var i = start; i < rows.length; i++) {
        if (rows[i].length < 2) continue;
        final no = _cellText(rows[i][0]);
        final name = _cellText(rows[i][1]);
        if (no.isNotEmpty && name.isNotEmpty) imported[no] = name;
      }
      if (imported.isEmpty) {
        _message('Tidak ditemukan data pada kolom A dan B.');
        return;
      }
      final p = await SharedPreferences.getInstance();
      await p.setString('excel_database', jsonEncode(imported));
      if (mounted) setState(() => _barang = imported);
      _message('Berhasil import ${imported.length} data barang.');
    } catch (e) {
      _message('Gagal membaca Excel: $e');
    }
  }

  Future<void> _resetDatabase() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Hapus data Excel?'),
        content: const Text('Foto yang sudah tersimpan tidak ikut dihapus.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('BATAL')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('HAPUS')),
        ],
      ),
    );
    if (yes != true) return;
    final p = await SharedPreferences.getInstance();
    await p.remove('excel_database');
    if (!mounted) return;
    setState(() {
      _barang = {};
      _numberController.clear();
    });
    _message('Data Excel dihapus. Kamera tetap bisa digunakan.');
  }

  String _cleanName(String text) {
    var s = text.replaceAll(RegExp(r'[\\/:*?"<>|]'), '');
    s = s.replaceAll(RegExp(r'\s+'), ' ').trim();
    s = s.replaceAll(RegExp(r'[. ]+$'), '');
    if (s.length > 120) s = s.substring(0, 120).trim();
    return s.isEmpty ? 'Barang' : s;
  }

  String _timestampName() {
    final n = DateTime.now();
    String t(int v) => v.toString().padLeft(2, '0');
    return 'Camera_${n.year}${t(n.month)}${t(n.day)}_${t(n.hour)}${t(n.minute)}${t(n.second)}';
  }

  /// Menentukan nama file (tanpa .jpg) sesuai mode yang dipilih.
  /// `key` terisi hanya bila foto cocok dengan item Excel (untuk halaman Status).
  ({String base, String? key}) _autoResolve() {
    final no = _numberController.text.trim();
    if (no.isEmpty) return (base: _timestampName(), key: null);
    final matched = _findBarang(no);
    if (matched == null) return (base: '${_cleanName(no)}_FOTO', key: null);
    final key = _normalizeNumber(no);
    final base = switch (_autoFormat) {
      AutoFormat.noName => '${_cleanName(no)}_${_cleanName(matched)}',
      AutoFormat.nameOnly => _cleanName(matched),
      AutoFormat.noOnly => _cleanName(no),
    };
    return (base: base, key: key);
  }

  /// Mengisi kolom "Nama file" dengan nama otomatis (kecuali sedang diedit manual).
  void _syncFileName() {
    if (!_nameEdited) _fileNameController.text = _autoResolve().base;
  }

  ({String base, String? key}) _resolveName() {
    if (_naming == NamingMode.manual) {
      final text = _nameController.text.trim();
      return (base: text.isEmpty ? _timestampName() : _cleanName(text), key: null);
    }
    final auto = _autoResolve();
    if (_nameEdited) {
      final text = _fileNameController.text.trim();
      if (text.isNotEmpty) {
        final base = _cleanName(text);
        // Nama seperti "03_04_05_Nama": NO 3, 4, 5 semuanya tercatat sudah difoto.
        final keys = <String>{if (auto.key != null) auto.key!};
        final m = RegExp(r'^(\d+(?:_\d+)*)_').firstMatch(base);
        if (m != null) {
          for (final n in m.group(1)!.split('_')) {
            if (_findBarang(n) != null) keys.add(_normalizeNumber(n));
          }
        }
        return (base: base, key: keys.isEmpty ? null : keys.join('|'));
      }
    }
    return auto;
  }

  // ───────────────────────── Simpan foto ─────────────────────────

  Future<Directory> _appDirectory() async {
    Directory? base;
    if (Platform.isAndroid) {
      base = await getExternalStorageDirectory();
    }
    final dir = Directory('${(base ?? await getApplicationDocumentsDirectory()).path}/$kFolderName');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  Future<Directory?> _picturesDirectory() async {
    if (!Platform.isAndroid) return null;
    try {
      final root = await _nativeChannel.invokeMethod<String>('picturesDir');
      if (root == null) return null;
      final dir = Directory('$root/$kFolderName');
      if (!await dir.exists()) await dir.create(recursive: true);
      return dir;
    } catch (_) {
      return null;
    }
  }

  /// Satu-satunya folder penyimpanan foto & video, sesuai pilihan di Pengaturan.
  Future<Directory> _photoDirectory() async {
    if (_storagePictures) {
      final d = await _picturesDirectory();
      if (d != null) return d;
    }
    return _appDirectory();
  }

  Future<bool> _canWriteTo(Directory d) async {
    try {
      final f = File('${d.path}/.write_test');
      await f.writeAsString('1');
      await f.delete();
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<File> _uniqueFile(Directory dir, String baseName, {String ext = 'jpg'}) async {
    var f = File('${dir.path}/$baseName.$ext');
    var n = 1;
    while (await f.exists()) {
      f = File('${dir.path}/${baseName}_$n.$ext');
      n++;
    }
    return f;
  }

  /// Pindah lokasi penyimpanan. Foto & video yang sudah ada ikut dipindahkan,
  /// sehingga selalu hanya ada SATU folder (tanpa salinan ganda).
  Future<void> _setStorage(bool pictures) async {
    if (pictures == _storagePictures) return;
    final from = await _photoDirectory();
    final Directory to;
    if (pictures) {
      var ok = (await Permission.manageExternalStorage.status).isGranted;
      if (!ok) ok = (await Permission.manageExternalStorage.request()).isGranted;
      if (!ok) ok = (await Permission.storage.request()).isGranted; // Android 10 ke bawah
      final d = ok ? await _picturesDirectory() : null;
      if (d == null || !await _canWriteTo(d)) {
        _message('Izin "Akses semua file" diperlukan untuk menyimpan di folder Pictures.');
        return;
      }
      to = d;
    } else {
      to = await _appDirectory();
    }
    if (!mounted) return;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const PopScope(
        canPop: false,
        child: AlertDialog(
          content: Row(children: [CircularProgressIndicator(), SizedBox(width: 18), Expanded(child: Text('Memindahkan file...'))]),
        ),
      ),
    );
    var moved = 0;
    try {
      final map = <String, String>{};
      final scan = <String>[];
      for (final f in from.listSync().whereType<File>()) {
        if (!isMediaPath(f.path)) continue;
        final name = f.path.split(Platform.pathSeparator).last;
        var dest = File('${to.path}/$name');
        try {
          if (dest.existsSync()) {
            if (dest.lengthSync() == f.lengthSync()) {
              // File yang sama sudah ada di tujuan: cukup hapus duplikatnya.
              map[f.path] = dest.path;
              await f.delete();
              scan.add(f.path);
              continue;
            }
            final dot = name.lastIndexOf('.');
            final stem = dot < 0 ? name : name.substring(0, dot);
            final ext = dot < 0 ? '' : name.substring(dot);
            var n = 1;
            while (dest.existsSync()) {
              dest = File('${to.path}/${stem}_$n$ext');
              n++;
            }
          }
          await f.copy(dest.path);
          await f.delete();
          map[f.path] = dest.path;
          scan..add(dest.path)..add(f.path);
          moved++;
        } catch (_) {}
      }
      await _scanPaths(scan);
      for (final k in _photoHistory.keys.toList()) {
        _photoHistory[k] = _photoHistory[k]!.map((p) => map[p] ?? p).toList();
      }
      await _savePhotoHistory();
      _storagePictures = pictures;
      await _savePreferences();
    } finally {
      if (mounted) Navigator.of(context, rootNavigator: true).pop();
    }
    await _refreshPhotos();
    if (mounted) setState(() {});
    _message(pictures
        ? 'Disimpan di Pictures/$kFolderName (tampil di Galeri). $moved file dipindahkan.'
        : 'Disimpan di folder Android. $moved file dipindahkan.');
  }

  Future<List<File>> _refreshPhotos() async {
    try {
      final dir = await _photoDirectory();
      final entries = <MapEntry<File, DateTime>>[];
      for (final f in dir.listSync().whereType<File>()) {
        if (isMediaPath(f.path)) {
          entries.add(MapEntry(f, f.statSync().modified));
        }
      }
      entries.sort((a, b) => b.value.compareTo(a.value));
      final files = entries.map((e) => e.key).toList();
      if (mounted) {
        setState(() {
          _photos = files;
          _latestPhoto = files.isEmpty ? null : files.first.path;
        });
      }
      return files;
    } catch (_) {}
    return _photos;
  }

  /// Bila nama file sudah dipakai, tampilkan peringatan. Mengembalikan true
  /// jika pengguna memilih tetap lanjut (nama akan diberi nomor urut _1, _2, ...).
  Future<bool> _confirmDuplicate(String base, {String ext = 'jpg'}) async {
    final dir = await _photoDirectory();
    bool taken(String n) => File('${dir.path}/$n.$ext').existsSync();
    if (!taken(base) && !_pendingBases.contains(base)) return true;
    var n = 1;
    while (taken('${base}_$n')) {
      n++;
    }
    if (!mounted) return false;
    final choice = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.warning_amber_rounded, color: Colors.orange, size: 36),
        title: const Text('Nama sudah ada'),
        content: Text('"$base.$ext" sudah dipakai.\n\nJika tetap lanjut, file akan disimpan dengan nomor urut:\n${base}_$n.$ext'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, 'rename'), child: const Text('UBAH NAMA')),
          FilledButton(onPressed: () => Navigator.pop(ctx, 'go'), child: const Text('LANJUT')),
        ],
      ),
    );
    _immersive();
    if (choice == 'rename') {
      await _showNameSheet();
      return false;
    }
    return choice == 'go';
  }

  Future<void> _takePhoto() async {
    if (_recording) return;
    if (_capturing || _countdown > 0 || _confirming) return;
    final camera = _camera;
    if (camera == null || !camera.value.isInitialized || camera.value.isTakingPicture) {
      _message('Kamera belum siap.');
      return;
    }

    _confirming = true;
    final proceed = await _confirmDuplicate(_resolveName().base);
    _confirming = false;
    if (!proceed || !mounted || !identical(camera, _camera)) return;

    if (_timerSeconds > 0) {
      for (var i = _timerSeconds; i > 0; i--) {
        if (!mounted) return;
        setState(() => _countdown = i);
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      if (!mounted) return;
      setState(() => _countdown = 0);
      if (!identical(camera, _camera)) return;
    }

    setState(() => _capturing = true);
    HapticFeedback.lightImpact();
    try {
      final photo = await camera.takePicture();
      if (!mounted) return;
      // Nama & rasio ditetapkan saat shutter ditekan.
      final name = _resolveName();
      final ratio = _viewportRatio;
      setState(() {
        _capturing = false;
        _shutterFlash = true;
      });
      Future<void>.delayed(const Duration(milliseconds: 110), () {
        if (mounted) setState(() => _shutterFlash = false);
      });
      _enqueueSave(photo.path, ratio, name.base, name.key);
    } catch (e) {
      if (mounted) setState(() => _capturing = false);
      _message('Gagal mengambil foto: $e');
    }
  }

  /// Pemrosesan dilakukan di antrean latar belakang, sehingga foto berikutnya
  /// bisa langsung diambil tanpa menunggu foto sebelumnya selesai disimpan.
  void _enqueueSave(String src, double ratio, String baseName, String? key) {
    _pendingBases.add(baseName);
    setState(() => _savingCount++);
    _saveQueue = _saveQueue.then((_) => _processAndSave(src, ratio, baseName, key));
  }

  Future<void> _processAndSave(String src, double ratio, String baseName, String? key) async {
    try {
      final dir = await _photoDirectory();
      final target = await _uniqueFile(dir, baseName);
      final fileName = target.path.split(Platform.pathSeparator).last;

      // Jalur cepat: potong & simpan secara native (beberapa ratus ms).
      var done = false;
      if (Platform.isAndroid) {
        try {
          done = await _nativeChannel.invokeMethod<bool>('processPhoto', <String, dynamic>{
                'src': src,
                'dest': target.path,
                'ratio': ratio,
                'scan': _storagePictures,
              }) ??
              false;
        } on PlatformException {
          done = false;
        }
      }
      // Cadangan bila jalur native gagal.
      if (!done) {
        final raw = await File(src).readAsBytes();
        final bytes = await compute(_processPhotoJob, <String, dynamic>{'bytes': raw, 'ratio': ratio});
        await target.writeAsBytes(bytes, flush: true);
        if (_storagePictures) await _scanPaths([target.path]);
      }

      if (key != null) {
        for (final k in key.split('|')) {
          _photoHistory.putIfAbsent(k, () => <String>[]).add(target.path);
        }
        await _savePhotoHistory();
      }
      try {
        await File(src).delete();
      } catch (_) {}
      if (mounted) {
        setState(() {
          _photos = [target, ..._photos];
          _latestPhoto = target.path;
        });
      }
      _message('Tersimpan: $fileName');
    } catch (e) {
      _message('Gagal menyimpan foto: $e');
    } finally {
      _pendingBases.remove(baseName);
      if (mounted) setState(() => _savingCount--);
    }
  }

  // ───────────────────────── Video ─────────────────────────

  Future<void> _setVideoMode(bool v) async {
    if (_recording || _capturing || _videoMode == v) return;
    setState(() => _videoMode = v);
    if (v && !_micOk) {
      final st = await Permission.microphone.request();
      if (st.isGranted) {
        _micOk = true;
        await _initializeCamera(); // buka ulang kamera agar audio aktif
      } else {
        _message('Izin mikrofon ditolak: video direkam tanpa suara.');
      }
    }
  }

  Future<void> _startRecording() async {
    final camera = _camera;
    if (camera == null || !camera.value.isInitialized || _capturing || _recording || _confirming) return;
    _confirming = true;
    final proceed = await _confirmDuplicate(_resolveName().base, ext: 'mp4');
    _confirming = false;
    if (!proceed || !mounted || !identical(camera, _camera)) return;
    try {
      await camera.startVideoRecording();
      _recName = _resolveName(); // nama ditetapkan saat rekaman dimulai
      HapticFeedback.mediumImpact();
      setState(() {
        _recording = true;
        _recSeconds = 0;
      });
      _recTimer?.cancel();
      _recTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() => _recSeconds++);
      });
    } catch (e) {
      _message('Gagal memulai video: $e');
    }
  }

  Future<void> _stopRecording() async {
    final camera = _camera;
    if (!_recording || camera == null) return;
    _recTimer?.cancel();
    if (mounted) setState(() => _recording = false);
    try {
      final file = await camera.stopVideoRecording();
      final name = _recName ?? _resolveName();
      _recName = null;
      _pendingBases.add(name.base);
      if (mounted) setState(() => _savingCount++);
      _saveQueue = _saveQueue.then((_) => _processAndSaveVideo(file.path, name.base, name.key));
    } catch (e) {
      _message('Gagal menyimpan video: $e');
    }
  }

  Future<void> _processAndSaveVideo(String src, String baseName, String? key) async {
    try {
      final dir = await _photoDirectory();
      final target = await _uniqueFile(dir, baseName, ext: 'mp4');
      final srcFile = File(src);
      await srcFile.copy(target.path);
      try {
        await srcFile.delete();
      } catch (_) {}
      if (_storagePictures) await _scanPaths([target.path]);
      if (key != null) {
        for (final k in key.split('|')) {
          _photoHistory.putIfAbsent(k, () => <String>[]).add(target.path);
        }
        await _savePhotoHistory();
      }
      if (mounted) {
        setState(() {
          _photos = [target, ..._photos];
          _latestPhoto = target.path;
        });
      }
      _message('Video tersimpan: ${target.path.split(Platform.pathSeparator).last}');
    } catch (e) {
      _message('Gagal menyimpan video: $e');
    } finally {
      _pendingBases.remove(baseName);
      if (mounted) setState(() => _savingCount--);
    }
  }

  String _mmss(int s) => '${(s ~/ 60).toString().padLeft(2, '0')}:${(s % 60).toString().padLeft(2, '0')}';

  // ───────────────────────── Navigasi & pesan ─────────────────────────

  Future<void> _showGallery() async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => PhotoGalleryPage(photos: _photos, onChanged: _refreshPhotos, loadPhotos: _refreshPhotos, onRenamed: _onRenamed, onPickEdit: _editFromDeviceGallery, onStudio: _openStudio)),
    );
    await _refreshPhotos();
    await _pruneHistory();
    _immersive();
  }

  Future<void> _onRenamed(String oldPath, String newPath) async {
    for (final k in _photoHistory.keys.toList()) {
      _photoHistory[k] = _photoHistory[k]!.map((p) => p == oldPath ? newPath : p).toList();
    }
    await _savePhotoHistory();
    if (!mounted) return;
    setState(() {
      _photos = _photos.map((f) => f.path == oldPath ? File(newPath) : f).toList();
      if (_latestPhoto == oldPath) _latestPhoto = newPath;
    });
  }

  /// Buang catatan "sudah difoto" untuk foto yang sudah dihapus dari galeri.
  Future<void> _pruneHistory() async {
    var changed = false;
    for (final key in _photoHistory.keys.toList()) {
      final list = _photoHistory[key]!;
      final alive = list.where((p) => File(p).existsSync()).toList();
      if (alive.length != list.length) {
        changed = true;
        if (alive.isEmpty) {
          _photoHistory.remove(key);
        } else {
          _photoHistory[key] = alive;
        }
      }
    }
    if (changed) {
      await _savePhotoHistory();
      if (mounted) setState(() {});
    }
  }

  /// Edit foto / video dari sumber mana pun di HP; hasilnya disimpan ke folder penyimpanan aplikasi.
  Future<void> _editFromDeviceGallery() async {
    try {
      final res = await FilePicker.platform.pickFiles(type: FileType.media);
      final path = res?.files.single.path;
      if (path == null || !mounted) return;
      final dir = await _photoDirectory();
      final f = File(path);
      final saved = await Navigator.push<bool>(
        context,
        MaterialPageRoute(
          builder: (_) => isVideoPath(path) ? VideoEditorPage(file: f, saveDirectory: dir) : PhotoEditorPage(file: f, saveDirectory: dir),
        ),
      );
      if (saved == true) await _refreshPhotos();
    } catch (e) {
      _message('Gagal membuka Galeri: $e');
    }
    _immersive();
  }

  Future<void> _openStudio() async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => StudioPage(loadMedia: _refreshPhotos, saveDir: _photoDirectory)),
    );
    await _refreshPhotos();
    _immersive();
  }

  Future<void> _openPrintFromDeviceGallery() async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => PrintPage(photos: const [], loadPhotos: _refreshPhotos, pickFromGalleryOnStart: true)),
    );
    _immersive();
  }

  Future<void> _showStatus() async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => PhotoStatusPage(barang: _barang, history: _photoHistory)),
    );
    _immersive();
  }

  void _message(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(text),
        behavior: SnackBarBehavior.floating,
        margin: const EdgeInsets.fromLTRB(16, 0, 16, 230),
        duration: const Duration(seconds: 3),
      ));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    _focusTimer?.cancel();
    _camera?.dispose();
    _numberController.dispose();
    _fileNameController.dispose();
    _noFocus.dispose();
    _nameFocus.dispose();
    _recTimer?.cancel();
    _nameController.dispose();
    super.dispose();
  }

  // ───────────────────────── Sheet: penamaan ─────────────────────────

  Future<void> _showNameSheet() async {
    _syncFileName();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: _sheetBg,
      builder: (_) => Theme(
        data: _darkTheme,
        child: Material(
          color: Colors.transparent,
          child: StatefulBuilder(
            builder: (ctx, setSheet) {
              final bottom = MediaQuery.viewInsetsOf(ctx).bottom;
              void refresh() {
                setState(() {});
                setSheet(() {});
              }

              void autoChanged() {
                _nameEdited = false;
                _syncFileName();
                refresh();
              }

              final auto = _naming == NamingMode.auto;
              final numeric = _barang.isEmpty || _barang.keys.every((k) => RegExp(r'^\d+$').hasMatch(k));
              final alpha = _noAlpha ?? !numeric;
              final entered = _numberController.text.trim();
              final matched = auto ? _findBarang(entered) : null;
              final preview = _resolveName();
              final hasBarang = _barang.isNotEmpty;

              final top = <Widget>[
                const Text('Penamaan Foto', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<NamingMode>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(value: NamingMode.auto, icon: Icon(Icons.auto_awesome, size: 18), label: Text('Otomatis')),
                      ButtonSegment(value: NamingMode.manual, icon: Icon(Icons.edit_outlined, size: 18), label: Text('Manual')),
                    ],
                    selected: {_naming},
                    onSelectionChanged: (s) {
                      _naming = s.first;
                      _syncFileName();
                      refresh();
                      _savePreferences();
                      // Fokus ke kolom yang baru supaya keyboard sesuai (angka / QWERTY).
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        (_naming == NamingMode.auto ? _noFocus : _nameFocus).requestFocus();
                      });
                    },
                  ),
                ),
                const SizedBox(height: 10),
                if (auto) ...[
                  TextField(
                    key: const ValueKey('no_field'),
                    controller: _numberController,
                    focusNode: _noFocus,
                    autofocus: true,
                    keyboardType: alpha ? TextInputType.text : TextInputType.number,
                    textInputAction: TextInputAction.done,
                    style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700),
                    decoration: InputDecoration(
                      isDense: true,
                      labelText: 'Ketik NO barang',
                      prefixIcon: IconButton(
                        tooltip: alpha ? 'Ganti ke keyboard angka' : 'Ganti ke keyboard huruf (QWERTY)',
                        icon: Icon(alpha ? Icons.pin_outlined : Icons.abc),
                        onPressed: () {
                          _noAlpha = !alpha;
                          setSheet(() {});
                          _noFocus.unfocus();
                          WidgetsBinding.instance.addPostFrameCallback((_) => _noFocus.requestFocus());
                        },
                      ),
                      suffixIcon: entered.isEmpty
                          ? null
                          : IconButton(
                              icon: const Icon(Icons.close),
                              onPressed: () {
                                _numberController.clear();
                                autoChanged();
                              },
                            ),
                      border: const OutlineInputBorder(borderRadius: BorderRadius.all(Radius.circular(14))),
                    ),
                    onChanged: (_) => autoChanged(),
                    onSubmitted: (_) => FocusScope.of(ctx).unfocus(),
                  ),
                  const SizedBox(height: 8),
                  if (!hasBarang)
                    const _InfoBox(
                      color: Colors.orange,
                      icon: Icons.info_outline,
                      text: 'Belum ada data Excel. Import file .xlsx (kolom A = NO, kolom B = Nama) agar nama item muncul otomatis.',
                    )
                  else if (entered.isEmpty)
                    _InfoBox(
                      color: Colors.blueGrey,
                      icon: Icons.keyboard_outlined,
                      text: 'Ketik NO atau pilih dari LIST di bawah (${_barang.length} data).',
                    )
                  else if (matched != null)
                    _InfoBox(color: Colors.green, icon: Icons.check_circle, title: 'NAMA ITEM', text: matched)
                  else
                    _InfoBox(
                      color: Colors.orange,
                      icon: Icons.help_outline,
                      text: 'NO "$entered" tidak ada di Excel. Foto akan diberi nama ${_cleanName(entered)}_FOTO.',
                    ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      const Text('Format', style: TextStyle(fontWeight: FontWeight.w600)),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Wrap(
                          spacing: 6,
                          children: [
                            for (final f in AutoFormat.values)
                              ChoiceChip(
                                visualDensity: VisualDensity.compact,
                                label: Text(switch (f) {
                                  AutoFormat.noName => 'NO_Nama',
                                  AutoFormat.nameOnly => 'Nama saja',
                                  AutoFormat.noOnly => 'NO saja',
                                }),
                                selected: _autoFormat == f,
                                onSelected: (_) {
                                  _autoFormat = f;
                                  autoChanged();
                                  _savePreferences();
                                },
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ] else ...[
                  TextField(
                    key: const ValueKey('name_field'),
                    controller: _nameController,
                    focusNode: _nameFocus,
                    autofocus: true,
                    keyboardType: TextInputType.text,
                    textCapitalization: TextCapitalization.sentences,
                    textInputAction: TextInputAction.done,
                    style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                    decoration: InputDecoration(
                      isDense: true,
                      labelText: 'Nama file sesuai keinginan Anda',
                      prefixIcon: const Icon(Icons.edit_outlined),
                      suffixIcon: _nameController.text.isEmpty
                          ? null
                          : IconButton(
                              icon: const Icon(Icons.close),
                              onPressed: () {
                                _nameController.clear();
                                refresh();
                              },
                            ),
                      border: const OutlineInputBorder(borderRadius: BorderRadius.all(Radius.circular(14))),
                    ),
                    onChanged: (_) => refresh(),
                    onSubmitted: (_) => FocusScope.of(ctx).unfocus(),
                  ),
                  const SizedBox(height: 8),
                  const _InfoBox(
                    color: Colors.blueGrey,
                    icon: Icons.info_outline,
                    text: 'Kosongkan untuk nama otomatis (tanggal & jam). Nama yang sama diberi akhiran _1, _2, dst. Atau pilih nama dari LIST di bawah.',
                  ),
                ],
              ];

              final bottomParts = <Widget>[
                const SizedBox(height: 8),
                if (auto)
                  TextField(
                    controller: _fileNameController,
                    style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                    decoration: InputDecoration(
                      isDense: true,
                      labelText: _nameEdited ? 'Nama file (diedit)' : 'Nama file (ketuk untuk edit)',
                      helperText: _nameEdited ? 'Contoh 03_04_05_Nama: NO 3, 4, 5 ikut tercatat di Status foto.' : null,
                      helperMaxLines: 2,
                      prefixIcon: const Icon(Icons.drive_file_rename_outline),
                      suffixText: '.jpg',
                      suffixIcon: _nameEdited
                          ? IconButton(
                              tooltip: 'Kembalikan nama otomatis',
                              icon: const Icon(Icons.restart_alt),
                              onPressed: autoChanged,
                            )
                          : null,
                      border: const OutlineInputBorder(borderRadius: BorderRadius.all(Radius.circular(14))),
                    ),
                    onChanged: (_) {
                      _nameEdited = true;
                      refresh();
                    },
                  )
                else
                  Text(
                    'File: ${preview.base}.jpg',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white70, fontSize: 12),
                  ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 6), visualDensity: VisualDensity.compact),
                        onPressed: () async {
                          await _importExcel();
                          if (ctx.mounted) setSheet(() {});
                        },
                        icon: const Icon(Icons.table_view_outlined, size: 18),
                        label: Text(hasBarang ? 'Excel (${_barang.length})' : 'Import Excel', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13)),
                      ),
                    ),
                    if (hasBarang) ...[
                      const SizedBox(width: 6),
                      Expanded(
                        child: OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 6), visualDensity: VisualDensity.compact),
                          onPressed: () async {
                            await _resetDatabase();
                            if (ctx.mounted) setSheet(() {});
                          },
                          icon: const Icon(Icons.delete_outline, size: 18),
                          label: const Text('Hapus', maxLines: 1, style: TextStyle(fontSize: 13)),
                        ),
                      ),
                    ],
                    const SizedBox(width: 6),
                    Expanded(
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 6), visualDensity: VisualDensity.compact),
                        onPressed: () {
                          Navigator.pop(ctx);
                          _showStatus();
                        },
                        icon: const Icon(Icons.fact_check_outlined, size: 18),
                        label: const Text('Status', maxLines: 1, style: TextStyle(fontSize: 13)),
                      ),
                    ),
                  ],
                ),
              ];

              BarangPicker picker(double? h) => BarangPicker(
                    barang: _barang,
                    history: _photoHistory,
                    selectedNo: _numberController.text,
                    height: h,
                    onPick: (no, name) {
                      if (_naming == NamingMode.auto) {
                        _numberController.text = no;
                        _numberController.selection = TextSelection.collapsed(offset: no.length);
                        _nameEdited = false;
                        _syncFileName();
                      } else {
                        _nameController.text = name;
                        _nameController.selection = TextSelection.collapsed(offset: name.length);
                      }
                      FocusScope.of(ctx).unfocus();
                      refresh();
                    },
                  );

              return Padding(
                padding: EdgeInsets.fromLTRB(16, 0, 16, bottom + 10),
                child: Column(
                  children: [
                    Expanded(
                      child: LayoutBuilder(
                        builder: (context, c) {
                          // Struktur widget selalu sama (tidak berganti saat keyboard muncul) agar kolom
                          // ketik tidak kehilangan fokus. Hanya tinggi LIST yang menyesuaikan sisa layar.
                          final listH = math.max(150.0, c.maxHeight - 520);
                          return SingleChildScrollView(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                ...top,
                                if (hasBarang) ...[
                                  const SizedBox(height: 10),
                                  picker(listH),
                                ],
                                ...bottomParts,
                              ],
                            ),
                          );
                        },
                      ),
                    ),
                    const SizedBox(height: 8),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton(
                        onPressed: () => Navigator.pop(ctx),
                        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
                        child: const Text('SELESAI'),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
    await _savePreferences();
    _immersive();
  }

  // ───────────────────────── Sheet: pengaturan ─────────────────────────

  Future<void> _showSettings() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: _sheetBg,
      builder: (_) => Theme(
        data: _darkTheme,
        child: Material(
          color: Colors.transparent,
          child: StatefulBuilder(
            builder: (ctx, setSheet) {
              Widget label(String t) => Padding(
                    padding: const EdgeInsets.only(top: 10, bottom: 4),
                    child: Text(t, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                  );
              Widget storageTile(bool pictures, String title, String sub) {
                final on = _storagePictures == pictures;
                return ListTile(
                  dense: true,
                  visualDensity: VisualDensity.compact,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(on ? Icons.radio_button_checked : Icons.radio_button_unchecked, color: on ? _accent : Colors.white54),
                  title: Text(title),
                  subtitle: Text(sub, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11.5)),
                  onTap: () async {
                    await _setStorage(pictures);
                    if (ctx.mounted) setSheet(() {});
                  },
                );
              }

              final q = _qualityOptions.firstWhere((o) => o.key == _qualityKey, orElse: () => _qualityOptions[2]);
              const qualityLabels = {'hd': 'HD', 'fhd': 'Full HD', 'uhd': 'Tinggi ★', 'max': 'Maksimal'};
              return SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Pengaturan Kamera', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                    label('Rasio layar'),
                    Wrap(
                      spacing: 6,
                      runSpacing: 2,
                      children: [
                        for (final r in CameraRatio.values)
                          ChoiceChip(
                            visualDensity: VisualDensity.compact,
                            label: Text(switch (r) {
                              CameraRatio.full => 'Penuh',
                              CameraRatio.r4x3 => '4:3',
                              CameraRatio.r16x9 => '16:9',
                              CameraRatio.r1x1 => '1:1',
                            }),
                            selected: _ratio == r,
                            onSelected: (_) {
                              setState(() => _ratio = r);
                              setSheet(() {});
                              _savePreferences();
                            },
                          ),
                      ],
                    ),
                    label('Kualitas foto & video'),
                    Wrap(
                      spacing: 6,
                      runSpacing: 2,
                      children: [
                        for (final o in _qualityOptions)
                          ChoiceChip(
                            visualDensity: VisualDensity.compact,
                            label: Text(qualityLabels[o.key] ?? o.title),
                            selected: _qualityKey == o.key,
                            onSelected: (_) async {
                              if (_qualityKey == o.key) return;
                              setState(() => _qualityKey = o.key);
                              setSheet(() {});
                              await _savePreferences();
                              await _initializeCamera();
                            },
                          ),
                      ],
                    ),
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text('${q.title}: ${q.subtitle}', style: const TextStyle(fontSize: 11.5, color: Colors.white60)),
                    ),
                    label('Timer'),
                    Wrap(
                      spacing: 6,
                      runSpacing: 2,
                      children: [
                        for (final t in const [0, 3, 5, 10])
                          ChoiceChip(
                            visualDensity: VisualDensity.compact,
                            label: Text(t == 0 ? 'Mati' : '${t}s'),
                            selected: _timerSeconds == t,
                            onSelected: (_) {
                              setState(() => _timerSeconds = t);
                              setSheet(() {});
                              _savePreferences();
                            },
                          ),
                      ],
                    ),
                    SwitchListTile(
                      dense: true,
                      visualDensity: VisualDensity.compact,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Garis bantu (grid)'),
                      value: _gridOn,
                      onChanged: (v) {
                        setState(() => _gridOn = v);
                        setSheet(() {});
                        _savePreferences();
                      },
                    ),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
                          onPressed: () {
                            Navigator.pop(ctx);
                            _showStatus();
                          },
                          icon: const Icon(Icons.fact_check_outlined, size: 18),
                          label: const Text('Status foto', style: TextStyle(fontSize: 13)),
                        ),
                        OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
                          onPressed: () {
                            Navigator.pop(ctx);
                            _openPrintFromDeviceGallery();
                          },
                          icon: const Icon(Icons.print_outlined, size: 18),
                          label: const Text('Cetak dari HP', style: TextStyle(fontSize: 13)),
                        ),
                        OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
                          onPressed: () {
                            Navigator.pop(ctx);
                            _editFromDeviceGallery();
                          },
                          icon: const Icon(Icons.edit_outlined, size: 18),
                          label: const Text('Edit dari HP', style: TextStyle(fontSize: 13)),
                        ),
                        OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
                          onPressed: () {
                            Navigator.pop(ctx);
                            _openStudio();
                          },
                          icon: const Icon(Icons.auto_awesome_motion_outlined, size: 18),
                          label: const Text('Studio', style: TextStyle(fontSize: 13)),
                        ),
                      ],
                    ),
                    label('Lokasi penyimpanan foto & video'),
                    storageTile(false, 'Folder Android', 'Android/data/Com.Camera.dokumentasi/…  •  tidak tampil di Galeri'),
                    storageTile(true, 'Pictures / Camera Dokumentasi', 'Tampil di Galeri Android  •  perlu izin "Akses semua file"'),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
    await _savePreferences();
    _immersive();
  }

  // ───────────────────────── UI ─────────────────────────

  Rect _computeViewport(Size size, EdgeInsets pad) {
    if (_ratio == CameraRatio.full) return Offset.zero & size;
    final top = pad.top + 64;
    final w = size.width;
    final h = math.min(w / _portraitRatio(_ratio), size.height - top - 130);
    return Rect.fromLTWH(0, top, w, math.max(h, 100));
  }

  Widget _previewLayer(Rect rect) {
    final cam = _camera;
    final ready = cam != null && cam.value.isInitialized;
    final vp = rect.size;
    return Positioned.fromRect(
      rect: rect,
      child: ClipRect(
        child: Stack(
          fit: StackFit.expand,
          children: [
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: (d) => _onTapFocus(d.localPosition, vp),
              onScaleStart: (_) => _baseZoom = _zoom,
              onScaleUpdate: (d) {
                if (d.pointerCount >= 2) _setZoom(_baseZoom * d.scale);
              },
              child: AnimatedOpacity(
                opacity: ready ? 1 : 0,
                duration: const Duration(milliseconds: 220),
                child: ready ? _coverPreview(cam!) : const SizedBox.expand(),
              ),
            ),
            if (_gridOn) const IgnorePointer(child: CustomPaint(painter: GridPainter(), size: Size.infinite)),
            if (ready) ..._focusWidgets(vp),
          ],
        ),
      ),
    );
  }

  Widget _coverPreview(CameraController cam) {
    final ps = _previewSize(cam);
    return SizedBox.expand(
      child: FittedBox(
        fit: BoxFit.cover,
        alignment: Alignment.center,
        child: SizedBox(width: ps.width, height: ps.height, child: CameraPreview(cam)),
      ),
    );
  }

  List<Widget> _focusWidgets(Size vp) {
    final fp = _focusPoint;
    if (fp == null) return const [];
    final showSlider = _maxExposure > _minExposure;
    final onRight = fp.dx < vp.width - 110;
    final sliderLeft = onRight ? fp.dx + 46 : fp.dx - 46 - 36;
    final sliderTop = (fp.dy - 70).clamp(0.0, math.max(0.0, vp.height - 140)).toDouble();
    return [
      Positioned(
        left: fp.dx - 34,
        top: fp.dy - 34,
        child: IgnorePointer(
          child: AnimatedOpacity(
            opacity: _focusVisible ? 1 : 0,
            duration: const Duration(milliseconds: 200),
            child: AnimatedScale(
              scale: _focusVisible ? 1 : 1.3,
              duration: const Duration(milliseconds: 200),
              child: Container(
                width: 68,
                height: 68,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: _accent, width: 1.8),
                ),
              ),
            ),
          ),
        ),
      ),
      if (showSlider)
        Positioned(
          left: sliderLeft,
          top: sliderTop,
          child: IgnorePointer(
            ignoring: !_focusVisible,
            child: AnimatedOpacity(
              opacity: _focusVisible ? 1 : 0,
              duration: const Duration(milliseconds: 200),
              child: SizedBox(
                width: 36,
                height: 140,
                child: Column(
                  children: [
                    const Icon(Icons.wb_sunny_outlined, color: _accent, size: 18),
                    Expanded(
                      child: RotatedBox(
                        quarterTurns: 3,
                        child: SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            activeTrackColor: _accent,
                            thumbColor: _accent,
                            inactiveTrackColor: Colors.white38,
                            trackHeight: 2,
                            overlayShape: SliderComponentShape.noOverlay,
                          ),
                          child: Slider(
                            value: _exposure.clamp(_minExposure, _maxExposure).toDouble(),
                            min: _minExposure,
                            max: _maxExposure,
                            onChanged: _setExposure,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
    ];
  }

  Widget _topBar(EdgeInsets pad) {
    final flashIcon = switch (_flash) {
      FlashSetting.off => Icons.flash_off,
      FlashSetting.auto => Icons.flash_auto,
      FlashSetting.on => Icons.flash_on,
      FlashSetting.torch => Icons.flashlight_on,
    };
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: Container(
        padding: EdgeInsets.fromLTRB(10, pad.top + 6, 10, 20),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Colors.black.withValues(alpha: .6), Colors.transparent],
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            _TopIcon(icon: flashIcon, active: _flash != FlashSetting.off, onTap: _cycleFlash),
            _TopIcon(
              icon: _timerSeconds == 0 ? Icons.timer_off_outlined : Icons.timer_outlined,
              label: _timerSeconds == 0 ? null : '${_timerSeconds}s',
              active: _timerSeconds > 0,
              onTap: _cycleTimer,
            ),
            _TopIcon(icon: Icons.aspect_ratio, label: _ratioText, onTap: _cycleRatio),
            _TopIcon(
              icon: _gridOn ? Icons.grid_on : Icons.grid_off,
              active: _gridOn,
              onTap: () {
                setState(() => _gridOn = !_gridOn);
                _savePreferences();
              },
            ),
            _TopIcon(icon: Icons.settings_outlined, onTap: _showSettings),
          ],
        ),
      ),
    );
  }

  List<double> get _zoomStops {
    final s = <double>[];
    if (_minZoom < 0.95) s.add((_minZoom * 10).floor() / 10);
    if (_minZoom <= 1.0 && _maxZoom >= 1.0) s.add(1.0);
    if (_maxZoom >= 2) s.add(2.0);
    if (_maxZoom >= 5) s.add(5.0);
    if (_maxZoom >= 10) s.add(10.0);
    return s;
  }

  Widget _zoomPills() {
    final stops = _zoomStops;
    if (stops.length < 2) return const SizedBox.shrink();
    String fmt(double v) => v == v.roundToDouble() ? '${v.toInt()}x' : '${v.toStringAsFixed(1)}x';
    final items = <Widget>[];
    var matchedAny = false;
    for (final z in stops) {
      final selected = (z - _zoom).abs() < 0.06;
      if (selected) matchedAny = true;
      items.add(_ZoomPill(label: fmt(z), selected: selected, onTap: () => _setZoom(z)));
    }
    if (!matchedAny) {
      final idx = stops.indexWhere((z) => z > _zoom);
      items.insert(idx < 0 ? items.length : idx, _ZoomPill(label: fmt(double.parse(_zoom.toStringAsFixed(1))), selected: true, onTap: () {}));
    }
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(color: Colors.black.withValues(alpha: .4), borderRadius: BorderRadius.circular(22)),
      child: Row(mainAxisSize: MainAxisSize.min, children: items),
    );
  }

  Widget _nameChip() {
    final auto = _naming == NamingMode.auto;
    String text;
    Color color = Colors.white;
    if (auto) {
      final no = _numberController.text.trim();
      if (no.isEmpty) {
        text = _barang.isEmpty ? 'Ketuk: isi NO / import Excel' : 'Ketuk & ketik NO barang';
        color = Colors.white70;
      } else {
        final m = _findBarang(no);
        text = m != null ? '$no · $m' : '$no · tidak ada di Excel';
        if (m == null) color = _accent;
      }
    } else {
      final n = _nameController.text.trim();
      text = n.isEmpty ? 'Ketuk: isi nama manual' : n;
      if (n.isEmpty) color = Colors.white70;
    }
    return GestureDetector(
      onTap: _showNameSheet,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 360),
        padding: const EdgeInsets.fromLTRB(6, 6, 14, 6),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: .5),
          borderRadius: BorderRadius.circular(26),
          border: Border.all(color: Colors.white24),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
              decoration: BoxDecoration(color: auto ? const Color(0xFF1E6FE8) : Colors.white24, borderRadius: BorderRadius.circular(18)),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(auto ? Icons.auto_awesome : Icons.edit, size: 13, color: Colors.white),
                const SizedBox(width: 4),
                Text(auto ? 'AUTO' : 'MANUAL', style: const TextStyle(color: Colors.white, fontSize: 10.5, fontWeight: FontWeight.w800)),
              ]),
            ),
            const SizedBox(width: 10),
            Flexible(
              child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: color, fontSize: 14.5, fontWeight: FontWeight.w700)),
            ),
            const SizedBox(width: 8),
            const Icon(Icons.keyboard_arrow_up, color: Colors.white70, size: 18),
          ],
        ),
      ),
    );
  }

  Widget _shutterButton() {
    return GestureDetector(
      onTap: _videoMode ? (_recording ? _stopRecording : _startRecording) : _takePhoto,
      child: SizedBox(
        width: 82,
        height: 82,
        child: Stack(
          alignment: Alignment.center,
          children: [
            Container(
              width: 82,
              height: 82,
              decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: Colors.white, width: 4)),
            ),
            AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              width: _recording ? 34 : (_capturing ? 52 : 64),
              height: _recording ? 34 : (_capturing ? 52 : 64),
              decoration: BoxDecoration(
                color: _videoMode ? Colors.red : (_capturing ? Colors.white70 : Colors.white),
                shape: _recording ? BoxShape.rectangle : BoxShape.circle,
                borderRadius: _recording ? BorderRadius.circular(8) : null,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _modePill(String text, bool on, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        decoration: BoxDecoration(color: on ? Colors.white : Colors.white24, borderRadius: BorderRadius.circular(20)),
        child: Text(text, style: TextStyle(color: on ? Colors.black : Colors.white, fontWeight: FontWeight.w800, fontSize: 12, letterSpacing: .8)),
      ),
    );
  }

  Widget _modeSwitch() {
    return IgnorePointer(
      ignoring: _recording,
      child: Opacity(
        opacity: _recording ? .4 : 1,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _modePill('FOTO', !_videoMode, () => _setVideoMode(false)),
            const SizedBox(width: 12),
            _modePill('VIDEO', _videoMode, () => _setVideoMode(true)),
          ],
        ),
      ),
    );
  }

  Widget _galleryButton() {
    return GestureDetector(
      onTap: _showGallery,
      child: SizedBox(
        width: 58,
        height: 58,
        child: Stack(
          alignment: Alignment.center,
          children: [
            Container(
              width: 54,
              height: 54,
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: Colors.white, width: 2),
                color: Colors.white12,
              ),
              child: _latestPhoto != null
                  ? (isVideoPath(_latestPhoto!)
                      ? _VideoThumb(file: File(_latestPhoto!), cacheWidth: 160)
                      : Image.file(File(_latestPhoto!), fit: BoxFit.cover, cacheWidth: 160, errorBuilder: (_, __, ___) => const Icon(Icons.photo_library_outlined, color: Colors.white)))
                  : const Icon(Icons.photo_library_outlined, color: Colors.white),
            ),
            if (_savingCount > 0)
              Container(
                width: 54,
                height: 54,
                decoration: BoxDecoration(color: Colors.black45, borderRadius: BorderRadius.circular(14)),
                child: const Center(child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.4, color: Colors.white))),
              ),
            if (_photos.isNotEmpty && _savingCount == 0)
              Positioned(
                right: 0,
                top: 0,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                  decoration: BoxDecoration(color: const Color(0xFF1E6FE8), borderRadius: BorderRadius.circular(10)),
                  child: Text('${_photos.length}', style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w800)),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _bottomControls(EdgeInsets pad) {
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: Container(
        padding: EdgeInsets.fromLTRB(22, 40, 22, math.max(pad.bottom, 12) + 14),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Colors.transparent, Colors.black.withValues(alpha: .72)],
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_recording)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                  decoration: BoxDecoration(color: Colors.red, borderRadius: BorderRadius.circular(20)),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.fiber_manual_record, size: 12, color: Colors.white),
                      const SizedBox(width: 6),
                      Text(_mmss(_recSeconds), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
                    ],
                  ),
                ),
              ),
            _zoomPills(),
            const SizedBox(height: 12),
            _nameChip(),
            const SizedBox(height: 12),
            _modeSwitch(),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(child: Align(alignment: Alignment.centerLeft, child: _galleryButton())),
                _shutterButton(),
                Expanded(
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: GestureDetector(
                      onTap: _switchCamera,
                      child: Container(
                        width: 54,
                        height: 54,
                        decoration: const BoxDecoration(color: Colors.white24, shape: BoxShape.circle),
                        child: const Icon(Icons.flip_camera_android_outlined, color: Colors.white, size: 26),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _permissionView() {
    return Container(
      color: Colors.black,
      alignment: Alignment.center,
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.no_photography_outlined, color: Colors.white70, size: 64),
          const SizedBox(height: 16),
          const Text('Izin kamera diperlukan', style: TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          const Text('Aktifkan izin Kamera untuk Cam Dat di pengaturan HP.', textAlign: TextAlign.center, style: TextStyle(color: Colors.white70)),
          const SizedBox(height: 20),
          FilledButton(onPressed: openAppSettings, child: const Text('BUKA PENGATURAN')),
          TextButton(onPressed: _start, child: const Text('Coba lagi')),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final size = mq.size;
    final pad = mq.viewPadding;
    final viewport = _computeViewport(size, pad);
    _viewportRatio = viewport.width / viewport.height;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarContrastEnforced: false,
        statusBarIconBrightness: Brightness.light,
        systemNavigationBarIconBrightness: Brightness.light,
      ),
      child: Scaffold(
        backgroundColor: Colors.black,
        resizeToAvoidBottomInset: false,
        body: _permissionDenied
            ? _permissionView()
            : Stack(
                fit: StackFit.expand,
                children: [
                  const ColoredBox(color: Colors.black),
                  _previewLayer(viewport),
                  _topBar(pad),
                  _bottomControls(pad),
                  if (_countdown > 0)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: Center(
                          child: Text('$_countdown',
                              style: const TextStyle(color: Colors.white, fontSize: 120, fontWeight: FontWeight.w300, shadows: [Shadow(blurRadius: 16, color: Colors.black54)])),
                        ),
                      ),
                    ),
                  Positioned.fill(
                    child: IgnorePointer(
                      child: AnimatedOpacity(
                        opacity: _shutterFlash ? .75 : 0,
                        duration: const Duration(milliseconds: 90),
                        child: const ColoredBox(color: Colors.black),
                      ),
                    ),
                  ),
                  if (_initializing && _slowInit)
                    const Center(child: CircularProgressIndicator(color: Colors.white54)),
                ],
              ),
      ),
    );
  }
}

class _TopIcon extends StatelessWidget {
  final IconData icon;
  final String? label;
  final bool active;
  final VoidCallback onTap;
  const _TopIcon({required this.icon, required this.onTap, this.label, this.active = false});
  @override
  Widget build(BuildContext context) {
    final color = active ? _accent : Colors.white;
    const shadow = [Shadow(blurRadius: 6, color: Colors.black54)];
    return InkResponse(
      onTap: onTap,
      radius: 28,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: color, size: 25, shadows: shadow),
            if (label != null) ...[
              const SizedBox(width: 4),
              Text(label!, style: TextStyle(color: color, fontSize: 12.5, fontWeight: FontWeight.w800, shadows: shadow)),
            ],
          ],
        ),
      ),
    );
  }
}

class _ZoomPill extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;
  const _ZoomPill({required this.label, required this.selected, required this.onTap});
  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        width: selected ? 46 : 38,
        height: selected ? 38 : 32,
        margin: const EdgeInsets.symmetric(horizontal: 2),
        alignment: Alignment.center,
        decoration: BoxDecoration(color: selected ? Colors.black54 : Colors.transparent, shape: BoxShape.circle),
        child: Text(label, style: TextStyle(color: selected ? _accent : Colors.white, fontSize: selected ? 13 : 12, fontWeight: FontWeight.w800)),
      ),
    );
  }
}

class _InfoBox extends StatelessWidget {
  final Color color;
  final IconData icon;
  final String? title;
  final String text;
  const _InfoBox({required this.color, required this.icon, required this.text, this.title});
  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .16),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withValues(alpha: .5)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: color, size: 22),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (title != null) Text(title!, style: TextStyle(color: Color.lerp(color, Colors.white, .6), fontSize: 11, fontWeight: FontWeight.w800, letterSpacing: .6)),
                Text(text, style: TextStyle(color: Colors.white, fontSize: title != null ? 17 : 13, fontWeight: title != null ? FontWeight.w700 : FontWeight.w500)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class GridPainter extends CustomPainter {
  const GridPainter();
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = Colors.white.withValues(alpha: .35)
      ..strokeWidth = 1;
    canvas.drawLine(Offset(size.width / 3, 0), Offset(size.width / 3, size.height), p);
    canvas.drawLine(Offset(size.width * 2 / 3, 0), Offset(size.width * 2 / 3, size.height), p);
    canvas.drawLine(Offset(0, size.height / 3), Offset(size.width, size.height / 3), p);
    canvas.drawLine(Offset(0, size.height * 2 / 3), Offset(size.width, size.height * 2 / 3), p);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class PhotoStatusPage extends StatelessWidget {
  final Map<String, String> barang;
  final Map<String, List<String>> history;
  const PhotoStatusPage({super.key, required this.barang, required this.history});

  @override
  Widget build(BuildContext context) {
    final keys = barang.keys.toList();
    var done = 0;
    for (final k in keys) { if ((history[k.isEmpty ? k : k.replaceFirst(RegExp(r'^0+'), '').isEmpty ? '0' : k.replaceFirst(RegExp(r'^0+'), '')] ?? const []).isNotEmpty) done++; }
    final pending = keys.length - done;
    return Scaffold(
      appBar: AppBar(title: const Text('STATUS FOTO')),
      body: Column(children: [
        Padding(padding: const EdgeInsets.all(12), child: Row(children: [
          Expanded(child: _StatusCard(title: 'TOTAL', value: '${keys.length}', icon: Icons.inventory_2_outlined)),
          const SizedBox(width: 8),
          Expanded(child: _StatusCard(title: 'SUDAH', value: '$done', icon: Icons.check_circle_outline)),
          const SizedBox(width: 8),
          Expanded(child: _StatusCard(title: 'BELUM', value: '$pending', icon: Icons.pending_outlined)),
        ])),
        Expanded(child: keys.isEmpty ? const Center(child: Text('Import Excel terlebih dahulu.')) : ListView.separated(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 20),
          itemCount: keys.length,
          separatorBuilder: (_, __) => const SizedBox(height: 6),
          itemBuilder: (_, i) {
            final no = keys[i];
            final normalizedNo = no.replaceFirst(RegExp(r'^0+'), '').isEmpty ? '0' : no.replaceFirst(RegExp(r'^0+'), '');
            final count = (history[normalizedNo] ?? const []).length;
            final doneItem = count > 0;
            return Card(child: ListTile(
              leading: CircleAvatar(child: Icon(doneItem ? Icons.check : Icons.hourglass_empty)),
              title: Text(no, style: const TextStyle(fontWeight: FontWeight.bold)),
              subtitle: Text(barang[no] ?? 'Barang'),
              trailing: Text(doneItem ? 'SUDAH DIFOTO\n$count FOTO' : 'BELUM DIFOTO', textAlign: TextAlign.right, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: doneItem ? Colors.green : Colors.orange)),
            ));
          },
        )),
      ]),
    );
  }
}

class _StatusCard extends StatelessWidget {
  final String title, value;
  final IconData icon;
  const _StatusCard({required this.title, required this.value, required this.icon});
  @override
  Widget build(BuildContext context) => Card(child: Padding(padding: const EdgeInsets.all(10), child: Column(children: [Icon(icon), const SizedBox(height: 4), Text(value, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w900)), Text(title, style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700))])));
}

class PhotoGalleryPage extends StatefulWidget {
  final List<File> photos;
  final Future<void> Function() onChanged;
  final Future<List<File>> Function() loadPhotos;
  final Future<void> Function(String oldPath, String newPath)? onRenamed;
  final Future<void> Function()? onPickEdit;
  final Future<void> Function()? onStudio;
  const PhotoGalleryPage({super.key, required this.photos, required this.onChanged, required this.loadPhotos, this.onRenamed, this.onPickEdit, this.onStudio});
  @override
  State<PhotoGalleryPage> createState() => _PhotoGalleryPageState();
}

class _PhotoGalleryPageState extends State<PhotoGalleryPage> {
  late List<File> photos;
  final Set<String> _selected = {};
  bool _selecting = false;
  bool _busy = false;

  // Urutan galeri: 0 = Tanggal, 1 = Nama, 2 = Ukuran. Diingat selama aplikasi terbuka.
  static int _sortField = 0;
  static bool _sortAsc = false;
  final Map<String, FileStat> _stats = {};

  @override
  void initState() {
    super.initState();
    photos = [...widget.photos];
    _loadStats();
    _sortList();
  }

  void _loadStats() {
    _stats.clear();
    for (final f in photos) {
      try {
        _stats[f.path] = f.statSync();
      } catch (_) {}
    }
  }

  void _sortList() {
    int cmp(File a, File b) {
      switch (_sortField) {
        case 1:
          return naturalCompare(fileNameOf(a), fileNameOf(b));
        case 2:
          return (_stats[a.path]?.size ?? 0).compareTo(_stats[b.path]?.size ?? 0);
        default:
          return (_stats[a.path]?.modified ?? DateTime.fromMillisecondsSinceEpoch(0))
              .compareTo(_stats[b.path]?.modified ?? DateTime.fromMillisecondsSinceEpoch(0));
      }
    }

    photos.sort((a, b) {
      final c = cmp(a, b);
      return _sortAsc ? c : -c;
    });
  }

  void _setSort(int field) {
    setState(() {
      if (_sortField == field) {
        _sortAsc = !_sortAsc;
      } else {
        _sortField = field;
        _sortAsc = field == 1; // Nama: A-Z dulu; Tanggal & Ukuran: terbaru/terbesar dulu
      }
      _sortList();
    });
  }

  Widget _sortBar() {
    const labels = ['Tanggal', 'Nama', 'Ukuran'];
    return SizedBox(
      height: 46,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        children: [
          const Center(child: Padding(padding: EdgeInsets.only(right: 8), child: Text('Urutkan:'))),
          for (var i = 0; i < 3; i++)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(
                selected: _sortField == i,
                onSelected: (_) => _setSort(i),
                label: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(labels[i]),
                    const SizedBox(width: 4),
                    Icon(
                      _sortField == i ? (_sortAsc ? Icons.arrow_upward : Icons.arrow_downward) : Icons.swap_vert,
                      size: 16,
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  bool get _allSelected => photos.isNotEmpty && _selected.length == photos.length;

  void _toggle(File f) {
    setState(() {
      if (!_selected.remove(f.path)) _selected.add(f.path);
    });
  }

  void _startSelecting(File f) {
    setState(() {
      _selecting = true;
      _selected.add(f.path);
    });
  }

  void _exitSelecting() {
    setState(() {
      _selecting = false;
      _selected.clear();
    });
  }

  void _toggleAll() {
    setState(() {
      if (_allSelected) {
        _selected.clear();
      } else {
        _selected
          ..clear()
          ..addAll(photos.map((f) => f.path));
      }
    });
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _reload() async {
    final list = await widget.loadPhotos();
    if (!mounted) return;
    final alive = list.map((f) => f.path).toSet();
    setState(() {
      photos = [...list];
      _loadStats();
      _sortList();
      _selected.removeWhere((p) => !alive.contains(p));
      if (photos.isEmpty) {
        _selecting = false;
        _selected.clear();
      }
    });
  }

  /// Ubah nama file (tanpa mengubah isi). Mengembalikan File baru, atau null bila dibatalkan/gagal.
  Future<File?> _renameOne(File file) async {
    final name = fileNameOf(file);
    final dot = name.lastIndexOf('.');
    final stem = dot < 0 ? name : name.substring(0, dot);
    final ext = dot < 0 ? '' : name.substring(dot);
    final newStem = await showDialog<String>(
      context: context,
      builder: (_) => RenameDialog(title: 'Ubah nama file', initial: stem, suffix: ext, okLabel: 'UBAH'),
    );
    if (newStem == null || newStem == stem) return null;
    final dest = File('${file.parent.path}/$newStem$ext');
    if (await dest.exists()) {
      _toast('Nama "$newStem$ext" sudah dipakai.');
      return null;
    }
    try {
      final moved = await file.rename(dest.path);
      await _scanPaths([file.path, moved.path]);
      if (mounted) {
        setState(() {
          final i = photos.indexWhere((f) => f.path == file.path);
          if (i >= 0) photos[i] = moved;
          if (_selected.remove(file.path)) _selected.add(moved.path);
          _stats.remove(file.path);
          try {
            _stats[moved.path] = moved.statSync();
          } catch (_) {}
        });
      }
      await widget.onRenamed?.call(file.path, moved.path);
      return moved;
    } catch (e) {
      _toast('Gagal mengubah nama: $e');
      return null;
    }
  }

  Future<void> _openViewer(int index) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PhotoViewerPage(photos: [...photos], initialIndex: index, onDelete: _deleteOne, onRename: _renameOne),
      ),
    );
    await _reload();
  }

  Future<void> _openPrint(List<File> files, {bool pickFromGallery = false}) async {
    final imgs = files.where((f) => isImagePath(f.path)).toList();
    if (imgs.isEmpty && !pickFromGallery) {
      _toast('Tidak ada foto untuk dicetak (video tidak bisa dicetak).');
      return;
    }
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PrintPage(photos: imgs, loadPhotos: widget.loadPhotos, pickFromGalleryOnStart: pickFromGallery),
      ),
    );
  }

  Future<bool> _deleteOne(File file) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Hapus foto?'),
        content: Text(file.path.split('/').last),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('BATAL')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('HAPUS')),
        ],
      ),
    );
    if (yes != true) return false;
    try {
      await file.delete();
    } catch (_) {}
    await _scanPaths([file.path]);
    if (mounted) setState(() => photos.removeWhere((f) => f.path == file.path));
    await widget.onChanged();
    return true;
  }

  Future<void> _deleteSelected() async {
    final count = _selected.length;
    if (count == 0 || _busy) return;
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Hapus $count foto?'),
        content: const Text('Foto juga akan dihapus dari Galeri HP dan tidak bisa dikembalikan.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('BATAL')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('HAPUS')),
        ],
      ),
    );
    if (yes != true) return;
    setState(() => _busy = true);
    final names = <String>[];
    for (final path in _selected.toList()) {
      try {
        await File(path).delete();
        names.add(path);
      } catch (_) {}
    }
    await _scanPaths(names);
    if (!mounted) return;
    setState(() {
      photos.removeWhere((f) => _selected.contains(f.path));
      _selected.clear();
      _selecting = false;
      _busy = false;
    });
    await widget.onChanged();
    _toast('${names.length} foto dihapus.');
  }

  Future<void> _shareSelected() async {
    if (_selected.isEmpty || _busy) return;
    final paths = photos.where((f) => _selected.contains(f.path)).map((f) => f.path).toList();
    final mode = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text('Bagikan ${paths.length} file', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('Kirim foto langsung'),
              subtitle: const Text('Dikirim apa adanya (WhatsApp, Drive, dll.)'),
              onTap: () => Navigator.pop(ctx, 'direct'),
            ),
            ListTile(
              leading: const Icon(Icons.folder_zip_outlined),
              title: const Text('Kompres ke ZIP dulu'),
              subtitle: const Text('Semua file dijadikan satu .zip, nama bisa Anda tentukan'),
              onTap: () => Navigator.pop(ctx, 'zip'),
            ),
          ],
        ),
      ),
    );
    if (mode == null) return;
    String? zipName;
    if (mode == 'zip') {
      if (!mounted) return;
      zipName = await showDialog<String>(
        context: context,
        builder: (_) => _ZipNameDialog(initial: _zipTimestampName().replaceFirst(RegExp(r'\.zip$'), '')),
      );
      if (zipName == null) return;
    }
    setState(() => _busy = true);
    try {
      if (mode == 'zip') {
        final zip = await _zipFilesNative(paths, zipName ?? _zipTimestampName());
        if (zip == null) throw Exception('ZIP gagal dibuat');
        await _shareFilesNative([zip], 'application/zip');
      } else {
        await _shareFilesNative(paths, paths.any(isVideoPath) ? '*/*' : 'image/*');
      }
    } catch (e) {
      _toast('Gagal membagikan: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _tile(File file) {
    final selected = _selected.contains(file.path);
    return GestureDetector(
      onTap: () {
        if (_selecting) {
          _toggle(file);
        } else {
          _openViewer(photos.indexWhere((f) => f.path == file.path));
        }
      },
      onLongPress: () => _selecting ? _toggle(file) : _startSelecting(file),
      child: Stack(
        fit: StackFit.expand,
        children: [
          isVideoPath(file.path) ? _VideoThumb(file: file) : Image.file(file, fit: BoxFit.cover, cacheWidth: 300),
          if (_selecting)
            Container(
              decoration: BoxDecoration(
                color: selected ? Colors.blue.withValues(alpha: .28) : Colors.transparent,
                border: selected ? Border.all(color: Colors.blue, width: 3) : null,
              ),
            ),
          if (_selecting)
            Positioned(
              left: 6,
              top: 6,
              child: Icon(
                selected ? Icons.check_circle : Icons.radio_button_unchecked,
                color: selected ? Colors.blue : Colors.white,
                size: 24,
                shadows: const [Shadow(blurRadius: 4, color: Colors.black54)],
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_selecting,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _exitSelecting();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: _selecting ? IconButton(icon: const Icon(Icons.close), onPressed: _exitSelecting) : null,
          title: Text(_selecting ? '${_selected.length} dipilih' : 'Galeri (${photos.length})'),
          actions: _selecting
              ? [
                  TextButton.icon(
                    onPressed: photos.isEmpty ? null : _toggleAll,
                    icon: Icon(_allSelected ? Icons.deselect : Icons.select_all),
                    label: Text(_allSelected ? 'Batal semua' : 'Pilih semua'),
                  ),
                ]
              : [
                  if (photos.isNotEmpty)
                    TextButton.icon(
                      onPressed: () => setState(() => _selecting = true),
                      icon: const Icon(Icons.checklist),
                      label: const Text('Pilih'),
                    ),
                  IconButton(
                    tooltip: 'Cetak',
                    onPressed: () => _openPrint(photos, pickFromGallery: photos.isEmpty),
                    icon: const Icon(Icons.print_outlined),
                  ),
                  IconButton(
                    tooltip: 'Studio kreatif (kolase, slideshow, GIF, gabung video)',
                    onPressed: () async {
                      await widget.onStudio?.call();
                      await _reload();
                    },
                    icon: const Icon(Icons.auto_awesome_motion_outlined),
                  ),
                  IconButton(
                    tooltip: 'Edit foto/video dari Galeri HP',
                    onPressed: () async {
                      await widget.onPickEdit?.call();
                      await _reload();
                    },
                    icon: const Icon(Icons.add_photo_alternate_outlined),
                  ),
                  IconButton(onPressed: _reload, icon: const Icon(Icons.refresh)),
                ],
        ),
        body: Stack(
          children: [
            photos.isEmpty
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text('Belum ada foto.'),
                        const SizedBox(height: 14),
                        FilledButton.icon(
                          onPressed: () => _openPrint(const [], pickFromGallery: true),
                          icon: const Icon(Icons.print),
                          label: const Text('Cetak dari Galeri HP'),
                        ),
                        const SizedBox(height: 8),
                        OutlinedButton.icon(
                          onPressed: () async {
                            await widget.onPickEdit?.call();
                            await _reload();
                          },
                          icon: const Icon(Icons.edit),
                          label: const Text('Edit dari Galeri HP'),
                        ),
                      ],
                    ),
                  )
                : Column(
                    children: [
                      _sortBar(),
                      Expanded(
                        child: GridView.builder(
                          padding: const EdgeInsets.all(6),
                          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 3, crossAxisSpacing: 4, mainAxisSpacing: 4),
                          itemCount: photos.length,
                          itemBuilder: (_, i) => _tile(photos[i]),
                        ),
                      ),
                    ],
                  ),
            if (_busy)
              const Positioned.fill(
                child: ColoredBox(color: Color(0x66000000), child: Center(child: CircularProgressIndicator())),
              ),
          ],
        ),
        bottomNavigationBar: _selecting
            ? SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _selected.isEmpty || _busy ? null : _deleteSelected,
                          icon: const Icon(Icons.delete_outline),
                          label: const Text('HAPUS'),
                          style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48), foregroundColor: Colors.red, padding: const EdgeInsets.symmetric(horizontal: 8)),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: FilledButton.tonalIcon(
                          onPressed: _selected.isEmpty || _busy
                              ? null
                              : () => _openPrint(photos.where((f) => _selected.contains(f.path)).toList()),
                          icon: const Icon(Icons.print),
                          label: const Text('CETAK'),
                          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48), padding: const EdgeInsets.symmetric(horizontal: 8)),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: _selected.isEmpty || _busy ? null : _shareSelected,
                          icon: const Icon(Icons.share),
                          label: const Text('BAGIKAN'),
                          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48), padding: const EdgeInsets.symmetric(horizontal: 8)),
                        ),
                      ),
                    ],
                  ),
                ),
              )
            : null,
      ),
    );
  }
}

class PhotoViewerPage extends StatefulWidget {
  final List<File> photos;
  final int initialIndex;
  final Future<bool> Function(File file) onDelete;
  final Future<File?> Function(File file)? onRename;
  const PhotoViewerPage({super.key, required this.photos, required this.initialIndex, required this.onDelete, this.onRename});
  @override
  State<PhotoViewerPage> createState() => _PhotoViewerPageState();
}

class _PhotoViewerPageState extends State<PhotoViewerPage> {
  late final PageController _controller;
  late List<File> _photos;
  late int _index;
  bool _zoomed = false;

  @override
  void initState() {
    super.initState();
    _photos = [...widget.photos];
    _index = widget.initialIndex.clamp(0, math.max(0, _photos.length - 1)).toInt();
    _controller = PageController(initialPage: _index);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  File get _current => _photos[_index];

  String _displayName(File f) => f.path.split(Platform.pathSeparator).last.replaceFirst(RegExp(r'\.[^.]+$'), '');

  Future<void> _delete() async {
    final file = _current;
    final ok = await widget.onDelete(file);
    if (!ok || !mounted) return;
    setState(() {
      _photos.removeWhere((f) => f.path == file.path);
      _zoomed = false;
    });
    if (_photos.isEmpty) {
      Navigator.pop(context);
      return;
    }
    final ni = math.min(_index, _photos.length - 1);
    setState(() => _index = ni);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_controller.hasClients) _controller.jumpToPage(ni);
    });
  }

  Future<void> _edit() async {
    final file = _current;
    final changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => isVideoPath(file.path) ? VideoEditorPage(file: file) : PhotoEditorPage(file: file)),
    );
    if (changed == true && mounted) Navigator.pop(context);
  }

  Future<void> _rename() async {
    final f = await widget.onRename?.call(_current);
    if (f != null && mounted) setState(() => _photos[_index] = f);
  }

  @override
  Widget build(BuildContext context) {
    if (_photos.isEmpty) return const Scaffold(backgroundColor: Colors.black);
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text('${_index + 1} / ${_photos.length}'),
      ),
      body: Column(
        children: [
          Expanded(
            child: PageView.builder(
              controller: _controller,
              physics: _zoomed ? const NeverScrollableScrollPhysics() : const PageScrollPhysics(),
              itemCount: _photos.length,
              onPageChanged: (i) => setState(() {
                _index = i;
                _zoomed = false;
              }),
              itemBuilder: (_, i) => isVideoPath(_photos[i].path)
                  ? _VideoPage(key: ValueKey(_photos[i].path), file: _photos[i], active: i == _index)
                  : _ZoomablePhoto(
                      key: ValueKey(_photos[i].path),
                      file: _photos[i],
                      onZoomChanged: (z) {
                        if (z != _zoomed && mounted) setState(() => _zoomed = z);
                      },
                    ),
            ),
          ),
          Container(
            width: double.infinity,
            color: const Color(0xFF111111),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Text(
              _displayName(_current),
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700),
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
              child: Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(onPressed: _edit, icon: const Icon(Icons.edit), label: const Text('EDIT')),
                  ),
                  const SizedBox(width: 10),
                  IconButton.filled(tooltip: 'Ubah nama', onPressed: _rename, icon: const Icon(Icons.drive_file_rename_outline)),
                  const SizedBox(width: 6),
                  IconButton.filled(
                    onPressed: () async {
                      try {
                        await _shareFilesNative([_current.path], isVideoPath(_current.path) ? 'video/*' : 'image/*');
                      } catch (_) {}
                    },
                    icon: const Icon(Icons.share),
                  ),
                  const SizedBox(width: 6),
                  IconButton.filled(onPressed: _delete, icon: const Icon(Icons.delete_outline)),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _VideoPage extends StatefulWidget {
  final File file;
  final bool active;
  const _VideoPage({super.key, required this.file, required this.active});
  @override
  State<_VideoPage> createState() => _VideoPageState();
}

class _VideoPageState extends State<_VideoPage> {
  late final VideoPlayerController _vc;
  bool _ready = false;
  bool _error = false;

  @override
  void initState() {
    super.initState();
    _vc = VideoPlayerController.file(widget.file);
    _vc.addListener(() {
      if (mounted) setState(() {});
    });
    _vc.initialize().then((_) {
      if (mounted) setState(() => _ready = true);
    }).catchError((_) {
      if (mounted) setState(() => _error = true);
    });
  }

  @override
  void didUpdateWidget(covariant _VideoPage old) {
    super.didUpdateWidget(old);
    if (old.active && !widget.active) _vc.pause(); // geser ke file lain: hentikan video
  }

  @override
  void dispose() {
    _vc.dispose();
    super.dispose();
  }

  Future<void> _toggle() async {
    if (_vc.value.isPlaying) {
      await _vc.pause();
    } else {
      if (_vc.value.position >= _vc.value.duration) await _vc.seekTo(Duration.zero);
      await _vc.play();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_error) return const Center(child: Text('Video tidak dapat diputar.', style: TextStyle(color: Colors.white70)));
    if (!_ready) return const Center(child: CircularProgressIndicator());
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _toggle,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Center(child: AspectRatio(aspectRatio: _vc.value.aspectRatio, child: VideoPlayer(_vc))),
          if (!_vc.value.isPlaying) const Icon(Icons.play_circle_fill, size: 76, color: Colors.white70),
          Positioned(
            left: 12,
            right: 12,
            bottom: 6,
            child: VideoProgressIndicator(_vc, allowScrubbing: true, padding: const EdgeInsets.symmetric(vertical: 12)),
          ),
        ],
      ),
    );
  }
}

class _ZoomablePhoto extends StatefulWidget {
  final File file;
  final ValueChanged<bool> onZoomChanged;
  const _ZoomablePhoto({super.key, required this.file, required this.onZoomChanged});
  @override
  State<_ZoomablePhoto> createState() => _ZoomablePhotoState();
}

class _ZoomablePhotoState extends State<_ZoomablePhoto> {
  final TransformationController _tc = TransformationController();
  bool _zoomed = false;

  @override
  void initState() {
    super.initState();
    _tc.addListener(() {
      final z = _tc.value.getMaxScaleOnAxis() > 1.02;
      if (z != _zoomed) {
        _zoomed = z;
        widget.onZoomChanged(z);
      }
    });
  }

  @override
  void dispose() {
    _tc.dispose();
    super.dispose();
  }

  void _toggleZoom(Size size) {
    if (_zoomed) {
      _tc.value = Matrix4.identity();
    } else {
      const s = 2.5;
      _tc.value = Matrix4.translationValues(-size.width * (s - 1) / 2, -size.height * (s - 1) / 2, 0) *
          Matrix4.diagonal3Values(s, s, 1);
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (_, c) => GestureDetector(
        onDoubleTap: () => _toggleZoom(c.biggest),
        child: InteractiveViewer(
          transformationController: _tc,
          minScale: 1,
          maxScale: 6,
          child: SizedBox(
            width: c.maxWidth,
            height: c.maxHeight,
            child: Image.file(
              widget.file,
              fit: BoxFit.contain,
              cacheWidth: 2400,
              filterQuality: FilterQuality.medium,
              errorBuilder: (_, __, ___) => const Center(child: Icon(Icons.broken_image, color: Colors.white54, size: 48)),
            ),
          ),
        ),
      ),
    );
  }
}
