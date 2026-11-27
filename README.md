# Kualitas Udara

**Kualitas Udara** adalah aplikasi Flutter untuk melihat perkiraan kualitas udara berdasarkan lokasi. Pengguna dapat mencari kabupaten, kota, atau kecamatan di Indonesia, serta kota di luar negeri. Hasil pencarian menampilkan nilai **US Air Quality Index (US AQI)** dan kategorinya. Semakin tinggi nilai AQI, semakin buruk kualitas udara di wilayah tersebut.

Proyek ini dikembangkan untuk tugas mata kuliah **Pemrograman Mobile**.

## Fitur utama

| Fitur | Kegunaan |
| --- | --- |
| Pencarian wilayah Indonesia | Mencari lokasi hingga tingkat kecamatan, misalnya Kecamatan Somba Opu di Kabupaten Gowa. |
| Saran nama wilayah | Membantu menemukan lokasi ketika ejaannya kurang tepat, misalnya `Goa` untuk `Gowa`. |
| Pencarian kota dunia | Mencari kota di luar Indonesia melalui layanan geocoding Open-Meteo. |
| Informasi kualitas udara | Menampilkan nilai US AQI dan kategorinya berdasarkan koordinat lokasi yang dipilih. |
| Penyimpanan lokasi terakhir | Mengingat lokasi yang terakhir dipilih saat pengguna membuka kembali aplikasi. |

## Cara menggunakan aplikasi

1. Buka aplikasi dan pilih pencarian **Indonesia** atau **Dunia**.
2. Ketik nama wilayah. Untuk mencoba pencarian kecamatan, masukkan `Somba Opu` pada pencarian Indonesia.
3. Pilih lokasi yang sesuai dari hasil pencarian.
4. Lihat nilai US AQI dan kategori kualitas udara untuk lokasi tersebut.

Data kualitas udara berasal dari estimasi model untuk area di sekitar koordinat pilihan. Dua kecamatan yang berdekatan dapat menampilkan nilai AQI yang sama.

## Teknologi dan implementasi

| Komponen | Penerapan |
| --- | --- |
| Flutter dan Dart | Membangun antarmuka serta mengelola pencarian dan pemilihan lokasi. |
| REST API | Paket `http` mengirim permintaan ke Open-Meteo untuk mencari kota dan mengambil data kualitas udara. |
| Antarmuka asinkron | `FutureBuilder` menampilkan status pemuatan, hasil, atau pesan kesalahan sesuai proses pengambilan data. |
| Penyimpanan lokal | Paket `shared_preferences` menyimpan lokasi terakhir pada perangkat pengguna. |
| Data wilayah Indonesia | Data referensi GeoNames mendukung pencarian nama wilayah hingga tingkat kecamatan. |

## Menjalankan proyek

Siapkan **Git** dan **Flutter SDK**, lalu jalankan perintah berikut di terminal:

```bash
git clone https://github.com/HanzalahnurSolikhin/kualitas-udara.git
cd kualitas-udara
flutter pub get
```

Untuk menjalankan aplikasi di **Chrome**:

```bash
flutter run -d chrome
```

Untuk menjalankan aplikasi di **Android**, siapkan Android SDK, lalu hubungkan ponsel dengan USB debugging aktif atau jalankan emulator. Gunakan perintah berikut untuk melihat ID perangkat:

```bash
flutter devices
```

Ganti `ID_PERANGKAT` dengan ID Android yang muncul:

```bash
flutter run -d ID_PERANGKAT
```

Akses internet diperlukan untuk mengambil data kualitas udara dan mencari kota melalui Open-Meteo.

## Pengujian

Jalankan analisis kode dan pengujian otomatis dari folder proyek:

```bash
flutter analyze
flutter test
```

Salah satu skenario pengujian memastikan bahwa saat pengguna memilih kecamatan, aplikasi meminta AQI menggunakan koordinat kecamatan tersebut.

## Membuat APK Android

Untuk membuat APK versi debug yang dapat dipasang dan diuji pada perangkat Android:

```bash
flutter build apk --debug
```

File APK akan tersedia di `build/app/outputs/flutter-apk/app-debug.apk`.

## Sumber data

- [Open-Meteo Air Quality API](https://open-meteo.com/en/docs/air-quality-api) — estimasi kualitas udara berdasarkan koordinat.
- [Open-Meteo Geocoding API](https://open-meteo.com/en/docs/geocoding-api) — pencarian nama dan koordinat kota.
- [GeoNames](https://www.geonames.org/) — data referensi geografis untuk pencarian wilayah Indonesia.