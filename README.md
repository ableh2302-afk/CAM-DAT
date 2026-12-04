# Cam Dat

Kamera dokumentasi offline dengan penamaan foto otomatis dari data Excel.

## Fitur
- Tampilan kamera ala aplikasi kamera Android: layar penuh, tap untuk fokus, geser untuk exposure, cubit untuk zoom, pilihan zoom 1x/2x/5x
- Rasio: Layar penuh, 4:3, 16:9, 1:1 (hasil foto sama persis dengan yang terlihat di layar)
- Kualitas foto: HD, Full HD, Tinggi (±4K, default), Maksimal
- Flash: mati / auto / nyala / senter; timer 3/5/10 detik; grid
- Penamaan foto:
  - **Otomatis**: ketik NO, nama item muncul dari Excel yang di-import (kolom A = NO, kolom B = Nama). Format: `NO_Nama`, `Nama`, atau `NO`
  - **Manual**: ketik nama bebas; kosong = `FOTO_tanggal_jam`
  - Nama yang sama otomatis diberi akhiran `_1`, `_2`, ...
- Foto disimpan di latar belakang, jadi bisa langsung jepret lagi
- Halaman Status (sudah / belum difoto), galeri, dan editor foto
- **LIST NAMA BARANG** dengan kolom pencarian (NO / nama) di sheet Penamaan Foto; ketuk item untuk memilihnya
- **Preview foto geser kiri-kanan** di galeri, nama foto tampil di bawah, cubit / ketuk dua kali untuk zoom
- **Cetak Thumbnail**: bisa menambah foto dari Galeri Android, pilihan "None (Tanpa Nama)", dan kualitas cetak Standar/Tajam/Tinggi. tombol Cetak di galeri (semua foto, atau foto terpilih). Atur baris/kolom, interval, tinggi nama berkas, mode foto (Tarik / Penuhi Kanvas / Citra Penuh / DPI), ratakan foto, gamma, bingkai, rotasi otomatis, abu-abu, sepia, ukuran & arah kertas

## Build APK
Lewat GitHub: tab **Actions → Build APK → Run workflow**, lalu unduh artifact `cam-dat-apk`.

Atau lokal:
```bash
flutter pub get
flutter build apk --release
```
APK: `build/app/outputs/flutter-apk/app-release.apk`

## Versi 1.1
- Rekam **video** (tombol FOTO / VIDEO di layar kamera), nama file mengikuti penamaan yang sama
- **Satu folder** penyimpanan: pilih *Folder Android* atau *Pictures/Camera Dokumentasi* (tampil di Galeri) di Pengaturan
- Nama file **ZIP** bisa ditentukan sendiri saat membagikan
- Keyboard NO barang: tombol 123 / ABC, dan kolom Manual selalu QWERTY
- ID aplikasi diganti menjadi `Com.Camera.dokumentasi` (folder data: `Android/data/Com.Camera.dokumentasi`)

## Versi 1.2
- **Edit video**: potong durasi, crop (bebas / 1:1 / 4:3 / 16:9 ...), putar & cermin, efek warna, teks, stiker, watermark (teks / tanggal-jam / logo), hilangkan suara, ubah nama (Media3 Transformer)
- **Edit foto**: ditambah Stiker & Watermark, serta nama file hasil edit bisa ditentukan
- **Ubah nama** file foto/video dari galeri tanpa mengubah isi
- Nama otomatis foto & video: `Camera_TanggalWaktu`
- Pengaturan cetak terakhir tersimpan otomatis
- Pengaturan kamera dipadatkan jadi satu layar

## Versi 1.3
- Editor foto ditulis ulang (buka instan, render GPU): potong + luruskan + putar + cermin, 12 filter dengan intensitas, 8 penyesuaian (eksposur, kecerahan, kontras, saturasi, kehangatan, tint, pudar, vinyet) + otomatis, gambar (pena, marker, garis, panah, kotak, oval, nomor), teks, stiker, watermark, sensor blur/mosaik, undo/redo, tahan untuk melihat foto asli
- Edit foto & video dari Galeri HP (sumber mana pun)

## Versi 1.4
- **Hapus objek**: pindai objek otomatis (ML Kit), tongkat ajaib warna, kuas; area dihapus lalu diisi tekstur latar asli (PatchMatch, bukan blur)
- **Hapus latar** untuk pas foto: otomatis (AI), warna, kuas manual; latar merah/biru/putih/warna lain/transparan (PNG); pas foto 3x4; opasitas latar
- Efek tepi: vinyet (intensitas, ukuran, feather), blur tepi, tepi lembut (soft edge)
- Stiker: 16 bentuk vektor berwarna, 10 kategori emoji, impor stiker sendiri
- **Studio Kreatif**: kolase/grid foto, slideshow video dengan 12 efek transisi + Ken Burns, GIF animasi, gabung video

## Versi 1.5
- Hapus objek: mode **Lingkari** (bentuk objek + bayangan dicocokkan otomatis), pengisi latar diperbaiki (tidak ada sisa objek), pengaturan "Perluas area"
- Hapus latar: pemotong baru (warna latar dari tepi foto + segmentasi mengikuti tepi), AI hanya sebagai petunjuk
- Penyesuaian lokal (masking): efek hanya pada area yang dikuas, dengan tepi lembut dan opasitas
- Slideshow & gabung video bisa diberi musik latar; audio campuran ditangani; GIF dari video
