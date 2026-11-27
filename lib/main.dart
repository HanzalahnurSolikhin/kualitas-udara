import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

// API publik Open-Meteo: tidak memerlukan token untuk tugas nonkomersial.
// Indeks yang ditampilkan: US AQI dari estimasi model CAMS, bukan ISPU.
// Snapshot GeoNames: kabupaten/kota + kecamatan/distrik; bukan batas resmi.
part 'indonesia_districts.dart';

void main() => runApp(const MyApp());

class AppError implements Exception {
  const AppError(this.message);
  final String message;
  @override
  String toString() => message;
}

class City {
  const City({
    required this.id,
    required this.name,
    required this.province,
    required this.country,
    required this.kind,
    required this.latitude,
    required this.longitude,
    required this.reference,
    this.aliases = const [],
    this.countryCode = 'ID',
    this.district = '',
  });

  final String id,
      name,
      province,
      country,
      kind,
      reference,
      countryCode,
      district;
  bool get isIndonesia => countryCode.toUpperCase() == 'ID';
  final double latitude, longitude;
  final List<String> aliases;
  String get subtitle => [
    kind,
    district,
    province,
    country,
  ].where((part) => part.isNotEmpty).join(' · ');
  String get fullLabel =>
      [name, district, province, country].where((s) => s.isNotEmpty).join(', ');
  List<String> get keys => {
    normalizeName(name),
    ...aliases.map(normalizeName),
  }.where((s) => s.isNotEmpty).toList();

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'province': province,
    'country': country,
    'country_code': countryCode,
    'district': district,
    'kind': kind,
    'latitude': latitude,
    'longitude': longitude,
    'reference': reference,
    'aliases': aliases,
  };

  factory City.fromJson(Map<String, dynamic> json) {
    final lat = json['latitude'];
    final lon = json['longitude'];
    final name = json['name'];
    if (lat is! num ||
        lon is! num ||
        !lat.isFinite ||
        !lon.isFinite ||
        lat.abs() > 90 ||
        lon.abs() > 180 ||
        name is! String ||
        name.isEmpty) {
      throw const FormatException('Lokasi tidak valid.');
    }
    return City(
      id: '${json['id']}',
      name: name,
      province: '${json['province'] ?? json['admin1'] ?? ''}',
      country: '${json['country'] ?? ''}',
      countryCode:
          '${json['country_code'] ?? (json['country'] == null || json['country'] == 'Indonesia' ? 'ID' : '')}',
      district: '${json['district'] ?? json['admin2'] ?? ''}',
      kind: '${json['kind'] ?? locationKind('${json['feature_code'] ?? ''}')}',
      latitude: lat.toDouble(),
      longitude: lon.toDouble(),
      reference: '${json['reference'] ?? name}',
      aliases: (json['aliases'] as List? ?? []).whereType<String>().toList(),
    );
  }
}

String locationKind(String code) => switch (code) {
  'ADM1' => 'Provinsi / wilayah',
  'ADM2' => 'Kabupaten / kota',
  'ADM3' => 'Kecamatan / distrik',
  'ADM4' => 'Desa / kelurahan',
  _ => 'Permukiman / lokasi',
};

String normalizeName(String value) => value
    .toLowerCase()
    .replaceAll(
      RegExp(
        r'\b(kabupaten|kab\.?|kota|kecamatan|kec\.?|distrik|administrasi|regency)\b',
      ),
      ' ',
    )
    .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

// Damerau-Levenshtein: mendeteksi huruf hilang, berlebih, salah, atau tertukar.
int editDistance(String a, String b) {
  final matrix = List.generate(
    a.length + 1,
    (_) => List<int>.filled(b.length + 1, 0),
  );
  for (var i = 0; i <= a.length; i++) {
    matrix[i][0] = i;
  }
  for (var j = 0; j <= b.length; j++) {
    matrix[0][j] = j;
  }
  for (var i = 1; i <= a.length; i++) {
    for (var j = 1; j <= b.length; j++) {
      final cost = a[i - 1] == b[j - 1] ? 0 : 1;
      matrix[i][j] = math.min(
        math.min(matrix[i - 1][j] + 1, matrix[i][j - 1] + 1),
        matrix[i - 1][j - 1] + cost,
      );
      if (i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1]) {
        matrix[i][j] = math.min(matrix[i][j], matrix[i - 2][j - 2] + 1);
      }
    }
  }
  return matrix[a.length][b.length];
}

class CityMatch {
  const CityMatch(this.city, this.score);
  final City city;
  final int score;
}

final _cachedKeys = <String, List<String>>{};

List<City> searchLocal(String input, {int limit = 8}) {
  final parts = input.split(',');
  final query = normalizeName(parts.first);
  final qualifier = parts.length > 1 ? normalizeName(parts[1]) : '';
  if (query.length < 2 || query.length > 80) return [];
  final ranked = <CityMatch>[];
  final threshold = query.length <= 4
      ? 1
      : query.length <= 8
      ? 2
      : 3;
  for (final city in [...indonesiaCities, ...indonesiaDistricts]) {
    if (qualifier.isNotEmpty &&
        !normalizeName(
          '${city.district} ${city.province} ${city.country}',
        ).contains(qualifier)) {
      continue;
    }
    // Koreksi yang umum dipakai; tetap perlu konfirmasi pengguna.
    var best = query == 'goa' && city.name == 'Gowa' && city.kind == 'Kabupaten'
        ? 1
        : 999;
    for (final key in _cachedKeys.putIfAbsent(city.id, () => city.keys)) {
      int score;
      if (key == query) {
        score = 0;
      } else if (key.startsWith(query)) {
        score = 10 + math.min(key.length - query.length, 9);
      } else {
        if ((query.length - key.length).abs() > threshold) continue;
        final distance = editDistance(query, key);
        score = distance <= threshold ? 30 + distance : 999;
      }
      best = math.min(best, score);
    }
    if (best < 999) ranked.add(CityMatch(city, best));
  }
  ranked.sort((a, b) {
    final score = a.score.compareTo(b.score);
    if (score != 0) return score;
    final level =
        (a.city.kind.contains('distrik') ? 1 : 0) -
        (b.city.kind.contains('distrik') ? 1 : 0);
    return level != 0 ? level : a.city.fullLabel.compareTo(b.city.fullLabel);
  });
  return ranked.take(limit).map((match) => match.city).toList();
}

double? coordinate(dynamic value, double max) =>
    value is num && value.isFinite && value.abs() <= max
    ? value.toDouble()
    : null;

(String, Color) aqiCategory(double value) {
  final aqi = value.round();
  if (aqi <= 50) return ('Baik', const Color(0xFF237A36));
  if (aqi <= 100) return ('Sedang', const Color(0xFF8A6500));
  if (aqi <= 150) {
    return ('Tidak sehat bagi kelompok sensitif', Colors.deepOrange);
  }
  if (aqi <= 200) return ('Tidak sehat', const Color(0xFFC62828));
  if (aqi <= 300) return ('Sangat tidak sehat', Colors.purple);
  return ('Berbahaya', const Color(0xFF7E0023));
}

class AirReading {
  const AirReading(
    this.city,
    this.aqi,
    this.time,
    this.timezone,
    this.pm25,
    this.pm10, {
    this.gridLatitude,
    this.gridLongitude,
  });
  final City city;
  final double aqi;
  final String time, timezone;
  final double? pm25, pm10, gridLatitude, gridLongitude;

  factory AirReading.fromJson(City city, Map<String, dynamic> json) {
    final current = json['current'];
    if (current is! Map ||
        current['us_aqi'] is! num ||
        !(current['us_aqi'] as num).isFinite ||
        current['us_aqi'] < 0 ||
        current['time'] is! String ||
        DateTime.tryParse(current['time'] as String) == null) {
      throw const AppError('AQI pada koordinat ini belum tersedia.');
    }
    double? number(dynamic value) =>
        value is num && value.isFinite && value >= 0 ? value.toDouble() : null;
    return AirReading(
      city,
      (current['us_aqi'] as num).toDouble(),
      current['time'] as String,
      '${json['timezone'] ?? 'Waktu lokal'}',
      number(current['pm2_5']),
      number(current['pm10']),
      gridLatitude: coordinate(json['latitude'], 90),
      gridLongitude: coordinate(json['longitude'], 180),
    );
  }
}

class AirApi {
  AirApi({http.Client? client}) : _client = client ?? http.Client();
  final http.Client _client;
  void close() => _client.close();

  Future<Map<String, dynamic>> _json(Uri uri) async {
    try {
      final response = await _client
          .get(uri)
          .timeout(const Duration(seconds: 20));
      if (response.statusCode == 429) {
        throw const AppError('Batas permintaan API tercapai. Coba lagi nanti.');
      }
      if (response.statusCode != 200) {
        throw AppError('Server gagal merespons (HTTP ${response.statusCode}).');
      }
      final json = jsonDecode(utf8.decode(response.bodyBytes));
      if (json is! Map<String, dynamic> || json['error'] == true) {
        throw const AppError('Respons API tidak sesuai. Silakan coba lagi.');
      }
      return json;
    } on TimeoutException {
      throw const AppError(
        'Waktu tunggu habis. Periksa internet lalu coba lagi.',
      );
    } on http.ClientException {
      throw const AppError(
        'Tidak dapat menghubungi API. Periksa koneksi internet.',
      );
    } on FormatException {
      throw const AppError('Data server tidak dapat dibaca.');
    }
  }

  Future<List<City>> search(String query, {required bool worldwide}) async {
    final json = await _json(
      Uri.https('geocoding-api.open-meteo.com', '/v1/search', {
        'name': query,
        'count': '100',
        'language': 'id',
        'format': 'json',
        if (!worldwide) 'countryCode': 'ID',
      }),
    );
    final raw = json['results'];
    if (raw == null) return [];
    if (raw is! List) throw const AppError('Daftar lokasi tidak dapat dibaca.');
    return raw
        .whereType<Map<String, dynamic>>()
        .map(City.fromJson)
        .where(
          (city) => worldwide
              ? city.countryCode.isNotEmpty && !city.isIndonesia
              : city.isIndonesia,
        )
        .take(12)
        .toList();
  }

  Future<AirReading> fetch(City city) async {
    final json = await _json(
      Uri.https('air-quality-api.open-meteo.com', '/v1/air-quality', {
        'latitude': '${city.latitude}',
        'longitude': '${city.longitude}',
        'current': 'us_aqi,pm2_5,pm10',
        'timezone': 'auto',
        'domains': 'cams_global',
      }),
    );
    return AirReading.fromJson(city, json);
  }
}

abstract class LocationStore {
  Future<City?> read();
  Future<String?> readLegacy();
  Future<void> save(City city);
}

class PreferencesStore implements LocationStore {
  final _prefs = SharedPreferencesAsync();
  @override
  Future<City?> read() async {
    final raw = await _prefs.getString('last_location_v2');
    if (raw == null) return null;
    return City.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  }

  @override
  Future<String?> readLegacy() => _prefs.getString('last_city');
  @override
  Future<void> save(City city) async {
    await _prefs.setString('last_location_v2', jsonEncode(city.toJson()));
    await _prefs.setString('last_city', city.name);
  }
}

class MyApp extends StatelessWidget {
  const MyApp({super.key, this.api, this.store});
  final AirApi? api;
  final LocationStore? store;
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Cek Udara',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      useMaterial3: true,
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF00796B)),
      scaffoldBackgroundColor: const Color(0xFFF3F7F7),
    ),
    home: AirQualityPage(api: api, store: store),
  );
}

class AirQualityPage extends StatefulWidget {
  const AirQualityPage({super.key, this.api, this.store});
  final AirApi? api;
  final LocationStore? store;
  @override
  State<AirQualityPage> createState() => _AirQualityPageState();
}

class _AirQualityPageState extends State<AirQualityPage> {
  final _controller = TextEditingController();
  late final AirApi _api;
  late final LocationStore _store;
  Timer? _debounce;
  int _searchVersion = 0;
  bool _restoring = true, _suggesting = false, _worldwide = false;
  City? _selected;
  String? _lastCity, _lookupError, _storageWarning;
  List<City> _suggestions = [];
  Future<AirReading>? _reading;

  @override
  void initState() {
    super.initState();
    _api = widget.api ?? AirApi();
    _store = widget.store ?? PreferencesStore();
    _restore();
  }

  Future<void> _restore() async {
    City? city;
    String? legacy, warning;
    try {
      city = await _store.read();
      legacy = city == null ? await _store.readLegacy() : null;
    } catch (_) {
      warning = 'Penyimpanan kota terakhir belum dapat dibaca.';
    }
    if (!mounted) return;
    setState(() {
      _selected = city;
      _worldwide = city != null && !city.isIndonesia;
      _controller.text = city?.name ?? legacy ?? '';
      _lastCity = city?.fullLabel ?? legacy;
      _storageWarning = warning;
      _restoring = false;
    });
  }

  void _onChanged(String query) {
    _debounce?.cancel();
    final version = ++_searchVersion;
    setState(() {
      _selected = null;
      _reading = null;
      _lookupError = null;
      _suggestions = _worldwide ? [] : searchLocal(query);
      _suggesting = false;
    });
    // Selalu lengkapi daftar lokal dengan pencarian online setelah debounce.
    // Jangan campur Indonesia ke mode Dunia.
    if ((_worldwide ? query.trim() : normalizeName(query.split(',').first))
            .length >=
        2) {
      setState(() => _suggesting = true);
      _debounce = Timer(
        const Duration(milliseconds: 400),
        () => _lookupOnline(query, version),
      );
    }
  }

  Future<void> _lookupOnline(String query, int version) async {
    try {
      final parts = query.trim().split(',');
      final onlineQuery = _worldwide
          ? query.trim()
          : [normalizeName(parts.first), ...parts.skip(1)].join(',');
      final places = await _api.search(onlineQuery, worldwide: _worldwide);
      if (!mounted || version != _searchVersion) return;
      setState(() {
        final ids = _suggestions.map((city) => city.id).toSet();
        final visible = places.where(
          (city) => _worldwide
              ? city.countryCode.isNotEmpty && !city.isIndonesia
              : city.isIndonesia,
        );
        _suggestions = [
          ..._suggestions,
          ...visible.where((city) => ids.add(city.id)),
        ].take(12).toList();
        _suggesting = false;
      });
    } catch (error) {
      if (!mounted || version != _searchVersion) return;
      setState(() {
        _lookupError = error is AppError
            ? error.message
            : 'Pencarian lokasi gagal.';
        _suggesting = false;
      });
    }
  }

  void _search() {
    final query = _controller.text.trim();
    if (query.length < 2) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Ketik nama lokasi minimal 2 karakter.')),
      );
      return;
    }
    if (query.length > 80) return;
    if (_selected != null) {
      _select(_selected!);
      return;
    }
    final key = normalizeName(query.split(',').first);
    final matches = _suggestions; // Pengguna tetap memilih lokasi yang ambigu.
    final exact = matches
        .where((city) => normalizeName(city.name) == key)
        .toList();
    if (exact.length == 1 && !_worldwide) {
      _select(exact.single);
      return;
    }
    // Salah ketik/ambigu: tampilkan pilihan; jangan diam-diam ganti lokasi.
    _onChanged(query);
  }

  void _select(City city) {
    _debounce?.cancel();
    ++_searchVersion;
    FocusScope.of(context).unfocus();
    setState(() {
      _controller.text = city.name;
      _selected = city;
      _suggestions = [];
      _suggesting = false;
      _lookupError = null;
      _storageWarning = null;
      _reading = _fetchAndRemember(city);
    });
  }

  Future<AirReading> _fetchAndRemember(City city) async {
    try {
      await _store.save(city);
      if (mounted) setState(() => _lastCity = city.fullLabel);
    } catch (_) {
      if (mounted) setState(() => _storageWarning = 'Lokasi gagal disimpan.');
    }
    return _api.fetch(city);
  }

  Widget _message(String message, {bool error = false}) => Card(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        children: [
          Icon(
            error ? Icons.error_outline : Icons.location_searching,
            size: 40,
            color: error ? Colors.deepOrange : Colors.teal,
          ),
          const SizedBox(height: 12),
          Text(message, textAlign: TextAlign.center),
        ],
      ),
    ),
  );

  Widget _results(AirReading data) {
    final (label, color) = aqiCategory(data.aqi);
    String concentration(double? value) =>
        value == null ? 'Tidak tersedia' : '${value.toStringAsFixed(1)} µg/m³';
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              data.city.name,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 25, fontWeight: FontWeight.bold),
            ),
            Text(data.city.subtitle, textAlign: TextAlign.center),
            const SizedBox(height: 20),
            Text(
              '${data.aqi.round()}',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 76,
                fontWeight: FontWeight.bold,
                color: color,
              ),
            ),
            const Text('US AQI · Estimasi model', textAlign: TextAlign.center),
            const SizedBox(height: 12),
            Text(
              label,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.bold,
                color: color,
              ),
            ),
            const SizedBox(height: 20),
            const Divider(),
            const Text(
              'Konsentrasi saat waktu data (bukan angka AQI):',
              style: TextStyle(fontSize: 12, color: Colors.black54),
            ),
            Text('PM2.5: ${concentration(data.pm25)}'),
            Text('PM10: ${concentration(data.pm10)}'),
            const SizedBox(height: 12),
            Text(
              'Waktu data: ${data.time.replaceFirst('T', ' ')} (${data.timezone})',
            ),
            Text('Titik acuan: ${data.city.reference}'),
            Text(
              'Koordinat pilihan: ${data.city.latitude.toStringAsFixed(4)}, '
              '${data.city.longitude.toStringAsFixed(4)}',
            ),
            if (data.gridLatitude != null && data.gridLongitude != null)
              Text(
                'Pusat grid model: ${data.gridLatitude!.toStringAsFixed(4)}, '
                '${data.gridLongitude!.toStringAsFixed(4)}',
              ),
            const SizedBox(height: 14),
            const Text(
              'Nilai ini merupakan estimasi model CAMS pada grid sekitar '
              '45 km secara global. AQI mengikuti koordinat pilihan, bukan rata-rata '
              'resmi seluruh kecamatan/kabupaten atau pengukuran sensor setempat. '
              'Wilayah berdekatan dapat memiliki hasil yang sama. Skala US AQI berbeda '
              'dari ISPU Indonesia.',
              style: TextStyle(fontSize: 12, color: Colors.black54),
            ),
            const SizedBox(height: 12),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text('Arti skala US AQI'),
              children: [
                for (final band in const [
                  (0, '0–50'),
                  (51, '51–100'),
                  (101, '101–150'),
                  (151, '151–200'),
                  (201, '201–300'),
                  (301, '301 ke atas'),
                ])
                  ListTile(
                    dense: true,
                    leading: Icon(
                      Icons.circle,
                      color: aqiCategory(band.$1.toDouble()).$2,
                    ),
                    title: Text(
                      '${band.$2}: ${aqiCategory(band.$1.toDouble()).$1}',
                    ),
                  ),
                const Text(
                  'AQI diambil langsung dari us_aqi API. Nilainya merangkum '
                  'indeks polutan tertinggi, bukan dihitung hanya dari PM2.5 atau PM10 di atas.',
                  style: TextStyle(fontSize: 12, color: Colors.black54),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  void dispose() {
    _debounce?.cancel();
    ++_searchVersion;
    _controller.dispose();
    if (widget.api == null) _api.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Cek Udara'), centerTitle: true),
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 660),
          child: FutureBuilder<AirReading>(
            future: _reading,
            builder: (context, snapshot) {
              final loading =
                  snapshot.connectionState == ConnectionState.waiting;
              final disabled = loading || _restoring;
              final query = _worldwide
                  ? _controller.text.trim().toLowerCase()
                  : normalizeName(_controller.text.split(',').first);
              final firstName = _suggestions.isEmpty
                  ? ''
                  : (_worldwide
                        ? _suggestions.first.name.toLowerCase()
                        : normalizeName(_suggestions.first.name));
              final correction =
                  _suggestions.isNotEmpty &&
                  firstName != query &&
                  !firstName.startsWith(query);
              return ListView(
                padding: const EdgeInsets.all(20),
                children: [
                  const Icon(Icons.air, size: 60, color: Colors.teal),
                  const SizedBox(height: 10),
                  const Text(
                    'Bagaimana udara di kotamu?',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 25, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Cari kota, kabupaten, atau kecamatan, lalu pilih lokasinya.',
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 8,
                    alignment: WrapAlignment.center,
                    children: [
                      ChoiceChip(
                        label: const Text('Indonesia'),
                        selected: !_worldwide,
                        onSelected: disabled
                            ? null
                            : (_) {
                                setState(() => _worldwide = false);
                                _onChanged(_controller.text);
                              },
                      ),
                      ChoiceChip(
                        label: const Text('Dunia'),
                        selected: _worldwide,
                        onSelected: disabled
                            ? null
                            : (_) {
                                setState(() => _worldwide = true);
                                _onChanged(_controller.text);
                              },
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _worldwide
                        ? 'Dunia: hanya lokasi di luar Indonesia.'
                        : 'Indonesia: kabupaten/kota, kecamatan/distrik, dan lokasi online.',
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 12, color: Colors.black54),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: _controller,
                    enabled: !disabled,
                    maxLength: 80,
                    textInputAction: TextInputAction.search,
                    onChanged: _onChanged,
                    onSubmitted: (_) => _search(),
                    decoration: InputDecoration(
                      labelText: 'Nama lokasi',
                      hintText: _worldwide
                          ? 'Contoh: London atau Tokyo'
                          : 'Contoh: Gowa, Somba Opu, atau Makassar',
                      prefixIcon: const Icon(Icons.search),
                      suffixIcon: IconButton(
                        tooltip: 'Hapus pencarian',
                        onPressed: disabled
                            ? null
                            : () {
                                _controller.clear();
                                _onChanged('');
                              },
                        icon: const Icon(Icons.close),
                      ),
                      border: const OutlineInputBorder(),
                      filled: true,
                      fillColor: Colors.white,
                    ),
                  ),
                  if (_selected != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Text('Lokasi pilihan: ${_selected!.fullLabel}'),
                    ),
                  FilledButton.icon(
                    onPressed: disabled ? null : _search,
                    icon: const Icon(Icons.travel_explore),
                    label: Text(
                      loading ? 'Mengambil data...' : 'Cek kualitas udara',
                    ),
                  ),
                  if (_suggesting)
                    const Padding(
                      padding: EdgeInsets.only(top: 12),
                      child: LinearProgressIndicator(),
                    ),
                  if (_lookupError != null)
                    _message(_lookupError!, error: true),
                  if (_suggestions.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    Text(
                      correction
                          ? 'Mungkin maksud Anda ${_suggestions.first.name}?'
                          : 'Pilih lokasi yang sesuai',
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 17,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Card(
                      clipBehavior: Clip.antiAlias,
                      child: Column(
                        children: [
                          for (final city in _suggestions)
                            ListTile(
                              leading: const Icon(
                                Icons.location_on_outlined,
                                color: Colors.teal,
                              ),
                              title: Text(city.name),
                              subtitle: Text(city.subtitle),
                              trailing: const Icon(Icons.chevron_right),
                              onTap: disabled ? null : () => _select(city),
                            ),
                        ],
                      ),
                    ),
                  ] else if (!_suggesting &&
                      !_restoring &&
                      _selected == null &&
                      query.length >= 2 &&
                      _lookupError == null)
                    _message(
                      _worldwide
                          ? 'Lokasi belum ditemukan. Coba ejaan lain atau tambahkan '
                              'negara, misalnya: London, United Kingdom.'
                          : 'Lokasi belum ditemukan. Coba ejaan lain atau tambahkan '
                              'provinsi, misalnya: Somba Opu, Sulawesi Selatan.',
                    ),

                  if (_lastCity != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text('Tersimpan terakhir: $_lastCity'),
                    ),
                  if (_storageWarning != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        _storageWarning!,
                        style: const TextStyle(color: Colors.deepOrange),
                      ),
                    ),
                  const SizedBox(height: 20),
                  // Tiga keadaan FutureBuilder yang diwajibkan pada tugas.
                  if (loading || _restoring)
                    const Padding(
                      padding: EdgeInsets.all(28),
                      child: Column(
                        children: [
                          CircularProgressIndicator(),
                          SizedBox(height: 14),
                          Text('Mohon tunggu...'),
                        ],
                      ),
                    )
                  else if (_reading != null && snapshot.hasError)
                    _message(
                      snapshot.error is AppError
                          ? (snapshot.error as AppError).message
                          : 'Terjadi kesalahan saat memuat data. Silakan coba lagi.',
                      error: true,
                    )
                  else if (_reading != null && snapshot.hasData)
                    _results(snapshot.data!)
                  else if (_suggestions.isEmpty && query.length < 2)
                    _message(
                      'Ketik nama lokasi. Saran ejaan tersedia untuk daftar lokal Indonesia.',
                    ),
                  const SizedBox(height: 20),
                  const SelectableText(
                    'Sumber AQI: Open-Meteo & Copernicus CAMS\n'
                    'https://open-meteo.com/en/docs/air-quality-api\n'
                    'https://www.regional.atmosphere.copernicus.eu/\n'
                    'Nama/koordinat: GeoNames, CC BY 4.0\n'
                    'https://www.geonames.org/\n'
                    'Daftar lokal: 514 kabupaten/kota + Jakarta dan 7.113 kecamatan/distrik '
                    'GeoNames; snapshot 24 Oktober 2026. Bukan daftar wilayah resmi terkini. '
                    'Koordinat memakai pusat pemerintahan jika tersedia, atau titik acuan wilayah.',
                    style: TextStyle(fontSize: 11, color: Colors.black54),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    ),
  );
}

final List<City> indonesiaCities = (jsonDecode(_indonesiaJson) as List)
    .map((row) => City.fromJson(row as Map<String, dynamic>))
    .toList();

const String _indonesiaJson = r'''
[{"id":"1215636","name":"Aceh Barat","province":"Aceh","country":"Indonesia","kind":"Kabupaten","latitude":4.14402,"longitude":96.12664,"reference":"Meulaboh","aliases":["Kabupaten Aceh Barat","Meulaboh"]},{"id":"6701674","name":"Aceh Barat Daya","province":"Aceh","country":"Indonesia","kind":"Kabupaten","latitude":3.73956,"longitude":96.83608,"reference":"Blangpidie","aliases":["Blangpidie","Kabupaten Aceh Barat Daya"]},{"id":"1215635","name":"Aceh Besar","province":"Aceh","country":"Indonesia","kind":"Kabupaten","latitude":5.4,"longitude":95.5,"reference":"Titik acuan Kabupaten Aceh Besar","aliases":["Kabupaten Aceh Besar"]},{"id":"6705241","name":"Aceh Jaya","province":"Aceh","country":"Indonesia","kind":"Kabupaten","latitude":4.6306,"longitude":95.5754,"reference":"Calang","aliases":["Calang","Kabupaten Aceh Jaya"]},{"id":"1215634","name":"Aceh Selatan","province":"Aceh","country":"Indonesia","kind":"Kabupaten","latitude":3.16667,"longitude":97.4,"reference":"Titik acuan Kabupaten Aceh Selatan","aliases":["Kabupaten Aceh Selatan"]},{"id":"6713333","name":"Aceh Singkil","province":"Aceh","country":"Indonesia","kind":"Kabupaten","latitude":2.2874,"longitude":97.7884,"reference":"Singkil","aliases":["Kabupaten Aceh Singkil","Singkil"]},{"id":"6701575","name":"Aceh Tamiang","province":"Aceh","country":"Indonesia","kind":"Kabupaten","latitude":4.30563,"longitude":98.02709,"reference":"Karangbaru","aliases":["Kabupaten Aceh Tamiang","Karangbaru"]},{"id":"1215633","name":"Aceh Tengah","province":"Aceh","country":"Indonesia","kind":"Kabupaten","latitude":4.6212,"longitude":96.8467,"reference":"Takengon","aliases":["Kabupaten Aceh Tengah","Takengon"]},{"id":"1215632","name":"Aceh Tenggara","province":"Aceh","country":"Indonesia","kind":"Kabupaten","latitude":3.33333,"longitude":97.7,"reference":"Titik acuan Kabupaten Aceh Tenggara","aliases":["Kabupaten Aceh Tenggara"]},{"id":"1215631","name":"Aceh Timur","province":"Aceh","country":"Indonesia","kind":"Kabupaten","latitude":4.94952,"longitude":97.77267,"reference":"Idi Rayeuk","aliases":["Idi Rayeuk","Kabupaten Aceh Timur"]},{"id":"1215630","name":"Aceh Utara","province":"Aceh","country":"Indonesia","kind":"Kabupaten","latitude":4.97,"longitude":97.14,"reference":"Titik acuan Kabupaten Aceh Utara","aliases":["Kabupaten Aceh Utara"]},{"id":"1651856","name":"Agam","province":"Sumatera Barat","country":"Indonesia","kind":"Kabupaten","latitude":-0.32545,"longitude":100.06462,"reference":"Lubuk Basung","aliases":["Kabupaten Agam","Lubuk Basung"]},{"id":"1651608","name":"Alor","province":"Nusa Tenggara Timur","country":"Indonesia","kind":"Kabupaten","latitude":-8.2151,"longitude":124.5458,"reference":"Kalabahi","aliases":["Kabupaten Alor","Kalabahi"]},{"id":"1651530","name":"Ambon","province":"Maluku","country":"Indonesia","kind":"Kota","latitude":-3.69583,"longitude":128.18333,"reference":"Ambon","aliases":["Kota Ambon"]},{"id":"1215554","name":"Asahan","province":"Sumatera Utara","country":"Indonesia","kind":"Kabupaten","latitude":2.9845,"longitude":99.6158,"reference":"Kisaran","aliases":["Kabupaten Asahan","Kisaran"]},{"id":"9165711","name":"Asmat","province":"Papua Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-5.54505,"longitude":138.13522,"reference":"Agats","aliases":["Agats","Kabupaten Asmat"]},{"id":"1650818","name":"Badung","province":"Bali","country":"Indonesia","kind":"Kabupaten","latitude":-8.54389,"longitude":115.17,"reference":"Mangupura","aliases":["Kabupaten Badung","Mangupura"]},{"id":"9165684","name":"Balangan","province":"Kalimantan Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-2.3357,"longitude":115.4749,"reference":"Paringin","aliases":["Kabupaten Balangan","Paringin"]},{"id":"1650526","name":"Balikpapan","province":"Kalimantan Timur","country":"Indonesia","kind":"Kota","latitude":-1.26753,"longitude":116.82887,"reference":"Balikpapan","aliases":["Kota Balikpapan"]},{"id":"1215501","name":"Banda Aceh","province":"Aceh","country":"Indonesia","kind":"Kota","latitude":5.54167,"longitude":95.33333,"reference":"Banda Aceh","aliases":["Kota Banda Aceh"]},{"id":"1624916","name":"Bandar Lampung","province":"Lampung","country":"Indonesia","kind":"Kota","latitude":-5.42917,"longitude":105.26111,"reference":"Bandar Lampung","aliases":["Kota Bandar Lampung"]},{"id":"1650352","name":"Bandung","province":"Jawa Barat","country":"Indonesia","kind":"Kabupaten","latitude":-7.03306,"longitude":107.51833,"reference":"Soreang","aliases":["Kabupaten Bandung","Soreang"]},{"id":"6559695","name":"Bandung","province":"Jawa Barat","country":"Indonesia","kind":"Kota","latitude":-6.92222,"longitude":107.60694,"reference":"Bandung","aliases":["Kota Bandung"]},{"id":"7910336","name":"Bandung Barat","province":"Jawa Barat","country":"Indonesia","kind":"Kabupaten","latitude":-6.80361,"longitude":107.27528,"reference":"Ngamprah","aliases":["Kabupaten Bandung Barat","Ngamprah"]},{"id":"6983688","name":"Banggai","province":"Sulawesi Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-0.9516,"longitude":122.7875,"reference":"Luwuk","aliases":["Kabupaten Banggai","Luwuk"]},{"id":"9165691","name":"Banggai Kepulauan","province":"Sulawesi Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-1.3085,"longitude":123.2909,"reference":"Salakan","aliases":["Kabupaten Banggai Kepulauan","Salakan"]},{"id":"9846665","name":"Banggai Laut","province":"Sulawesi Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-1.61841,"longitude":123.49388,"reference":"Titik acuan Kabupaten Banggai Laut","aliases":["Kabupaten Banggai Laut"]},{"id":"1650314","name":"Bangka","province":"Kepulauan Bangka Belitung","country":"Indonesia","kind":"Kabupaten","latitude":-1.85442,"longitude":106.12215,"reference":"Sungailiat","aliases":["Kabupaten Bangka","Sungailiat"]},{"id":"9821906","name":"Bangka Barat","province":"Kepulauan Bangka Belitung","country":"Indonesia","kind":"Kabupaten","latitude":-2.06719,"longitude":105.16228,"reference":"Muntok","aliases":["Kabupaten Bangka Barat","Muntok"]},{"id":"9821904","name":"Bangka Selatan","province":"Kepulauan Bangka Belitung","country":"Indonesia","kind":"Kabupaten","latitude":-2.66803,"longitude":106.01257,"reference":"Titik acuan Kabupaten Bangka Selatan","aliases":["Kabupaten Bangka Selatan"]},{"id":"9821905","name":"Bangka Tengah","province":"Kepulauan Bangka Belitung","country":"Indonesia","kind":"Kabupaten","latitude":-2.49313,"longitude":106.4081,"reference":"Koba","aliases":["Kabupaten Bangka Tengah","Koba"]},{"id":"1650297","name":"Bangkalan","province":"Jawa Timur","country":"Indonesia","kind":"Kabupaten","latitude":-7.0455,"longitude":112.7351,"reference":"Bangkalan","aliases":["Kabupaten Bangkalan"]},{"id":"1650263","name":"Bangli","province":"Bali","country":"Indonesia","kind":"Kabupaten","latitude":-8.4542,"longitude":115.3545,"reference":"Bangli","aliases":["Kabupaten Bangli"]},{"id":"1650231","name":"Banjar","province":"Kalimantan Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-3.4109,"longitude":114.8642,"reference":"Martapura","aliases":["Kabupaten Banjar","Martapura"]},{"id":"9855467","name":"Banjar","province":"Jawa Barat","country":"Indonesia","kind":"Kota","latitude":-7.36996,"longitude":108.53209,"reference":"Titik acuan Kota Banjar","aliases":["Kota Banjar"]},{"id":"1650216","name":"Banjar Baru","province":"Kalimantan Selatan","country":"Indonesia","kind":"Kota","latitude":-3.4406,"longitude":114.8365,"reference":"Banjarbaru","aliases":["Banjarbaru","Kota Banjar Baru"]},{"id":"1650211","name":"Banjarmasin","province":"Kalimantan Selatan","country":"Indonesia","kind":"Kota","latitude":-3.31987,"longitude":114.59075,"reference":"Banjarmasin","aliases":["Kota Banjarmasin"]},{"id":"6380795","name":"Banjarnegara","province":"Jawa Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-7.39611,"longitude":109.69611,"reference":"Banjarnegara","aliases":["Kabupaten Banjarnegara"]},{"id":"1650183","name":"Bantaeng","province":"Sulawesi Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-5.5475,"longitude":119.9509,"reference":"Bantaeng","aliases":["Kabupaten Bantaeng"]},{"id":"1650117","name":"Bantul","province":"Daerah Istimewa Yogyakarta","country":"Indonesia","kind":"Kabupaten","latitude":-7.88806,"longitude":110.32889,"reference":"Bantul","aliases":["Kabupaten Bantul"]},{"id":"9165775","name":"Banyu Asin","province":"Sumatera Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-2.8812,"longitude":104.3943,"reference":"Pangkalan Balai","aliases":["Kabupaten Banyu Asin","Pangkalan Balai"]},{"id":"1650094","name":"Banyumas","province":"Jawa Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-7.42139,"longitude":109.23444,"reference":"Purwokerto","aliases":["Kabupaten Banyumas","Purwokerto"]},{"id":"1650076","name":"Banyuwangi","province":"Jawa Timur","country":"Indonesia","kind":"Kabupaten","latitude":-8.2325,"longitude":114.35755,"reference":"Banyuwangi","aliases":["Kabupaten Banyuwangi"]},{"id":"1649992","name":"Barito Kuala","province":"Kalimantan Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-3.0136,"longitude":114.7687,"reference":"Marabahan","aliases":["Kabupaten Barito Kuala","Marabahan"]},{"id":"1649991","name":"Barito Selatan","province":"Kalimantan Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-1.72139,"longitude":114.8397,"reference":"Buntok","aliases":["Buntok","Kabupaten Barito Selatan"]},{"id":"1649990","name":"Barito Timur","province":"Kalimantan Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-2.1236,"longitude":115.1958,"reference":"Tamiang Layang","aliases":["Kabupaten Barito Timur","Tamiang Layang"]},{"id":"1649989","name":"Barito Utara","province":"Kalimantan Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-0.94734,"longitude":114.8962,"reference":"Muara Teweh","aliases":["Kabupaten Barito Utara","Muara Teweh"]},{"id":"1649975","name":"Barru","province":"Sulawesi Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-4.412,"longitude":119.618,"reference":"Barru","aliases":["Kabupaten Barru"]},{"id":"9849917","name":"Batam","province":"Kepulauan Riau","country":"Indonesia","kind":"Kota","latitude":1.05211,"longitude":104.02851,"reference":"Titik acuan Kota Batam","aliases":["Kota Batam"]},{"id":"1649879","name":"Batang","province":"Jawa Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-6.90778,"longitude":109.73028,"reference":"Batang","aliases":["Kabupaten Batang"]},{"id":"1649863","name":"Batang Hari","province":"Jambi","country":"Indonesia","kind":"Kabupaten","latitude":-1.7,"longitude":103.1,"reference":"Titik acuan Kabupaten Batang Hari","aliases":["Kabupaten Batang Hari"]},{"id":"9849812","name":"Batu","province":"Jawa Timur","country":"Indonesia","kind":"Kota","latitude":-7.83272,"longitude":112.53751,"reference":"Titik acuan Kota Batu","aliases":["Kota Batu"]},{"id":"9821911","name":"Batu Bara","province":"Sumatera Utara","country":"Indonesia","kind":"Kabupaten","latitude":3.1689,"longitude":99.4175,"reference":"Limapuluh","aliases":["Kabupaten Batu Bara","Limapuluh"]},{"id":"6974096","name":"Baubau","province":"Sulawesi Tenggara","country":"Indonesia","kind":"Kota","latitude":-5.477,"longitude":122.6166,"reference":"Titik acuan Kota Baubau","aliases":["Kota Baubau"]},{"id":"1649377","name":"Bekasi","province":"Jawa Barat","country":"Indonesia","kind":"Kabupaten","latitude":-6.26111,"longitude":107.15278,"reference":"Cikarang","aliases":["Cikarang","Kabupaten Bekasi"]},{"id":"6599302","name":"Bekasi","province":"Jawa Barat","country":"Indonesia","kind":"Kota","latitude":-6.26667,"longitude":106.98333,"reference":"Titik acuan Kota Bekasi","aliases":["Kota Bekasi"]},{"id":"1649281","name":"Belitung","province":"Kepulauan Bangka Belitung","country":"Indonesia","kind":"Kabupaten","latitude":-2.86667,"longitude":107.68333,"reference":"Titik acuan Kabupaten Belitung","aliases":["Kabupaten Belitung"]},{"id":"9821907","name":"Belitung Timur","province":"Kepulauan Bangka Belitung","country":"Indonesia","kind":"Kabupaten","latitude":-2.88333,"longitude":108.26667,"reference":"Manggar","aliases":["Kabupaten Belitung Timur","Manggar"]},{"id":"1649264","name":"Belu","province":"Nusa Tenggara Timur","country":"Indonesia","kind":"Kabupaten","latitude":-9.10611,"longitude":124.8925,"reference":"Atambua","aliases":["Atambua","Kabupaten Belu"]},{"id":"6712486","name":"Bener Meriah","province":"Aceh","country":"Indonesia","kind":"Kabupaten","latitude":4.722,"longitude":96.8743,"reference":"Simpang Tiga Redelong","aliases":["Kabupaten Bener Meriah","Simpang Tiga Redelong"]},{"id":"8597074","name":"Bengkalis","province":"Riau","country":"Indonesia","kind":"Kabupaten","latitude":1.46667,"longitude":102.13333,"reference":"Bengkalis","aliases":["Kabupaten Bengkalis"]},{"id":"8740064","name":"Bengkayang","province":"Kalimantan Barat","country":"Indonesia","kind":"Kabupaten","latitude":0.83194,"longitude":109.43589,"reference":"Bengkayang","aliases":["Kabupaten Bengkayang"]},{"id":"1649148","name":"Bengkulu","province":"Bengkulu","country":"Indonesia","kind":"Kota","latitude":-3.80044,"longitude":102.26554,"reference":"Bengkulu","aliases":["Kota Bengkulu"]},{"id":"1649146","name":"Bengkulu Selatan","province":"Bengkulu","country":"Indonesia","kind":"Kabupaten","latitude":-4.4651,"longitude":102.90386,"reference":"Manna","aliases":["Kabupaten Bengkulu Selatan","Manna"]},{"id":"9821946","name":"Bengkulu Tengah","province":"Bengkulu","country":"Indonesia","kind":"Kabupaten","latitude":-3.75,"longitude":102.4225,"reference":"Karang Tinggi","aliases":["Kabupaten Bengkulu Tengah","Karang Tinggi"]},{"id":"1649145","name":"Bengkulu Utara","province":"Bengkulu","country":"Indonesia","kind":"Kabupaten","latitude":-3.4232,"longitude":102.1891,"reference":"Argamakmur","aliases":["Argamakmur","Kabupaten Bengkulu Utara"]},{"id":"1649040","name":"Berau","province":"Kalimantan Timur","country":"Indonesia","kind":"Kabupaten","latitude":2.02889,"longitude":117.11833,"reference":"Titik acuan Kabupaten Berau","aliases":["Kabupaten Berau"]},{"id":"8530432","name":"Biak Numfor","province":"Papua","country":"Indonesia","kind":"Kabupaten","latitude":-1.1767,"longitude":136.082,"reference":"Biak","aliases":["Biak","Kabupaten Biak Numfor"]},{"id":"1648758","name":"Bima","province":"Nusa Tenggara Barat","country":"Indonesia","kind":"Kabupaten","latitude":-8.56114,"longitude":118.66647,"reference":"Godo","aliases":["Godo","Kabupaten Bima"]},{"id":"8659101","name":"Bima","province":"Nusa Tenggara Barat","country":"Indonesia","kind":"Kota","latitude":-8.46728,"longitude":118.75259,"reference":"Titik acuan Kota Bima","aliases":["Kota Bima"]},{"id":"1648725","name":"Binjai","province":"Sumatera Utara","country":"Indonesia","kind":"Kota","latitude":3.6001,"longitude":98.4854,"reference":"Binjai","aliases":["Kota Binjai"]},{"id":"9034776","name":"Bintan","province":"Kepulauan Riau","country":"Indonesia","kind":"Kabupaten","latitude":1.05417,"longitude":104.48,"reference":"Bandar Seri Bentan","aliases":["Bandar Seri Bentan","Kabupaten Bintan"]},{"id":"6729814","name":"Bireuen","province":"Aceh","country":"Indonesia","kind":"Kabupaten","latitude":5.11667,"longitude":96.6,"reference":"Titik acuan Kabupaten Bireuen","aliases":["Kabupaten Bireuen"]},{"id":"1648633","name":"Bitung","province":"Sulawesi Utara","country":"Indonesia","kind":"Kota","latitude":1.44059,"longitude":125.12824,"reference":"Bitung","aliases":["Kota Bitung"]},{"id":"1648579","name":"Blitar","province":"Jawa Timur","country":"Indonesia","kind":"Kabupaten","latitude":-8.13333,"longitude":112.23333,"reference":"Titik acuan Kabupaten Blitar","aliases":["Kabupaten Blitar"]},{"id":"1648578","name":"Blitar","province":"Jawa Timur","country":"Indonesia","kind":"Kota","latitude":-8.1,"longitude":112.16667,"reference":"Titik acuan Kota Blitar","aliases":["Kota Blitar"]},{"id":"1648567","name":"Blora","province":"Jawa Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-6.9698,"longitude":111.4186,"reference":"Blora","aliases":["Kabupaten Blora"]},{"id":"9165686","name":"Boalemo","province":"Gorontalo","country":"Indonesia","kind":"Kabupaten","latitude":0.5273,"longitude":122.3463,"reference":"Tilamuta","aliases":["Kabupaten Boalemo","Tilamuta"]},{"id":"1648471","name":"Bogor","province":"Jawa Barat","country":"Indonesia","kind":"Kabupaten","latitude":-6.48167,"longitude":106.85417,"reference":"Cibinong","aliases":["Cibinong","Kabupaten Bogor"]},{"id":"1648470","name":"Bogor","province":"Jawa Barat","country":"Indonesia","kind":"Kota","latitude":-6.59,"longitude":106.80111,"reference":"Titik acuan Kota Bogor","aliases":["Kota Bogor"]},{"id":"1648450","name":"Bojonegoro","province":"Jawa Timur","country":"Indonesia","kind":"Kabupaten","latitude":-7.1502,"longitude":111.8817,"reference":"Bojonegoro","aliases":["Kabupaten Bojonegoro"]},{"id":"1648339","name":"Bolaang Mongondow","province":"Sulawesi Utara","country":"Indonesia","kind":"Kabupaten","latitude":0.8755,"longitude":124.0098,"reference":"Lolak","aliases":["Kabupaten Bolaang Mongondow","Lolak"]},{"id":"9821949","name":"Bolaang Mongondow Selatan","province":"Sulawesi Utara","country":"Indonesia","kind":"Kabupaten","latitude":0.38981,"longitude":123.98263,"reference":"Molibagu","aliases":["Kabupaten Bolaang Mongondow Selatan","Molibagu"]},{"id":"9821950","name":"Bolaang Mongondow Timur","province":"Sulawesi Utara","country":"Indonesia","kind":"Kabupaten","latitude":0.7654,"longitude":124.6144,"reference":"Tutuyan","aliases":["Kabupaten Bolaang Mongondow Timur","Tutuyan"]},{"id":"9821951","name":"Bolaang Mongondow Utara","province":"Sulawesi Utara","country":"Indonesia","kind":"Kabupaten","latitude":0.9083,"longitude":123.2679,"reference":"Boroko","aliases":["Boroko","Kabupaten Bolaang Mongondow Utara"]},{"id":"9170724","name":"Bombana","province":"Sulawesi Tenggara","country":"Indonesia","kind":"Kabupaten","latitude":-4.62767,"longitude":122.00472,"reference":"Rumbia","aliases":["Kabupaten Bombana","Rumbia"]},{"id":"6829652","name":"Bondowoso","province":"Jawa Timur","country":"Indonesia","kind":"Kabupaten","latitude":-7.9404,"longitude":113.9834,"reference":"Titik acuan Kabupaten Bondowoso","aliases":["Kabupaten Bondowoso"]},{"id":"1648256","name":"Bone","province":"Sulawesi Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-4.5386,"longitude":120.3279,"reference":"Watampone","aliases":["Kabupaten Bone","Watampone"]},{"id":"9165685","name":"Bone Bolango","province":"Gorontalo","country":"Indonesia","kind":"Kabupaten","latitude":0.5325,"longitude":123.14694,"reference":"Suwawa","aliases":["Kabupaten Bone Bolango","Suwawa"]},{"id":"9821952","name":"Bontang","province":"Kalimantan Timur","country":"Indonesia","kind":"Kota","latitude":0.12526,"longitude":117.49603,"reference":"Titik acuan Kota Bontang","aliases":["Kota Bontang"]},{"id":"9166001","name":"Boven Digoel","province":"Papua Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-6.09756,"longitude":140.30649,"reference":"Tanah Merah","aliases":["Kabupaten Boven Digoel","Tanah Merah"]},{"id":"1648083","name":"Boyolali","province":"Jawa Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-7.53306,"longitude":110.59583,"reference":"Boyolali","aliases":["Kabupaten Boyolali"]},{"id":"1648064","name":"Brebes","province":"Jawa Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-6.8691,"longitude":109.0378,"reference":"Brebes","aliases":["Kabupaten Brebes"]},{"id":"1647865","name":"Bukittinggi","province":"Sumatera Barat","country":"Indonesia","kind":"Kota","latitude":-0.30907,"longitude":100.37055,"reference":"Bukittinggi","aliases":["Kota Bukittinggi"]},{"id":"1647803","name":"Buleleng","province":"Bali","country":"Indonesia","kind":"Kabupaten","latitude":-8.25,"longitude":114.95,"reference":"Titik acuan Kabupaten Buleleng","aliases":["Kabupaten Buleleng"]},{"id":"1647738","name":"Bulukumba","province":"Sulawesi Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-5.55,"longitude":120.18333,"reference":"Bulukumba","aliases":["Kabupaten Bulukumba"]},{"id":"8613240","name":"Bulungan","province":"Kalimantan Utara","country":"Indonesia","kind":"Kabupaten","latitude":2.8375,"longitude":117.36528,"reference":"Tanjung Selor","aliases":["Kabupaten Bulungan","Tanjung Selor"]},{"id":"7910349","name":"Bungo","province":"Jambi","country":"Indonesia","kind":"Kabupaten","latitude":-1.49018,"longitude":102.1149,"reference":"Muara Bungo","aliases":["Kabupaten Bungo","Muara Bungo"]},{"id":"1647571","name":"Buol","province":"Sulawesi Tengah","country":"Indonesia","kind":"Kabupaten","latitude":1.15631,"longitude":121.43805,"reference":"Buol","aliases":["Kabupaten Buol"]},{"id":"9165994","name":"Buru","province":"Maluku","country":"Indonesia","kind":"Kabupaten","latitude":-3.26194,"longitude":127.09292,"reference":"Namlea","aliases":["Kabupaten Buru","Namlea"]},{"id":"9821953","name":"Buru Selatan","province":"Maluku","country":"Indonesia","kind":"Kabupaten","latitude":-3.84548,"longitude":126.72619,"reference":"Namrole","aliases":["Kabupaten Buru Selatan","Namrole"]},{"id":"1647498","name":"Buton","province":"Sulawesi Tenggara","country":"Indonesia","kind":"Kabupaten","latitude":-5.4957,"longitude":122.8447,"reference":"Pasar Wajo","aliases":["Kabupaten Buton","Pasar Wajo"]},{"id":"10924520","name":"Buton Selatan","province":"Sulawesi Tenggara","country":"Indonesia","kind":"Kabupaten","latitude":-5.5882,"longitude":122.5964,"reference":"Batauga","aliases":["Batauga","Kabupaten Buton Selatan"]},{"id":"10924541","name":"Buton Tengah","province":"Sulawesi Tenggara","country":"Indonesia","kind":"Kabupaten","latitude":-5.26318,"longitude":122.55104,"reference":"Labungkari","aliases":["Kabupaten Buton Tengah","Labungkari"]},{"id":"9821954","name":"Buton Utara","province":"Sulawesi Tenggara","country":"Indonesia","kind":"Kabupaten","latitude":-4.80098,"longitude":122.98308,"reference":"Buranga","aliases":["Buranga","Kabupaten Buton Utara"]},{"id":"1647148","name":"Ciamis","province":"Jawa Barat","country":"Indonesia","kind":"Kabupaten","latitude":-7.3257,"longitude":108.3534,"reference":"Ciamis","aliases":["Kabupaten Ciamis"]},{"id":"6588980","name":"Cianjur","province":"Jawa Barat","country":"Indonesia","kind":"Kabupaten","latitude":-6.82222,"longitude":107.13944,"reference":"Cianjur","aliases":["Kabupaten Cianjur"]},{"id":"6384572","name":"Cilacap","province":"Jawa Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-7.72639,"longitude":109.00944,"reference":"Cilacap","aliases":["Kabupaten Cilacap"]},{"id":"6758625","name":"Cilegon","province":"Banten","country":"Indonesia","kind":"Kota","latitude":-6.0,"longitude":106.02917,"reference":"Titik acuan Kota Cilegon","aliases":["Kota Cilegon"]},{"id":"1646446","name":"Cimahi","province":"Jawa Barat","country":"Indonesia","kind":"Kota","latitude":-6.88333,"longitude":107.54167,"reference":"Titik acuan Kota Cimahi","aliases":["Kota Cimahi"]},{"id":"1646169","name":"Cirebon","province":"Jawa Barat","country":"Indonesia","kind":"Kabupaten","latitude":-6.76028,"longitude":108.48306,"reference":"Sumber","aliases":["Kabupaten Cirebon","Sumber"]},{"id":"1646168","name":"Cirebon","province":"Jawa Barat","country":"Indonesia","kind":"Kota","latitude":-6.75,"longitude":108.55,"reference":"Titik acuan Kota Cirebon","aliases":["Kota Cirebon"]},{"id":"1215221","name":"Dairi","province":"Sumatera Utara","country":"Indonesia","kind":"Kabupaten","latitude":2.74899,"longitude":98.3127,"reference":"Sidikalang","aliases":["Kabupaten Dairi","Sidikalang"]},{"id":"9821956","name":"Deiyai","province":"Papua Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-4.15287,"longitude":136.40567,"reference":"Titik acuan Kabupaten Deiyai","aliases":["Kabupaten Deiyai"]},{"id":"1215200","name":"Deli Serdang","province":"Sumatera Utara","country":"Indonesia","kind":"Kabupaten","latitude":3.5592,"longitude":98.8733,"reference":"Lubuk Pakam","aliases":["Kabupaten Deli Serdang","Lubuk Pakam"]},{"id":"6739766","name":"Demak","province":"Jawa Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-6.8909,"longitude":110.6396,"reference":"Demak","aliases":["Kabupaten Demak"]},{"id":"1645527","name":"Denpasar","province":"Bali","country":"Indonesia","kind":"Kota","latitude":-8.65,"longitude":115.21667,"reference":"Denpasar","aliases":["Kota Denpasar"]},{"id":"6751097","name":"Depok","province":"Jawa Barat","country":"Indonesia","kind":"Kota","latitude":-6.39611,"longitude":106.81667,"reference":"Titik acuan Kota Depok","aliases":["Kota Depok"]},{"id":"9166041","name":"Dharmasraya","province":"Sumatera Barat","country":"Indonesia","kind":"Kabupaten","latitude":-0.959,"longitude":101.5002,"reference":"Pulau Punjung","aliases":["Kabupaten Dharmasraya","Pulau Punjung"]},{"id":"9821957","name":"Dogiyai","province":"Papua Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-3.96139,"longitude":135.94361,"reference":"Kigamani","aliases":["Kabupaten Dogiyai","Kigamani"]},{"id":"7057508","name":"Dompu","province":"Nusa Tenggara Barat","country":"Indonesia","kind":"Kabupaten","latitude":-8.5365,"longitude":118.4634,"reference":"Dompu","aliases":["Kabupaten Dompu"]},{"id":"1645322","name":"Donggala","province":"Sulawesi Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-0.6723,"longitude":119.7402,"reference":"Donggala","aliases":["Kabupaten Donggala"]},{"id":"9821955","name":"Dumai","province":"Riau","country":"Indonesia","kind":"Kota","latitude":1.61592,"longitude":101.4917,"reference":"Titik acuan Kota Dumai","aliases":["Kota Dumai"]},{"id":"9165995","name":"East Halmahera Regency","province":"Maluku Utara","country":"Indonesia","kind":"Kabupaten","latitude":0.7007,"longitude":128.29197,"reference":"Maba","aliases":["Maba"]},{"id":"9821958","name":"Empat Lawang","province":"Sumatera Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-3.5842,"longitude":103.0772,"reference":"Tebing Tinggi","aliases":["Kabupaten Empat Lawang","Tebing Tinggi"]},{"id":"9165840","name":"Ende","province":"Nusa Tenggara Timur","country":"Indonesia","kind":"Kabupaten","latitude":-8.8432,"longitude":121.6623,"reference":"Ende","aliases":["Kabupaten Ende"]},{"id":"1644905","name":"Enrekang","province":"Sulawesi Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-3.56508,"longitude":119.77025,"reference":"Enrekang","aliases":["Kabupaten Enrekang"]},{"id":"6619356","name":"Fakfak","province":"Papua Barat","country":"Indonesia","kind":"Kabupaten","latitude":-2.92641,"longitude":132.29608,"reference":"Titik acuan Kabupaten Fakfak","aliases":["Kabupaten Fakfak"]},{"id":"1644743","name":"Flores Timur","province":"Nusa Tenggara Timur","country":"Indonesia","kind":"Kabupaten","latitude":-8.3468,"longitude":122.9771,"reference":"Larantuka","aliases":["Kabupaten Flores Timur","Larantuka"]},{"id":"1644408","name":"Garut","province":"Jawa Barat","country":"Indonesia","kind":"Kabupaten","latitude":-7.245,"longitude":107.921,"reference":"Garut","aliases":["Kabupaten Garut"]},{"id":"8224054","name":"Gayo Lues","province":"Aceh","country":"Indonesia","kind":"Kabupaten","latitude":3.9971,"longitude":97.3384,"reference":"Blangkejeren","aliases":["Blangkejeren","Kabupaten Gayo Lues"]},{"id":"1644098","name":"Gianyar","province":"Bali","country":"Indonesia","kind":"Kabupaten","latitude":-8.5435,"longitude":115.3272,"reference":"Gianyar","aliases":["Kabupaten Gianyar"]},{"id":"6960133","name":"Gorontalo","province":"Gorontalo","country":"Indonesia","kind":"Kabupaten","latitude":0.627,"longitude":122.9778,"reference":"Limboto","aliases":["Kabupaten Gorontalo","Limboto"]},{"id":"1643836","name":"Gorontalo","province":"Gorontalo","country":"Indonesia","kind":"Kota","latitude":0.5375,"longitude":123.0625,"reference":"Gorontalo","aliases":["Kota Gorontalo"]},{"id":"9165866","name":"Gorontalo Utara","province":"Gorontalo","country":"Indonesia","kind":"Kabupaten","latitude":0.8348,"longitude":122.915,"reference":"Kwandang","aliases":["Kabupaten Gorontalo Utara","Kwandang"]},{"id":"1643807","name":"Gowa","province":"Sulawesi Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-5.1971,"longitude":119.451,"reference":"Sungguminasa","aliases":["Kabupaten Gowa","Sungguminasa"]},{"id":"6775904","name":"Gresik Regency","province":"Jawa Timur","country":"Indonesia","kind":"Kabupaten","latitude":-7.15389,"longitude":112.65611,"reference":"Gresik","aliases":["Gresik"]},{"id":"1643768","name":"Grobogan","province":"Jawa Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-7.0868,"longitude":110.9158,"reference":"Purwodadi","aliases":["Kabupaten Grobogan","Purwodadi"]},{"id":"1643597","name":"Gunung Mas","province":"Kalimantan Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-1.03333,"longitude":113.56667,"reference":"Titik acuan Kabupaten Gunung Mas","aliases":["Kabupaten Gunung Mas"]},{"id":"1643604","name":"Gunungkidul","province":"Daerah Istimewa Yogyakarta","country":"Indonesia","kind":"Kabupaten","latitude":-7.96556,"longitude":110.60361,"reference":"Wonosari","aliases":["Kabupaten Gunungkidul","Wonosari"]},{"id":"9846663","name":"Gunungsitoli","province":"Sumatera Utara","country":"Indonesia","kind":"Kota","latitude":1.2888,"longitude":97.6143,"reference":"Gunungsitoli","aliases":["Kota Gunungsitoli"]},{"id":"9165708","name":"Halmahera Barat","province":"Maluku Utara","country":"Indonesia","kind":"Kabupaten","latitude":1.06504,"longitude":127.46786,"reference":"Jailolo","aliases":["Jailolo","Kabupaten Halmahera Barat"]},{"id":"7910927","name":"Halmahera Selatan","province":"Maluku Utara","country":"Indonesia","kind":"Kabupaten","latitude":-0.62546,"longitude":127.47808,"reference":"Labuha","aliases":["Kabupaten Halmahera Selatan","Labuha"]},{"id":"1643475","name":"Halmahera Tengah","province":"Maluku Utara","country":"Indonesia","kind":"Kabupaten","latitude":0.32952,"longitude":127.87389,"reference":"Weda","aliases":["Kabupaten Halmahera Tengah","Weda"]},{"id":"9165798","name":"Halmahera Utara","province":"Maluku Utara","country":"Indonesia","kind":"Kabupaten","latitude":1.73194,"longitude":128.00778,"reference":"Titik acuan Kabupaten Halmahera Utara","aliases":["Kabupaten Halmahera Utara"]},{"id":"1643246","name":"Hulu Sungai Selatan","province":"Kalimantan Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-2.7837,"longitude":115.2772,"reference":"Kandangan","aliases":["Kabupaten Hulu Sungai Selatan","Kandangan"]},{"id":"1643245","name":"Hulu Sungai Tengah","province":"Kalimantan Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-2.6,"longitude":115.51667,"reference":"Titik acuan Kabupaten Hulu Sungai Tengah","aliases":["Kabupaten Hulu Sungai Tengah"]},{"id":"1643244","name":"Hulu Sungai Utara","province":"Kalimantan Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-2.43333,"longitude":115.16667,"reference":"Titik acuan Kabupaten Hulu Sungai Utara","aliases":["Kabupaten Hulu Sungai Utara"]},{"id":"9162086","name":"Humbang Hasundutan","province":"Sumatera Utara","country":"Indonesia","kind":"Kabupaten","latitude":2.2588,"longitude":98.7501,"reference":"Dolok Sanggul","aliases":["Dolok Sanggul","Kabupaten Humbang Hasundutan"]},{"id":"1643082","name":"Indragiri Hilir","province":"Riau","country":"Indonesia","kind":"Kabupaten","latitude":-0.3227,"longitude":103.1603,"reference":"Tembilahan","aliases":["Kabupaten Indragiri Hilir","Tembilahan"]},{"id":"1643081","name":"Indragiri Hulu","province":"Riau","country":"Indonesia","kind":"Kabupaten","latitude":-0.53333,"longitude":102.33333,"reference":"Titik acuan Kabupaten Indragiri Hulu","aliases":["Kabupaten Indragiri Hulu"]},{"id":"1643077","name":"Indramayu","province":"Jawa Barat","country":"Indonesia","kind":"Kabupaten","latitude":-6.32639,"longitude":108.32,"reference":"Indramayu","aliases":["Kabupaten Indramayu"]},{"id":"9846664","name":"Intan Jaya","province":"Papua Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-3.74306,"longitude":137.05,"reference":"Sugapa","aliases":["Kabupaten Intan Jaya","Sugapa"]},{"id":"1642911","name":"Jakarta","province":"Daerah Khusus Ibukota Jakarta","country":"Indonesia","kind":"Kota","latitude":-6.21462,"longitude":106.84513,"reference":"Jakarta","aliases":["DKI Jakarta"]},{"id":"1642909","name":"Jakarta Barat","province":"Daerah Khusus Ibukota Jakarta","country":"Indonesia","kind":"Kota","latitude":-6.16667,"longitude":106.75,"reference":"Titik acuan Kota Administrasi Jakarta Barat","aliases":["Kota Administrasi Jakarta Barat"]},{"id":"1642908","name":"Jakarta Pusat","province":"Daerah Khusus Ibukota Jakarta","country":"Indonesia","kind":"Kota","latitude":-6.18333,"longitude":106.83333,"reference":"Titik acuan Kota Administrasi Jakarta Pusat","aliases":["Kota Administrasi Jakarta Pusat"]},{"id":"1642905","name":"Jakarta Selatan","province":"Daerah Khusus Ibukota Jakarta","country":"Indonesia","kind":"Kota","latitude":-6.26667,"longitude":106.80833,"reference":"Titik acuan Kota Administrasi Jakarta Selatan","aliases":["Kota Administrasi Jakarta Selatan"]},{"id":"1642904","name":"Jakarta Timur","province":"Daerah Khusus Ibukota Jakarta","country":"Indonesia","kind":"Kota","latitude":-6.25,"longitude":106.8875,"reference":"Titik acuan Kota Administrasi Jakarta Timur","aliases":["Kota Administrasi Jakarta Timur"]},{"id":"1642903","name":"Jakarta Utara","province":"Daerah Khusus Ibukota Jakarta","country":"Indonesia","kind":"Kota","latitude":-6.13611,"longitude":106.90417,"reference":"Titik acuan Kota Administrasi Jakarta Utara","aliases":["Kota Administrasi Jakarta Utara"]},{"id":"1642857","name":"Jambi","province":"Jambi","country":"Indonesia","kind":"Kota","latitude":-1.6,"longitude":103.61667,"reference":"Jambi City","aliases":["Jambi City","Kota Jambi"]},{"id":"1642655","name":"Jayapura","province":"Papua","country":"Indonesia","kind":"Kabupaten","latitude":-2.5691,"longitude":140.5127,"reference":"Sentani","aliases":["Kabupaten Jayapura","Sentani"]},{"id":"7910936","name":"Jayapura","province":"Papua","country":"Indonesia","kind":"Kota","latitude":-2.53371,"longitude":140.71813,"reference":"Jayapura","aliases":["Kota Jayapura"]},{"id":"1631789","name":"Jayawijaya","province":"Papua Pegunungan","country":"Indonesia","kind":"Kabupaten","latitude":-4.09583,"longitude":138.94806,"reference":"Wamena","aliases":["Kabupaten Jayawijaya","Wamena"]},{"id":"1642587","name":"Jember","province":"Jawa Timur","country":"Indonesia","kind":"Kabupaten","latitude":-8.17211,"longitude":113.69953,"reference":"Jember","aliases":["Kabupaten Jember"]},{"id":"1642584","name":"Jembrana","province":"Bali","country":"Indonesia","kind":"Kabupaten","latitude":-8.31667,"longitude":114.68333,"reference":"Titik acuan Kabupaten Jembrana","aliases":["Kabupaten Jembrana"]},{"id":"1642569","name":"Jeneponto","province":"Sulawesi Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-5.6765,"longitude":119.7484,"reference":"Jeneponto","aliases":["Kabupaten Jeneponto"]},{"id":"1642545","name":"Jepara","province":"Jawa Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-6.5924,"longitude":110.671,"reference":"Jepara","aliases":["Kabupaten Jepara"]},{"id":"1642413","name":"Jombang","province":"Jawa Timur","country":"Indonesia","kind":"Kabupaten","latitude":-7.55,"longitude":112.26667,"reference":"Titik acuan Kabupaten Jombang","aliases":["Kabupaten Jombang"]},{"id":"7910905","name":"Kaimana","province":"Papua Barat","country":"Indonesia","kind":"Kabupaten","latitude":-3.66093,"longitude":133.77451,"reference":"Titik acuan Kabupaten Kaimana","aliases":["Kabupaten Kaimana"]},{"id":"6724202","name":"Kampar","province":"Riau","country":"Indonesia","kind":"Kabupaten","latitude":0.33833,"longitude":101.02361,"reference":"Bangkinang","aliases":["Bangkinang","Kabupaten Kampar"]},{"id":"1641398","name":"Kapuas","province":"Kalimantan Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-1.75,"longitude":114.3,"reference":"Titik acuan Kabupaten Kapuas","aliases":["Kabupaten Kapuas"]},{"id":"1641395","name":"Kapuas Hulu","province":"Kalimantan Barat","country":"Indonesia","kind":"Kabupaten","latitude":0.83333,"longitude":112.93333,"reference":"Putussibau","aliases":["Kabupaten Kapuas Hulu","Putussibau"]},{"id":"7086954","name":"Karang Asem","province":"Bali","country":"Indonesia","kind":"Kabupaten","latitude":-8.45,"longitude":115.61667,"reference":"Amlapura","aliases":["Amlapura","Kabupaten Karang Asem"]},{"id":"6560140","name":"Karanganyar","province":"Jawa Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-7.59833,"longitude":110.94444,"reference":"Karanganyar","aliases":["Kabupaten Karanganyar"]},{"id":"1641133","name":"Karawang","province":"Jawa Barat","country":"Indonesia","kind":"Kabupaten","latitude":-6.30525,"longitude":107.3197,"reference":"Karawang","aliases":["Kabupaten Karawang"]},{"id":"9821909","name":"Karimun","province":"Kepulauan Riau","country":"Indonesia","kind":"Kabupaten","latitude":0.80764,"longitude":103.41911,"reference":"Titik acuan Kabupaten Karimun","aliases":["Kabupaten Karimun"]},{"id":"1214929","name":"Karo","province":"Sumatera Utara","country":"Indonesia","kind":"Kabupaten","latitude":3.1001,"longitude":98.4908,"reference":"Kabanjahe","aliases":["Kabanjahe","Kabupaten Karo"]},{"id":"1640948","name":"Katingan","province":"Kalimantan Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-1.68333,"longitude":113.21667,"reference":"Titik acuan Kabupaten Katingan","aliases":["Kabupaten Katingan"]},{"id":"9828030","name":"Kaur","province":"Bengkulu","country":"Indonesia","kind":"Kabupaten","latitude":-4.79371,"longitude":103.34836,"reference":"Bintuhan","aliases":["Bintuhan","Kabupaten Kaur"]},{"id":"9828031","name":"Kayong Utara","province":"Kalimantan Barat","country":"Indonesia","kind":"Kabupaten","latitude":-1.25,"longitude":109.95,"reference":"Sukadana","aliases":["Kabupaten Kayong Utara","Sukadana"]},{"id":"6376498","name":"Kebumen","province":"Jawa Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-7.66861,"longitude":109.65361,"reference":"Kebumen","aliases":["Kabupaten Kebumen"]},{"id":"1640657","name":"Kediri","province":"Jawa Timur","country":"Indonesia","kind":"Kabupaten","latitude":-7.78333,"longitude":112.11667,"reference":"Titik acuan Kabupaten Kediri","aliases":["Kabupaten Kediri"]},{"id":"1640656","name":"Kediri","province":"Jawa Timur","country":"Indonesia","kind":"Kota","latitude":-7.825,"longitude":112.01667,"reference":"Titik acuan Kota Kediri","aliases":["Kota Kediri"]},{"id":"8531252","name":"Keerom","province":"Papua","country":"Indonesia","kind":"Kabupaten","latitude":-3.11667,"longitude":140.88333,"reference":"Waris","aliases":["Kabupaten Keerom","Waris"]},{"id":"6745680","name":"Kendal","province":"Jawa Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-6.9213,"longitude":110.2022,"reference":"Kendal","aliases":["Kabupaten Kendal"]},{"id":"1640342","name":"Kendari","province":"Sulawesi Tenggara","country":"Indonesia","kind":"Kota","latitude":-3.9778,"longitude":122.51507,"reference":"Kendari","aliases":["Kota Kendari"]},{"id":"9828032","name":"Kepahiang","province":"Bengkulu","country":"Indonesia","kind":"Kabupaten","latitude":-3.6455,"longitude":102.5712,"reference":"Kepahiang","aliases":["Kabupaten Kepahiang"]},{"id":"8740095","name":"Kepulauan Anambas","province":"Kepulauan Riau","country":"Indonesia","kind":"Kabupaten","latitude":3.21583,"longitude":106.21722,"reference":"Tarempa","aliases":["Kabupaten Kepulauan Anambas","Tarempa"]},{"id":"9165706","name":"Kepulauan Aru","province":"Maluku","country":"Indonesia","kind":"Kabupaten","latitude":-6.17059,"longitude":134.46991,"reference":"Titik acuan Kabupaten Kepulauan Aru","aliases":["Kabupaten Kepulauan Aru"]},{"id":"8740094","name":"Kepulauan Mentawai","province":"Sumatera Barat","country":"Indonesia","kind":"Kabupaten","latitude":-2.02833,"longitude":99.58944,"reference":"Tuapejat","aliases":["Kabupaten Kepulauan Mentawai","Tuapejat"]},{"id":"9828033","name":"Kepulauan Meranti","province":"Riau","country":"Indonesia","kind":"Kabupaten","latitude":0.99408,"longitude":102.70817,"reference":"Selat Panjang","aliases":["Kabupaten Kepulauan Meranti","Selat Panjang"]},{"id":"1628775","name":"Kepulauan Sangihe","province":"Sulawesi Utara","country":"Indonesia","kind":"Kabupaten","latitude":3.55,"longitude":125.55,"reference":"Titik acuan Kabupaten Kepulauan Sangihe","aliases":["Kabupaten Kepulauan Sangihe"]},{"id":"9849799","name":"Kepulauan Seribu","province":"Daerah Khusus Ibukota Jakarta","country":"Indonesia","kind":"Kabupaten","latitude":-5.74583,"longitude":106.61389,"reference":"Pulau Pramuka","aliases":["Kabupaten Administrasi Kepulauan Seribu","Pulau Pramuka"]},{"id":"9172043","name":"Kepulauan Sula","province":"Maluku Utara","country":"Indonesia","kind":"Kabupaten","latitude":-2.05853,"longitude":125.97786,"reference":"Sanana","aliases":["Kabupaten Kepulauan Sula","Sanana"]},{"id":"9828034","name":"Kepulauan Talaud","province":"Sulawesi Utara","country":"Indonesia","kind":"Kabupaten","latitude":4.31178,"longitude":126.78085,"reference":"Titik acuan Kabupaten Kepulauan Talaud","aliases":["Kabupaten Kepulauan Talaud"]},{"id":"9172045","name":"Kepulauan Yapen","province":"Papua","country":"Indonesia","kind":"Kabupaten","latitude":-1.8802,"longitude":136.2426,"reference":"Serui","aliases":["Kabupaten Kepulauan Yapen","Serui"]},{"id":"1640224","name":"Kerinci","province":"Jambi","country":"Indonesia","kind":"Kabupaten","latitude":-1.94667,"longitude":101.33417,"reference":"Siulak","aliases":["Kabupaten Kerinci","Siulak"]},{"id":"1640126","name":"Ketapang","province":"Kalimantan Barat","country":"Indonesia","kind":"Kabupaten","latitude":-1.83862,"longitude":109.97728,"reference":"Ketapang","aliases":["Kabupaten Ketapang"]},{"id":"1639899","name":"Klaten","province":"Jawa Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-7.70583,"longitude":110.60639,"reference":"Klaten","aliases":["Kabupaten Klaten"]},{"id":"1639849","name":"Klungkung","province":"Bali","country":"Indonesia","kind":"Kabupaten","latitude":-8.5346,"longitude":115.4022,"reference":"Semarapura","aliases":["Kabupaten Klungkung","Semarapura"]},{"id":"1639753","name":"Kolaka","province":"Sulawesi Tenggara","country":"Indonesia","kind":"Kabupaten","latitude":-4.0597,"longitude":121.60556,"reference":"Kolaka","aliases":["Kabupaten Kolaka"]},{"id":"9846666","name":"Kolaka Timur","province":"Sulawesi Tenggara","country":"Indonesia","kind":"Kabupaten","latitude":-4.01807,"longitude":121.86172,"reference":"Titik acuan Kabupaten Kolaka Timur","aliases":["Kabupaten Kolaka Timur"]},{"id":"9165705","name":"Kolaka Utara","province":"Sulawesi Tenggara","country":"Indonesia","kind":"Kabupaten","latitude":-3.5105,"longitude":120.8844,"reference":"Lasusua","aliases":["Kabupaten Kolaka Utara","Lasusua"]},{"id":"9165997","name":"Konawe","province":"Sulawesi Tenggara","country":"Indonesia","kind":"Kabupaten","latitude":-3.91717,"longitude":122.08823,"reference":"Titik acuan Kabupaten Konawe","aliases":["Kabupaten Konawe"]},{"id":"9827965","name":"Konawe Kepulauan","province":"Sulawesi Tenggara","country":"Indonesia","kind":"Kabupaten","latitude":-4.0248,"longitude":122.9906,"reference":"Langara","aliases":["Kabupaten Konawe Kepulauan","Langara"]},{"id":"9165998","name":"Konawe Selatan","province":"Sulawesi Tenggara","country":"Indonesia","kind":"Kabupaten","latitude":-4.3273,"longitude":122.2522,"reference":"Andoolo","aliases":["Andoolo","Kabupaten Konawe Selatan"]},{"id":"9828035","name":"Konawe Utara","province":"Sulawesi Tenggara","country":"Indonesia","kind":"Kabupaten","latitude":-3.4746,"longitude":122.0669,"reference":"Asera","aliases":["Asera","Kabupaten Konawe Utara"]},{"id":"1639532","name":"Kota Baru","province":"Kalimantan Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-3.24267,"longitude":116.22514,"reference":"Kotabaru Hilir","aliases":["Kabupaten Kota Baru","Kotabaru Hilir"]},{"id":"9828036","name":"Kotamobagu","province":"Sulawesi Utara","country":"Indonesia","kind":"Kota","latitude":0.68915,"longitude":124.32678,"reference":"Titik acuan Kota Kotamobagu","aliases":["Kota Kotamobagu"]},{"id":"1639476","name":"Kotawaringin Barat","province":"Kalimantan Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-2.51667,"longitude":111.7,"reference":"Titik acuan Kabupaten Kotawaringin Barat","aliases":["Kabupaten Kotawaringin Barat"]},{"id":"1639475","name":"Kotawaringin Timur","province":"Kalimantan Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-2.5315,"longitude":112.9496,"reference":"Sampit","aliases":["Kabupaten Kotawaringin Timur","Sampit"]},{"id":"9163118","name":"Kuantan Singingi","province":"Riau","country":"Indonesia","kind":"Kabupaten","latitude":-0.5283,"longitude":101.581,"reference":"Teluk Kuantan","aliases":["Kabupaten Kuantan Singingi","Teluk Kuantan"]},{"id":"9828037","name":"Kubu Raya","province":"Kalimantan Barat","country":"Indonesia","kind":"Kabupaten","latitude":-0.12694,"longitude":109.40389,"reference":"Sungai Raya","aliases":["Kabupaten Kubu Raya","Sungai Raya"]},{"id":"1639214","name":"Kudus","province":"Jawa Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-6.8048,"longitude":110.8405,"reference":"Kudus","aliases":["Kabupaten Kudus"]},{"id":"7910930","name":"Kulon Progo","province":"Daerah Istimewa Yogyakarta","country":"Indonesia","kind":"Kabupaten","latitude":-7.85722,"longitude":110.15694,"reference":"Wates","aliases":["Kabupaten Kulon Progo","Wates"]},{"id":"1639093","name":"Kuningan","province":"Jawa Barat","country":"Indonesia","kind":"Kabupaten","latitude":-6.97583,"longitude":108.48306,"reference":"Kuningan","aliases":["Kabupaten Kuningan"]},{"id":"2057086","name":"Kupang","province":"Nusa Tenggara Timur","country":"Indonesia","kind":"Kabupaten","latitude":-10.0642,"longitude":123.8787,"reference":"Oelamasi","aliases":["Kabupaten Kupang","Oelamasi"]},{"id":"2057084","name":"Kupang","province":"Nusa Tenggara Timur","country":"Indonesia","kind":"Kota","latitude":-10.17083,"longitude":123.60694,"reference":"Kupang","aliases":["Kota Kupang"]},{"id":"9828038","name":"Kutai Barat","province":"Kalimantan Timur","country":"Indonesia","kind":"Kabupaten","latitude":-0.23639,"longitude":115.69472,"reference":"Sendawar","aliases":["Kabupaten Kutai Barat","Sendawar"]},{"id":"9828039","name":"Kutai Kartanegara","province":"Kalimantan Timur","country":"Indonesia","kind":"Kabupaten","latitude":-0.44019,"longitude":116.98139,"reference":"Titik acuan Kabupaten Kutai Kartanegara","aliases":["Kabupaten Kutai Kartanegara"]},{"id":"9846668","name":"Kutai Timur","province":"Kalimantan Timur","country":"Indonesia","kind":"Kabupaten","latitude":0.5049,"longitude":117.5279,"reference":"Sangatta","aliases":["Kabupaten Kutai Timur","Sangatta"]},{"id":"1214801","name":"Labuhan Batu","province":"Sumatera Utara","country":"Indonesia","kind":"Kabupaten","latitude":2.3321,"longitude":100.05205,"reference":"Rantau Prapat","aliases":["Kabupaten Labuhan Batu","Rantau Prapat"]},{"id":"8611929","name":"Labuhan Batu Selatan","province":"Sumatera Utara","country":"Indonesia","kind":"Kabupaten","latitude":1.89076,"longitude":100.09211,"reference":"Kota Pinang","aliases":["Kabupaten Labuhan Batu Selatan","Kota Pinang"]},{"id":"9821913","name":"Labuhan Batu Utara","province":"Sumatera Utara","country":"Indonesia","kind":"Kabupaten","latitude":2.5704,"longitude":99.6534,"reference":"Aek Kanopan","aliases":["Aek Kanopan","Kabupaten Labuhan Batu Utara"]},{"id":"9166049","name":"Lahat Regency","province":"Sumatera Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-3.78514,"longitude":103.54279,"reference":"Lahat","aliases":["Lahat"]},{"id":"9165993","name":"Lamandau","province":"Kalimantan Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-2.1624,"longitude":111.4885,"reference":"Nanga Bulik","aliases":["Kabupaten Lamandau","Nanga Bulik"]},{"id":"8080464","name":"Lamongan","province":"Jawa Timur","country":"Indonesia","kind":"Kabupaten","latitude":-7.13333,"longitude":112.31667,"reference":"Titik acuan Kabupaten Lamongan","aliases":["Kabupaten Lamongan"]},{"id":"9166059","name":"Lampung Barat","province":"Lampung","country":"Indonesia","kind":"Kabupaten","latitude":-5.03554,"longitude":104.07595,"reference":"Liwa","aliases":["Kabupaten Lampung Barat","Liwa"]},{"id":"7862296","name":"Lampung Selatan","province":"Lampung","country":"Indonesia","kind":"Kabupaten","latitude":-5.73805,"longitude":105.5916,"reference":"Kalianda","aliases":["Kabupaten Lampung Selatan","Kalianda"]},{"id":"1638532","name":"Lampung Tengah","province":"Lampung","country":"Indonesia","kind":"Kabupaten","latitude":-4.9753,"longitude":105.21396,"reference":"Gunung Sugih","aliases":["Gunung Sugih","Kabupaten Lampung Tengah"]},{"id":"9165778","name":"Lampung Timur","province":"Lampung","country":"Indonesia","kind":"Kabupaten","latitude":-5.06446,"longitude":105.54869,"reference":"Sukadana","aliases":["Kabupaten Lampung Timur","Sukadana"]},{"id":"1638531","name":"Lampung Utara","province":"Lampung","country":"Indonesia","kind":"Kabupaten","latitude":-4.82505,"longitude":104.8817,"reference":"Kotabumi","aliases":["Kabupaten Lampung Utara","Kotabumi"]},{"id":"8740062","name":"Landak","province":"Kalimantan Barat","country":"Indonesia","kind":"Kabupaten","latitude":0.38333,"longitude":109.95,"reference":"Ngabang","aliases":["Kabupaten Landak","Ngabang"]},{"id":"1214728","name":"Langkat","province":"Sumatera Utara","country":"Indonesia","kind":"Kabupaten","latitude":3.68528,"longitude":98.21972,"reference":"Titik acuan Kabupaten Langkat","aliases":["Kabupaten Langkat"]},{"id":"8224053","name":"Langsa","province":"Aceh","country":"Indonesia","kind":"Kota","latitude":4.47,"longitude":97.93,"reference":"Titik acuan Kota Langsa","aliases":["Kota Langsa"]},{"id":"9828040","name":"Lanny Jaya","province":"Papua Pegunungan","country":"Indonesia","kind":"Kabupaten","latitude":-3.92361,"longitude":138.45472,"reference":"Tiom","aliases":["Kabupaten Lanny Jaya","Tiom"]},{"id":"1638238","name":"Lebak","province":"Banten","country":"Indonesia","kind":"Kabupaten","latitude":-6.3591,"longitude":106.2494,"reference":"Rangkasbitung","aliases":["Kabupaten Lebak","Rangkasbitung"]},{"id":"9828041","name":"Lebong","province":"Bengkulu","country":"Indonesia","kind":"Kabupaten","latitude":-3.11917,"longitude":102.2,"reference":"Tubei","aliases":["Kabupaten Lebong","Tubei"]},{"id":"9165593","name":"Lembata","province":"Nusa Tenggara Timur","country":"Indonesia","kind":"Kabupaten","latitude":-8.3723,"longitude":123.418,"reference":"Lewoleba","aliases":["Kabupaten Lembata","Lewoleba"]},{"id":"6719204","name":"Lhokseumawe","province":"Aceh","country":"Indonesia","kind":"Kota","latitude":5.18271,"longitude":97.12774,"reference":"Titik acuan Kota Lhokseumawe","aliases":["Kota Lhokseumawe"]},{"id":"8562628","name":"Lima Puluh Kota","province":"Sumatera Barat","country":"Indonesia","kind":"Kabupaten","latitude":-0.1503,"longitude":100.664,"reference":"Sarilamak","aliases":["Kabupaten Lima Puluh Kota","Sarilamak"]},{"id":"8739779","name":"Lingga","province":"Kepulauan Riau","country":"Indonesia","kind":"Kabupaten","latitude":-0.21451,"longitude":104.61824,"reference":"Daik Lingga","aliases":["Daik Lingga","Kabupaten Lingga"]},{"id":"1637367","name":"Lombok Barat","province":"Nusa Tenggara Barat","country":"Indonesia","kind":"Kabupaten","latitude":-8.683,"longitude":116.1253,"reference":"Gerung","aliases":["Gerung","Kabupaten Lombok Barat"]},{"id":"1637366","name":"Lombok Tengah","province":"Nusa Tenggara Barat","country":"Indonesia","kind":"Kabupaten","latitude":-8.7,"longitude":116.3,"reference":"Titik acuan Kabupaten Lombok Tengah","aliases":["Kabupaten Lombok Tengah"]},{"id":"1637365","name":"Lombok Timur","province":"Nusa Tenggara Barat","country":"Indonesia","kind":"Kabupaten","latitude":-8.6503,"longitude":116.5318,"reference":"Selong","aliases":["Kabupaten Lombok Timur","Selong"]},{"id":"8659092","name":"Lombok Utara","province":"Nusa Tenggara Barat","country":"Indonesia","kind":"Kabupaten","latitude":-8.356,"longitude":116.1565,"reference":"Tanjung","aliases":["Kabupaten Lombok Utara","Tanjung"]},{"id":"9828042","name":"Lubuklinggau","province":"Sumatera Selatan","country":"Indonesia","kind":"Kota","latitude":-3.2945,"longitude":102.8614,"reference":"Lubuklinggau","aliases":["Kota Lubuklinggau"]},{"id":"1637089","name":"Lumajang","province":"Jawa Timur","country":"Indonesia","kind":"Kabupaten","latitude":-8.1335,"longitude":113.2248,"reference":"Lumajang","aliases":["Kabupaten Lumajang"]},{"id":"6965895","name":"Luwu","province":"Sulawesi Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-3.3849,"longitude":120.3676,"reference":"Belopa","aliases":["Belopa","Kabupaten Luwu"]},{"id":"9165704","name":"Luwu Timur","province":"Sulawesi Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-2.6351,"longitude":121.0948,"reference":"Malili","aliases":["Kabupaten Luwu Timur","Malili"]},{"id":"9165788","name":"Luwu Utara","province":"Sulawesi Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-2.5537,"longitude":120.3279,"reference":"Masamba","aliases":["Kabupaten Luwu Utara","Masamba"]},{"id":"1636929","name":"Madiun","province":"Jawa Timur","country":"Indonesia","kind":"Kabupaten","latitude":-7.5447,"longitude":111.6566,"reference":"Caruban","aliases":["Caruban","Kabupaten Madiun"]},{"id":"1636927","name":"Madiun","province":"Jawa Timur","country":"Indonesia","kind":"Kota","latitude":-7.62778,"longitude":111.52778,"reference":"Titik acuan Kota Madiun","aliases":["Kota Madiun"]},{"id":"6199035","name":"Magelang","province":"Jawa Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-7.5925,"longitude":110.21889,"reference":"Mungkid","aliases":["Kabupaten Magelang","Mungkid"]},{"id":"1636882","name":"Magelang","province":"Jawa Tengah","country":"Indonesia","kind":"Kota","latitude":-7.48333,"longitude":110.21667,"reference":"Titik acuan Kota Magelang","aliases":["Kota Magelang"]},{"id":"6409167","name":"Magetan","province":"Jawa Timur","country":"Indonesia","kind":"Kabupaten","latitude":-7.65667,"longitude":111.33139,"reference":"Magetan","aliases":["Kabupaten Magetan"]},{"id":"9849855","name":"Mahakam Hulu","province":"Kalimantan Timur","country":"Indonesia","kind":"Kabupaten","latitude":0.55,"longitude":115.25,"reference":"Ujoh Bilang","aliases":["Kabupaten Mahakam Hulu","Ujoh Bilang"]},{"id":"1636815","name":"Majalengka","province":"Jawa Barat","country":"Indonesia","kind":"Kabupaten","latitude":-6.83611,"longitude":108.22778,"reference":"Majalengka","aliases":["Kabupaten Majalengka"]},{"id":"1636805","name":"Majene","province":"Sulawesi Barat","country":"Indonesia","kind":"Kabupaten","latitude":-3.5403,"longitude":118.9707,"reference":"Majene","aliases":["Kabupaten Majene"]},{"id":"1622785","name":"Makassar","province":"Sulawesi Selatan","country":"Indonesia","kind":"Kota","latitude":-5.14861,"longitude":119.43194,"reference":"Makassar","aliases":["Kota Makassar","Makasar","Ujung Pandang"]},{"id":"9846667","name":"Malaka","province":"Nusa Tenggara Timur","country":"Indonesia","kind":"Kabupaten","latitude":-9.56722,"longitude":124.9075,"reference":"Betun","aliases":["Betun","Kabupaten Malaka"]},{"id":"1636713","name":"Malang","province":"Jawa Timur","country":"Indonesia","kind":"Kabupaten","latitude":-8.1303,"longitude":112.5727,"reference":"Kepanjen","aliases":["Kabupaten Malang","Kepanjen"]},{"id":"1636712","name":"Malang","province":"Jawa Timur","country":"Indonesia","kind":"Kota","latitude":-7.98333,"longitude":112.63333,"reference":"Titik acuan Kota Malang","aliases":["Kota Malang"]},{"id":"8613353","name":"Malinau","province":"Kalimantan Utara","country":"Indonesia","kind":"Kabupaten","latitude":3.58855,"longitude":116.62391,"reference":"Malinau","aliases":["Kabupaten Malinau"]},{"id":"9828043","name":"Maluku Barat Daya","province":"Maluku","country":"Indonesia","kind":"Kabupaten","latitude":-8.15,"longitude":127.795,"reference":"Tiakur","aliases":["Kabupaten Maluku Barat Daya","Tiakur"]},{"id":"9165982","name":"Maluku Tengah","province":"Maluku","country":"Indonesia","kind":"Kabupaten","latitude":-3.29833,"longitude":128.96882,"reference":"Masohi","aliases":["Kabupaten Maluku Tengah","Masohi"]},{"id":"1636625","name":"Maluku Tenggara","province":"Maluku","country":"Indonesia","kind":"Kabupaten","latitude":-5.66689,"longitude":132.73762,"reference":"Langgur","aliases":["Kabupaten Maluku Tenggara","Langgur"]},{"id":"9828704","name":"Maluku Tenggara Barat","province":"Maluku","country":"Indonesia","kind":"Kabupaten","latitude":-7.61186,"longitude":131.38,"reference":"Titik acuan Kabupaten Maluku Tenggara Barat","aliases":["Kabupaten Maluku Tenggara Barat"]},{"id":"7910939","name":"Mamasa","province":"Sulawesi Barat","country":"Indonesia","kind":"Kabupaten","latitude":-2.942,"longitude":119.3776,"reference":"Mamasa","aliases":["Kabupaten Mamasa"]},{"id":"9828781","name":"Mamberamo Raya","province":"Papua","country":"Indonesia","kind":"Kabupaten","latitude":-2.32611,"longitude":138.04139,"reference":"Burmeso","aliases":["Burmeso","Kabupaten Mamberamo Raya"]},{"id":"9828820","name":"Mamberamo Tengah","province":"Papua Pegunungan","country":"Indonesia","kind":"Kabupaten","latitude":-3.66417,"longitude":139.065,"reference":"Kobakma","aliases":["Kabupaten Mamberamo Tengah","Kobakma"]},{"id":"1636555","name":"Mamuju","province":"Sulawesi Barat","country":"Indonesia","kind":"Kabupaten","latitude":-2.68056,"longitude":118.88611,"reference":"Mamuju","aliases":["Kabupaten Mamuju"]},{"id":"9827966","name":"Mamuju Tengah","province":"Sulawesi Barat","country":"Indonesia","kind":"Kabupaten","latitude":-2.08944,"longitude":119.34722,"reference":"Tobadak","aliases":["Kabupaten Mamuju Tengah","Tobadak"]},{"id":"9828890","name":"Mamuju Utara","province":"Sulawesi Barat","country":"Indonesia","kind":"Kabupaten","latitude":-1.51639,"longitude":119.42139,"reference":"Titik acuan Kabupaten Mamuju Utara","aliases":["Kabupaten Mamuju Utara"]},{"id":"1636543","name":"Manado","province":"Sulawesi Utara","country":"Indonesia","kind":"Kota","latitude":1.48218,"longitude":124.84892,"reference":"Manado","aliases":["Kota Manado"]},{"id":"9161518","name":"Mandailing Natal","province":"Sumatera Utara","country":"Indonesia","kind":"Kabupaten","latitude":0.78378,"longitude":99.25495,"reference":"Titik acuan Kabupaten Mandailing Natal","aliases":["Kabupaten Mandailing Natal"]},{"id":"1636422","name":"Manggarai","province":"Nusa Tenggara Timur","country":"Indonesia","kind":"Kabupaten","latitude":-8.61139,"longitude":120.46444,"reference":"Ruteng","aliases":["Kabupaten Manggarai","Ruteng"]},{"id":"9165681","name":"Manggarai Barat","province":"Nusa Tenggara Timur","country":"Indonesia","kind":"Kabupaten","latitude":-8.4964,"longitude":119.8877,"reference":"Labuan Bajo","aliases":["Kabupaten Manggarai Barat","Labuan Bajo"]},{"id":"9828927","name":"Manggarai Timur","province":"Nusa Tenggara Timur","country":"Indonesia","kind":"Kabupaten","latitude":-8.8125,"longitude":120.60972,"reference":"Borong","aliases":["Borong","Kabupaten Manggarai Timur"]},{"id":"1636306","name":"Manokwari","province":"Papua Barat","country":"Indonesia","kind":"Kabupaten","latitude":-0.86291,"longitude":134.06402,"reference":"Manokwari","aliases":["Kabupaten Manokwari"]},{"id":"9827967","name":"Manokwari Selatan","province":"Papua Barat","country":"Indonesia","kind":"Kabupaten","latitude":-1.5083,"longitude":134.1708,"reference":"Ransiki","aliases":["Kabupaten Manokwari Selatan","Ransiki"]},{"id":"9165710","name":"Mappi","province":"Papua Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-6.52461,"longitude":139.32224,"reference":"Kepi","aliases":["Kabupaten Mappi","Kepi"]},{"id":"1636028","name":"Maros","province":"Sulawesi Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-5.006,"longitude":119.5727,"reference":"Maros","aliases":["Kabupaten Maros"]},{"id":"1635881","name":"Mataram","province":"Nusa Tenggara Barat","country":"Indonesia","kind":"Kota","latitude":-8.58333,"longitude":116.11667,"reference":"Mataram","aliases":["Kota Mataram"]},{"id":"9828956","name":"Maybrat","province":"Papua Barat Daya","country":"Indonesia","kind":"Kabupaten","latitude":-1.25667,"longitude":132.49972,"reference":"Kumurkek","aliases":["Kabupaten Maybrat","Kumurkek"]},{"id":"1214519","name":"Medan","province":"Sumatera Utara","country":"Indonesia","kind":"Kota","latitude":3.58333,"longitude":98.66667,"reference":"Medan","aliases":["Kota Medan"]},{"id":"9828958","name":"Melawi","province":"Kalimantan Barat","country":"Indonesia","kind":"Kabupaten","latitude":-0.33333,"longitude":111.73333,"reference":"Nangah Pinoh","aliases":["Kabupaten Melawi","Nangah Pinoh"]},{"id":"1630788","name":"Mempawah","province":"Kalimantan Barat","country":"Indonesia","kind":"Kabupaten","latitude":0.37102,"longitude":108.97013,"reference":"Mempawah","aliases":["Kabupaten Mempawah"]},{"id":"9828959","name":"Merangin","province":"Jambi","country":"Indonesia","kind":"Kabupaten","latitude":-2.0796,"longitude":102.2573,"reference":"Bangko","aliases":["Bangko","Kabupaten Merangin"]},{"id":"1635387","name":"Merauke","province":"Papua Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-8.49958,"longitude":140.40613,"reference":"Merauke","aliases":["Kabupaten Merauke"]},{"id":"8552411","name":"Mesuji","province":"Lampung","country":"Indonesia","kind":"Kabupaten","latitude":-3.84278,"longitude":105.49389,"reference":"Wiralaga Mulya","aliases":["Kabupaten Mesuji","Wiralaga Mulya"]},{"id":"9828960","name":"Metro","province":"Lampung","country":"Indonesia","kind":"Kota","latitude":-5.11856,"longitude":105.29949,"reference":"Titik acuan Kota Metro","aliases":["Kota Metro"]},{"id":"9172049","name":"Mimika","province":"Papua Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-4.54357,"longitude":136.56555,"reference":"Titik acuan Kabupaten Mimika","aliases":["Kabupaten Mimika"]},{"id":"6755517","name":"Minahasa","province":"Sulawesi Utara","country":"Indonesia","kind":"Kabupaten","latitude":1.3054,"longitude":124.91261,"reference":"Tondano","aliases":["Kabupaten Minahasa","Tondano"]},{"id":"6698251","name":"Minahasa Selatan","province":"Sulawesi Utara","country":"Indonesia","kind":"Kabupaten","latitude":1.21291,"longitude":124.59708,"reference":"Titik acuan Kabupaten Minahasa Selatan","aliases":["Kabupaten Minahasa Selatan"]},{"id":"9828962","name":"Minahasa Tenggara","province":"Sulawesi Utara","country":"Indonesia","kind":"Kabupaten","latitude":1.0549,"longitude":124.8012,"reference":"Ratahan","aliases":["Kabupaten Minahasa Tenggara","Ratahan"]},{"id":"9165868","name":"Minahasa Utara","province":"Sulawesi Utara","country":"Indonesia","kind":"Kabupaten","latitude":1.42804,"longitude":124.97774,"reference":"Airmadidi","aliases":["Airmadidi","Kabupaten Minahasa Utara"]},{"id":"1635110","name":"Mojokerto","province":"Jawa Timur","country":"Indonesia","kind":"Kabupaten","latitude":-7.5194,"longitude":112.5597,"reference":"Mojosari","aliases":["Kabupaten Mojokerto","Mojosari"]},{"id":"1635109","name":"Mojokerto","province":"Jawa Timur","country":"Indonesia","kind":"Kota","latitude":-7.47083,"longitude":112.4375,"reference":"Titik acuan Kota Mojokerto","aliases":["Kota Mojokerto"]},{"id":"9165694","name":"Morowali Regency","province":"Sulawesi Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-2.5471,"longitude":121.972,"reference":"Bungku","aliases":["Bungku"]},{"id":"9827971","name":"Morowali Utara","province":"Sulawesi Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-1.9825,"longitude":121.3364,"reference":"Kolonodale","aliases":["Kabupaten Morowali Utara","Kolonodale"]},{"id":"8521769","name":"Muara Enim","province":"Sumatera Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-3.6486,"longitude":103.771,"reference":"Muara Enim","aliases":["Kabupaten Muara Enim"]},{"id":"9782270","name":"Muaro Jambi","province":"Jambi","country":"Indonesia","kind":"Kabupaten","latitude":-1.4772,"longitude":103.50765,"reference":"Sengeti","aliases":["Kabupaten Muaro Jambi","Sengeti"]},{"id":"9828963","name":"Mukomuko","province":"Bengkulu","country":"Indonesia","kind":"Kabupaten","latitude":-2.5689,"longitude":101.1118,"reference":"Mukomuko","aliases":["Kabupaten Mukomuko"]},{"id":"1634727","name":"Muna","province":"Sulawesi Tenggara","country":"Indonesia","kind":"Kabupaten","latitude":-4.838,"longitude":122.7209,"reference":"Raha","aliases":["Kabupaten Muna","Raha"]},{"id":"10929337","name":"Muna Barat","province":"Sulawesi Tenggara","country":"Indonesia","kind":"Kabupaten","latitude":-4.78333,"longitude":122.52472,"reference":"Laworo","aliases":["Kabupaten Muna Barat","Laworo"]},{"id":"1634654","name":"Murung Raya","province":"Kalimantan Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-0.58333,"longitude":114.58333,"reference":"Puruk Cahu","aliases":["Kabupaten Murung Raya","Puruk Cahu"]},{"id":"1634644","name":"Musi Banyuasin","province":"Sumatera Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-2.8819,"longitude":103.8344,"reference":"Sekayu","aliases":["Kabupaten Musi Banyuasin","Sekayu"]},{"id":"1634643","name":"Musi Rawas","province":"Sumatera Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-3.2486,"longitude":103.0335,"reference":"Muara Beliti","aliases":["Kabupaten Musi Rawas","Muara Beliti"]},{"id":"9827972","name":"Musi Rawas Utara","province":"Sumatera Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-2.70606,"longitude":102.7632,"reference":"Titik acuan Kabupaten Musi Rawas Utara","aliases":["Kabupaten Musi Rawas Utara"]},{"id":"7910937","name":"Nabire","province":"Papua Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-3.35989,"longitude":135.50074,"reference":"Nabire","aliases":["Kabupaten Nabire"]},{"id":"6703019","name":"Nagan Raya","province":"Aceh","country":"Indonesia","kind":"Kabupaten","latitude":4.00312,"longitude":96.61762,"reference":"Suka Makmue","aliases":["Kabupaten Nagan Raya","Suka Makmue"]},{"id":"9828965","name":"Nagekeo","province":"Nusa Tenggara Timur","country":"Indonesia","kind":"Kabupaten","latitude":-8.5613,"longitude":121.2717,"reference":"Mbay","aliases":["Kabupaten Nagekeo","Mbay"]},{"id":"8740093","name":"Natuna","province":"Kepulauan Riau","country":"Indonesia","kind":"Kabupaten","latitude":3.9384,"longitude":108.38401,"reference":"Ranai","aliases":["Kabupaten Natuna","Ranai"]},{"id":"9828977","name":"Nduga","province":"Papua Pegunungan","country":"Indonesia","kind":"Kabupaten","latitude":-4.59972,"longitude":138.38417,"reference":"Kenyam","aliases":["Kabupaten Nduga","Kenyam"]},{"id":"1634193","name":"Ngada","province":"Nusa Tenggara Timur","country":"Indonesia","kind":"Kabupaten","latitude":-8.7848,"longitude":120.9744,"reference":"Bajawa","aliases":["Bajawa","Kabupaten Ngada"]},{"id":"1634130","name":"Nganjuk","province":"Jawa Timur","country":"Indonesia","kind":"Kabupaten","latitude":-7.6051,"longitude":111.9035,"reference":"Nganjuk","aliases":["Kabupaten Nganjuk"]},{"id":"6410477","name":"Ngawi","province":"Jawa Timur","country":"Indonesia","kind":"Kabupaten","latitude":-7.47444,"longitude":111.33444,"reference":"Titik acuan Kabupaten Ngawi","aliases":["Kabupaten Ngawi"]},{"id":"1214405","name":"Nias","province":"Sumatera Utara","country":"Indonesia","kind":"Kabupaten","latitude":1.06667,"longitude":97.73333,"reference":"Titik acuan Kabupaten Nias","aliases":["Kabupaten Nias"]},{"id":"9828978","name":"Nias Barat","province":"Sumatera Utara","country":"Indonesia","kind":"Kabupaten","latitude":0.99459,"longitude":97.49746,"reference":"Onolimbu","aliases":["Kabupaten Nias Barat","Onolimbu"]},{"id":"8224057","name":"Nias Selatan","province":"Sumatera Utara","country":"Indonesia","kind":"Kabupaten","latitude":0.5729,"longitude":97.8034,"reference":"Teluk Dalam","aliases":["Kabupaten Nias Selatan","Teluk Dalam"]},{"id":"9843567","name":"Nias Utara","province":"Sumatera Utara","country":"Indonesia","kind":"Kabupaten","latitude":1.4299,"longitude":97.35365,"reference":"Lotu","aliases":["Kabupaten Nias Utara","Lotu"]},{"id":"8613360","name":"Nunukan","province":"Kalimantan Utara","country":"Indonesia","kind":"Kabupaten","latitude":4.1,"longitude":116.68333,"reference":"Titik acuan Kabupaten Nunukan","aliases":["Kabupaten Nunukan"]},{"id":"9163311","name":"Ogan Ilir","province":"Sumatera Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-3.25249,"longitude":104.67555,"reference":"Indralaya","aliases":["Indralaya","Kabupaten Ogan Ilir"]},{"id":"1633659","name":"Ogan Komering Ilir","province":"Sumatera Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-3.392,"longitude":104.8306,"reference":"Kayu Agung","aliases":["Kabupaten Ogan Komering Ilir","Kayu Agung"]},{"id":"1633658","name":"Ogan Komering Ulu","province":"Sumatera Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-4.12891,"longitude":104.16695,"reference":"Baturaja","aliases":["Baturaja","Kabupaten Ogan Komering Ulu"]},{"id":"9165989","name":"Ogan Komering Ulu Selatan","province":"Sumatera Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-4.65728,"longitude":104.00659,"reference":"Titik acuan Kabupaten Ogan Komering Ulu Selatan","aliases":["Kabupaten Ogan Komering Ulu Selatan"]},{"id":"9166051","name":"Ogan Komering Ulu Timur","province":"Sumatera Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-4.31885,"longitude":104.34715,"reference":"Martapura","aliases":["Kabupaten Ogan Komering Ulu Timur","Martapura"]},{"id":"1633438","name":"Pacitan","province":"Jawa Timur","country":"Indonesia","kind":"Kabupaten","latitude":-8.19389,"longitude":111.10333,"reference":"Pacitan","aliases":["Kabupaten Pacitan"]},{"id":"1633407","name":"Padang","province":"Sumatera Barat","country":"Indonesia","kind":"Kota","latitude":-0.94924,"longitude":100.35427,"reference":"Padang","aliases":["Kota Padang"]},{"id":"9821912","name":"Padang Lawas","province":"Sumatera Utara","country":"Indonesia","kind":"Kabupaten","latitude":1.05387,"longitude":99.73018,"reference":"Sibuhuan","aliases":["Kabupaten Padang Lawas","Sibuhuan"]},{"id":"9821910","name":"Padang Lawas Utara","province":"Sumatera Utara","country":"Indonesia","kind":"Kabupaten","latitude":1.51274,"longitude":99.62628,"reference":"Gunung Tua","aliases":["Gunung Tua","Kabupaten Padang Lawas Utara"]},{"id":"1633374","name":"Padang Panjang","province":"Sumatera Barat","country":"Indonesia","kind":"Kota","latitude":-0.46953,"longitude":100.40364,"reference":"Titik acuan Kota Padang Panjang","aliases":["Kota Padang Panjang"]},{"id":"1633373","name":"Padang Pariaman","province":"Sumatera Barat","country":"Indonesia","kind":"Kabupaten","latitude":-0.62046,"longitude":100.27885,"reference":"Parit Malintang","aliases":["Kabupaten Padang Pariaman","Parit Malintang"]},{"id":"9843575","name":"Padangsidimpuan","province":"Sumatera Utara","country":"Indonesia","kind":"Kota","latitude":1.37375,"longitude":99.26843,"reference":"Titik acuan Kota Padangsidimpuan","aliases":["Kota Padangsidimpuan"]},{"id":"7932494","name":"Pagar Alam","province":"Sumatera Selatan","country":"Indonesia","kind":"Kota","latitude":-4.13055,"longitude":103.26822,"reference":"Titik acuan Kota Pagar Alam","aliases":["Kota Pagar Alam"]},{"id":"6725176","name":"Pakpak Bharat","province":"Sumatera Utara","country":"Indonesia","kind":"Kabupaten","latitude":2.5566,"longitude":98.3235,"reference":"Salak","aliases":["Kabupaten Pakpak Bharat","Salak"]},{"id":"1633117","name":"Palangka Raya","province":"Kalimantan Tengah","country":"Indonesia","kind":"Kota","latitude":-2.20833,"longitude":113.91667,"reference":"Palangkaraya","aliases":["Kota Palangka Raya","Palangkaraya"]},{"id":"1633069","name":"Palembang","province":"Sumatera Selatan","country":"Indonesia","kind":"Kota","latitude":-2.91673,"longitude":104.7458,"reference":"Palembang","aliases":["Kota Palembang"]},{"id":"9843582","name":"Palopo","province":"Sulawesi Selatan","country":"Indonesia","kind":"Kota","latitude":-2.97841,"longitude":120.11078,"reference":"Titik acuan Kota Palopo","aliases":["Kota Palopo"]},{"id":"1633033","name":"Palu","province":"Sulawesi Tengah","country":"Indonesia","kind":"Kota","latitude":-0.90833,"longitude":119.87083,"reference":"Palu","aliases":["Kota Palu"]},{"id":"1632977","name":"Pamekasan","province":"Jawa Timur","country":"Indonesia","kind":"Kabupaten","latitude":-7.1568,"longitude":113.4746,"reference":"Pamekasan","aliases":["Kabupaten Pamekasan"]},{"id":"1632822","name":"Pandeglang","province":"Banten","country":"Indonesia","kind":"Kabupaten","latitude":-6.3084,"longitude":106.1067,"reference":"Pandeglang","aliases":["Kabupaten Pandeglang"]},{"id":"9827974","name":"Pangandaran","province":"Jawa Barat","country":"Indonesia","kind":"Kabupaten","latitude":-7.7015,"longitude":108.496,"reference":"Parigi","aliases":["Kabupaten Pangandaran","Parigi"]},{"id":"1632723","name":"Pangkajene Dan Kepulauan","province":"Sulawesi Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-4.8372,"longitude":119.5472,"reference":"Pangkajene","aliases":["Kabupaten Pangkajene Dan Kepulauan","Pangkajene"]},{"id":"1632653","name":"Pangkal Pinang","province":"Kepulauan Bangka Belitung","country":"Indonesia","kind":"Kota","latitude":-2.12914,"longitude":106.11377,"reference":"Pangkalpinang","aliases":["Kota Pangkal Pinang","Pangkalpinang"]},{"id":"1632622","name":"Paniai","province":"Papua Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-3.96667,"longitude":136.26667,"reference":"Tigi","aliases":["Kabupaten Paniai","Tigi"]},{"id":"1632352","name":"Parepare","province":"Sulawesi Selatan","country":"Indonesia","kind":"Kota","latitude":-4.03333,"longitude":119.66667,"reference":"Titik acuan Kota Parepare","aliases":["Kota Parepare"]},{"id":"9843591","name":"Pariaman","province":"Sumatera Barat","country":"Indonesia","kind":"Kota","latitude":-0.62682,"longitude":100.12047,"reference":"Titik acuan Kota Pariaman","aliases":["Kota Pariaman"]},{"id":"9165690","name":"Parigi Moutong","province":"Sulawesi Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-0.8156,"longitude":120.1768,"reference":"Parigi","aliases":["Kabupaten Parigi Moutong","Parigi"]},{"id":"9163115","name":"Pasaman","province":"Sumatera Barat","country":"Indonesia","kind":"Kabupaten","latitude":0.14411,"longitude":100.1657,"reference":"Lubuk Sikaping","aliases":["Kabupaten Pasaman","Lubuk Sikaping"]},{"id":"9163116","name":"Pasaman Barat","province":"Sumatera Barat","country":"Indonesia","kind":"Kabupaten","latitude":0.09703,"longitude":99.82339,"reference":"Simpang Empat","aliases":["Kabupaten Pasaman Barat","Simpang Empat"]},{"id":"9843600","name":"Paser","province":"Kalimantan Timur","country":"Indonesia","kind":"Kabupaten","latitude":-1.9051,"longitude":116.1913,"reference":"Tana Paser","aliases":["Kabupaten Paser","Tana Paser"]},{"id":"1632032","name":"Pasuruan","province":"Jawa Timur","country":"Indonesia","kind":"Kabupaten","latitude":-7.75,"longitude":112.83333,"reference":"Titik acuan Kabupaten Pasuruan","aliases":["Kabupaten Pasuruan"]},{"id":"1632031","name":"Pasuruan","province":"Jawa Timur","country":"Indonesia","kind":"Kota","latitude":-7.65,"longitude":112.90833,"reference":"Titik acuan Kota Pasuruan","aliases":["Kota Pasuruan"]},{"id":"1631990","name":"Pati","province":"Jawa Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-6.7559,"longitude":111.038,"reference":"Pati","aliases":["Kabupaten Pati"]},{"id":"1631904","name":"Payakumbuh","province":"Sumatera Barat","country":"Indonesia","kind":"Kota","latitude":-0.2159,"longitude":100.6334,"reference":"Payakumbuh","aliases":["Kota Payakumbuh"]},{"id":"9828026","name":"Pegunungan Arfak","province":"Papua Barat","country":"Indonesia","kind":"Kabupaten","latitude":-1.37083,"longitude":133.91306,"reference":"Ullong","aliases":["Kabupaten Pegunungan Arfak","Ullong"]},{"id":"7910943","name":"Pegunungan Bintang","province":"Papua Pegunungan","country":"Indonesia","kind":"Kabupaten","latitude":-4.90417,"longitude":140.62972,"reference":"Oksibil","aliases":["Kabupaten Pegunungan Bintang","Oksibil"]},{"id":"6792336","name":"Pekalongan","province":"Jawa Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-7.0324,"longitude":109.5773,"reference":"Kajen","aliases":["Kabupaten Pekalongan","Kajen"]},{"id":"1631763","name":"Pekalongan","province":"Jawa Tengah","country":"Indonesia","kind":"Kota","latitude":-6.89333,"longitude":109.67583,"reference":"Titik acuan Kota Pekalongan","aliases":["Kota Pekalongan"]},{"id":"1631760","name":"Pekanbaru","province":"Riau","country":"Indonesia","kind":"Kota","latitude":0.51667,"longitude":101.44167,"reference":"Pekanbaru","aliases":["Kota Pekanbaru"]},{"id":"9163207","name":"Pelalawan","province":"Riau","country":"Indonesia","kind":"Kabupaten","latitude":0.39611,"longitude":101.85722,"reference":"Pangkalan Kerinci","aliases":["Kabupaten Pelalawan","Pangkalan Kerinci"]},{"id":"1631647","name":"Pemalang","province":"Jawa Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-6.89193,"longitude":109.38263,"reference":"Pemalang","aliases":["Kabupaten Pemalang"]},{"id":"1214203","name":"Pematang Siantar","province":"Sumatera Utara","country":"Indonesia","kind":"Kota","latitude":2.96667,"longitude":99.06667,"reference":"Titik acuan Kota Pematang Siantar","aliases":["Kota Pematang Siantar"]},{"id":"9165729","name":"Penajam Paser Utara","province":"Kalimantan Timur","country":"Indonesia","kind":"Kabupaten","latitude":-1.24919,"longitude":116.76968,"reference":"Penajam","aliases":["Kabupaten Penajam Paser Utara","Penajam"]},{"id":"9828027","name":"Penukal Abab Lematang Ilir","province":"Sumatera Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-3.2656,"longitude":103.8253,"reference":"Talang Ubi","aliases":["Kabupaten Penukal Abab Lematang Ilir","Talang Ubi"]},{"id":"9843606","name":"Pesawaran","province":"Lampung","country":"Indonesia","kind":"Kabupaten","latitude":-5.3827,"longitude":105.0955,"reference":"Gedong Tataan","aliases":["Gedong Tataan","Kabupaten Pesawaran"]},{"id":"1631300","name":"Pesisir Selatan","province":"Sumatera Barat","country":"Indonesia","kind":"Kabupaten","latitude":-1.35172,"longitude":100.57383,"reference":"Painan","aliases":["Kabupaten Pesisir Selatan","Painan"]},{"id":"8224055","name":"Pidie","province":"Aceh","country":"Indonesia","kind":"Kabupaten","latitude":5.3848,"longitude":95.9609,"reference":"Sigli","aliases":["Kabupaten Pidie","Sigli"]},{"id":"8571637","name":"Pidie Jaya","province":"Aceh","country":"Indonesia","kind":"Kabupaten","latitude":5.15,"longitude":96.21667,"reference":"Titik acuan Kabupaten Pidie Jaya","aliases":["Kabupaten Pidie Jaya"]},{"id":"1631102","name":"Pinrang","province":"Sulawesi Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-3.78611,"longitude":119.65222,"reference":"Pinrang","aliases":["Kabupaten Pinrang"]},{"id":"9165687","name":"Pohuwato","province":"Gorontalo","country":"Indonesia","kind":"Kabupaten","latitude":0.4655,"longitude":121.9386,"reference":"Marisa","aliases":["Kabupaten Pohuwato","Marisa"]},{"id":"1630933","name":"Polewali Mandar","province":"Sulawesi Barat","country":"Indonesia","kind":"Kabupaten","latitude":-3.4324,"longitude":119.3435,"reference":"Polewali","aliases":["Kabupaten Polewali Mandar","Polewali"]},{"id":"1630797","name":"Ponorogo","province":"Jawa Timur","country":"Indonesia","kind":"Kabupaten","latitude":-7.8685,"longitude":111.462,"reference":"Ponorogo","aliases":["Kabupaten Ponorogo"]},{"id":"1630787","name":"Pontianak","province":"Kalimantan Barat","country":"Indonesia","kind":"Kota","latitude":-0.03194,"longitude":109.325,"reference":"Pontianak","aliases":["Kota Pontianak"]},{"id":"1630720","name":"Poso","province":"Sulawesi Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-1.3959,"longitude":120.7524,"reference":"Poso","aliases":["Kabupaten Poso"]},{"id":"7932496","name":"Prabumulih","province":"Sumatera Selatan","country":"Indonesia","kind":"Kota","latitude":-3.46202,"longitude":104.2229,"reference":"Titik acuan Kota Prabumulih","aliases":["Kota Prabumulih"]},{"id":"9844898","name":"Pringsewu","province":"Lampung","country":"Indonesia","kind":"Kabupaten","latitude":-5.35822,"longitude":104.97441,"reference":"Pringsewu","aliases":["Kabupaten Pringsewu"]},{"id":"1630633","name":"Probolinggo","province":"Jawa Timur","country":"Indonesia","kind":"Kabupaten","latitude":-7.85,"longitude":113.3,"reference":"Titik acuan Kabupaten Probolinggo","aliases":["Kabupaten Probolinggo"]},{"id":"1630632","name":"Probolinggo","province":"Jawa Timur","country":"Indonesia","kind":"Kota","latitude":-7.775,"longitude":113.20833,"reference":"Titik acuan Kota Probolinggo","aliases":["Kota Probolinggo"]},{"id":"8741175","name":"Pulang Pisau","province":"Kalimantan Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-2.7671,"longitude":114.2406,"reference":"Pulang Pisau","aliases":["Kabupaten Pulang Pisau"]},{"id":"9844899","name":"Pulau Morotai","province":"Maluku Utara","country":"Indonesia","kind":"Kabupaten","latitude":2.05049,"longitude":128.29398,"reference":"Daruba","aliases":["Daruba","Kabupaten Pulau Morotai"]},{"id":"9828029","name":"Pulau Taliabu","province":"Maluku Utara","country":"Indonesia","kind":"Kabupaten","latitude":-1.94625,"longitude":124.38394,"reference":"Bobong","aliases":["Bobong","Kabupaten Pulau Taliabu"]},{"id":"9846669","name":"Puncak","province":"Papua Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-3.95,"longitude":137.4,"reference":"Ilaga","aliases":["Ilaga","Kabupaten Puncak"]},{"id":"9172050","name":"Puncak Jaya","province":"Papua Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-3.71472,"longitude":137.98528,"reference":"Mulia","aliases":["Kabupaten Puncak Jaya","Mulia"]},{"id":"6390578","name":"Purbalingga","province":"Jawa Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-7.38806,"longitude":109.36389,"reference":"Purbalingga","aliases":["Kabupaten Purbalingga"]},{"id":"1630340","name":"Purwakarta","province":"Jawa Barat","country":"Indonesia","kind":"Kabupaten","latitude":-6.55694,"longitude":107.44333,"reference":"Purwakarta","aliases":["Kabupaten Purwakarta"]},{"id":"1630324","name":"Purworejo","province":"Jawa Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-7.71139,"longitude":110.01028,"reference":"Purworejo","aliases":["Kabupaten Purworejo"]},{"id":"1630210","name":"Raja Ampat","province":"Papua Barat Daya","country":"Indonesia","kind":"Kabupaten","latitude":-0.2379,"longitude":130.5072,"reference":"Waisai","aliases":["Kabupaten Raja Ampat","Waisai"]},{"id":"1629764","name":"Rejang Lebong","province":"Bengkulu","country":"Indonesia","kind":"Kabupaten","latitude":-3.4703,"longitude":102.5207,"reference":"Curup","aliases":["Curup","Kabupaten Rejang Lebong"]},{"id":"1629746","name":"Rembang","province":"Jawa Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-6.707,"longitude":111.3498,"reference":"Rembang","aliases":["Kabupaten Rembang"]},{"id":"9844900","name":"Rokan Hilir","province":"Riau","country":"Indonesia","kind":"Kabupaten","latitude":2.15668,"longitude":100.80763,"reference":"Bagan Si Api-api","aliases":["Bagan Si Api-api","Kabupaten Rokan Hilir"]},{"id":"6722476","name":"Rokan Hulu","province":"Riau","country":"Indonesia","kind":"Kabupaten","latitude":0.86459,"longitude":100.29547,"reference":"Pasir Pengaraian","aliases":["Kabupaten Rokan Hulu","Pasir Pengaraian"]},{"id":"9165782","name":"Rote Ndao","province":"Nusa Tenggara Timur","country":"Indonesia","kind":"Kabupaten","latitude":-10.7263,"longitude":123.0492,"reference":"Baa","aliases":["Baa","Kabupaten Rote Ndao"]},{"id":"1214025","name":"Sabang","province":"Aceh","country":"Indonesia","kind":"Kota","latitude":5.87944,"longitude":95.33223,"reference":"Titik acuan Kota Sabang","aliases":["Kota Sabang"]},{"id":"9844902","name":"Sabu Raijua","province":"Nusa Tenggara Timur","country":"Indonesia","kind":"Kabupaten","latitude":-10.4933,"longitude":121.8393,"reference":"Seba","aliases":["Kabupaten Sabu Raijua","Seba"]},{"id":"6257933","name":"Salatiga","province":"Jawa Tengah","country":"Indonesia","kind":"Kota","latitude":-7.33278,"longitude":110.48333,"reference":"Titik acuan Kota Salatiga","aliases":["Kota Salatiga"]},{"id":"1629000","name":"Samarinda","province":"Kalimantan Timur","country":"Indonesia","kind":"Kota","latitude":-0.49167,"longitude":117.14583,"reference":"Samarinda","aliases":["Kota Samarinda"]},{"id":"1628978","name":"Sambas","province":"Kalimantan Barat","country":"Indonesia","kind":"Kabupaten","latitude":1.36259,"longitude":109.30093,"reference":"Kota Sambas","aliases":["Kabupaten Sambas","Kota Sambas"]},{"id":"9162842","name":"Samosir","province":"Sumatera Utara","country":"Indonesia","kind":"Kabupaten","latitude":2.6081,"longitude":98.6961,"reference":"Pangururan","aliases":["Kabupaten Samosir","Pangururan"]},{"id":"1628896","name":"Sampang","province":"Jawa Timur","country":"Indonesia","kind":"Kabupaten","latitude":-7.1872,"longitude":113.2394,"reference":"Sampang","aliases":["Kabupaten Sampang"]},{"id":"1628799","name":"Sanggau","province":"Kalimantan Barat","country":"Indonesia","kind":"Kabupaten","latitude":0.13333,"longitude":110.6,"reference":"Sanggau","aliases":["Kabupaten Sanggau"]},{"id":"8531251","name":"Sarmi","province":"Papua","country":"Indonesia","kind":"Kabupaten","latitude":-2.31667,"longitude":139.1,"reference":"Titik acuan Kabupaten Sarmi","aliases":["Kabupaten Sarmi"]},{"id":"1628580","name":"Sarolangun","province":"Jambi","country":"Indonesia","kind":"Kabupaten","latitude":-2.3121,"longitude":102.7271,"reference":"Sarolangun","aliases":["Kabupaten Sarolangun"]},{"id":"1628471","name":"Sawah Lunto","province":"Sumatera Barat","country":"Indonesia","kind":"Kota","latitude":-0.6,"longitude":100.75,"reference":"Titik acuan Kota Sawah Lunto","aliases":["Kota Sawah Lunto"]},{"id":"9166118","name":"Sekadau","province":"Kalimantan Barat","country":"Indonesia","kind":"Kabupaten","latitude":0.01667,"longitude":110.9,"reference":"Sekadau","aliases":["Kabupaten Sekadau"]},{"id":"1628015","name":"Selayar Islands Regency","province":"Sulawesi Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-6.1184,"longitude":120.4605,"reference":"Benteng","aliases":["Benteng"]},{"id":"9845356","name":"Seluma","province":"Bengkulu","country":"Indonesia","kind":"Kabupaten","latitude":-4.07543,"longitude":102.57739,"reference":"Tais","aliases":["Kabupaten Seluma","Tais"]},{"id":"6410701","name":"Semarang","province":"Jawa Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-7.13972,"longitude":110.405,"reference":"Ungaran","aliases":["Kabupaten Semarang","Ungaran"]},{"id":"1627893","name":"Semarang","province":"Jawa Tengah","country":"Indonesia","kind":"Kota","latitude":-6.99306,"longitude":110.42083,"reference":"Semarang","aliases":["Kota Semarang"]},{"id":"9165987","name":"Seram Bagian Barat","province":"Maluku","country":"Indonesia","kind":"Kabupaten","latitude":-3.0618,"longitude":128.1945,"reference":"Piru","aliases":["Kabupaten Seram Bagian Barat","Piru"]},{"id":"9165999","name":"Seram Bagian Timur","province":"Maluku","country":"Indonesia","kind":"Kabupaten","latitude":-3.1112,"longitude":130.4954,"reference":"Bula","aliases":["Bula","Kabupaten Seram Bagian Timur"]},{"id":"1627545","name":"Serang","province":"Banten","country":"Indonesia","kind":"Kabupaten","latitude":-6.125,"longitude":106.23278,"reference":"Ciruas","aliases":["Ciruas","Kabupaten Serang"]},{"id":"9845383","name":"Serang","province":"Banten","country":"Indonesia","kind":"Kota","latitude":-6.11528,"longitude":106.15417,"reference":"Serang","aliases":["Kota Serang"]},{"id":"6715130","name":"Serdang Bedagai","province":"Sumatera Utara","country":"Indonesia","kind":"Kabupaten","latitude":3.4845,"longitude":99.1366,"reference":"Sei Rampah","aliases":["Kabupaten Serdang Bedagai","Sei Rampah"]},{"id":"1627443","name":"Seruyan","province":"Kalimantan Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-3.39228,"longitude":112.55049,"reference":"Kuala Pembuang","aliases":["Kabupaten Seruyan","Kuala Pembuang"]},{"id":"9844901","name":"Siak","province":"Riau","country":"Indonesia","kind":"Kabupaten","latitude":0.79317,"longitude":102.0511,"reference":"Siak Sri Indrapura","aliases":["Kabupaten Siak","Siak Sri Indrapura"]},{"id":"9846670","name":"Siau Tagulandang Biaro","province":"Sulawesi Utara","country":"Indonesia","kind":"Kabupaten","latitude":2.11728,"longitude":125.37512,"reference":"Titik acuan Kabupaten Siau Tagulandang Biaro","aliases":["Kabupaten Siau Tagulandang Biaro"]},{"id":"1213854","name":"Sibolga","province":"Sumatera Utara","country":"Indonesia","kind":"Kota","latitude":1.74333,"longitude":98.78694,"reference":"Titik acuan Kota Sibolga","aliases":["Kota Sibolga"]},{"id":"1627258","name":"Sidenreng Rappang","province":"Sulawesi Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-3.92753,"longitude":119.7993,"reference":"Sidenreng","aliases":["Kabupaten Sidenreng Rappang","Sidenreng"]},{"id":"1627252","name":"Sidoarjo","province":"Jawa Timur","country":"Indonesia","kind":"Kabupaten","latitude":-7.4478,"longitude":112.7183,"reference":"Sidoarjo","aliases":["Kabupaten Sidoarjo"]},{"id":"9781856","name":"Sigi","province":"Sulawesi Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-0.94982,"longitude":119.91805,"reference":"Sigi Biromaru","aliases":["Kabupaten Sigi","Sigi Biromaru"]},{"id":"8541932","name":"Sijunjung","province":"Sumatera Barat","country":"Indonesia","kind":"Kabupaten","latitude":-0.66387,"longitude":100.95818,"reference":"Muaro","aliases":["Kabupaten Sijunjung","Muaro"]},{"id":"1627182","name":"Sikka","province":"Nusa Tenggara Timur","country":"Indonesia","kind":"Kabupaten","latitude":-8.6199,"longitude":122.2111,"reference":"Maumere","aliases":["Kabupaten Sikka","Maumere"]},{"id":"1213765","name":"Simalungun","province":"Sumatera Utara","country":"Indonesia","kind":"Kabupaten","latitude":2.9658,"longitude":98.8473,"reference":"Pematang Raya","aliases":["Kabupaten Simalungun","Pematang Raya"]},{"id":"6704825","name":"Simeulue","province":"Aceh","country":"Indonesia","kind":"Kabupaten","latitude":2.4803,"longitude":96.3801,"reference":"Sinabang","aliases":["Kabupaten Simeulue","Sinabang"]},{"id":"9845433","name":"Singkawang","province":"Kalimantan Barat","country":"Indonesia","kind":"Kota","latitude":0.90734,"longitude":109.00103,"reference":"Titik acuan Kota Singkawang","aliases":["Kota Singkawang"]},{"id":"1626894","name":"Sinjai","province":"Sulawesi Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-5.1241,"longitude":120.253,"reference":"Sinjai","aliases":["Kabupaten Sinjai"]},{"id":"1626886","name":"Sintang","province":"Kalimantan Barat","country":"Indonesia","kind":"Kabupaten","latitude":0.06667,"longitude":111.5,"reference":"Sintang","aliases":["Kabupaten Sintang"]},{"id":"1632902","name":"Situbondo","province":"Jawa Timur","country":"Indonesia","kind":"Kabupaten","latitude":-7.70623,"longitude":114.00976,"reference":"Situbondo","aliases":["Kabupaten Situbondo"]},{"id":"6258231","name":"Sleman","province":"Daerah Istimewa Yogyakarta","country":"Indonesia","kind":"Kabupaten","latitude":-7.71556,"longitude":110.35556,"reference":"Sleman","aliases":["Kabupaten Sleman"]},{"id":"1626646","name":"Solok","province":"Sumatera Barat","country":"Indonesia","kind":"Kabupaten","latitude":-0.95221,"longitude":100.621,"reference":"Arosuka","aliases":["Arosuka","Kabupaten Solok"]},{"id":"1626645","name":"Solok","province":"Sumatera Barat","country":"Indonesia","kind":"Kota","latitude":-0.8006,"longitude":100.6571,"reference":"Solok","aliases":["Kota Solok"]},{"id":"9165770","name":"Solok Selatan","province":"Sumatera Barat","country":"Indonesia","kind":"Kabupaten","latitude":-1.52722,"longitude":101.26361,"reference":"Padang Aro","aliases":["Kabupaten Solok Selatan","Padang Aro"]},{"id":"7063566","name":"Soppeng","province":"Sulawesi Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-4.3522,"longitude":119.8841,"reference":"Watansoppeng","aliases":["Kabupaten Soppeng","Watansoppeng"]},{"id":"1626541","name":"Sorong","province":"Papua Barat Daya","country":"Indonesia","kind":"Kabupaten","latitude":-0.95698,"longitude":131.33535,"reference":"Aimas","aliases":["Aimas","Kabupaten Sorong"]},{"id":"9845465","name":"Sorong","province":"Papua Barat Daya","country":"Indonesia","kind":"Kota","latitude":-0.87956,"longitude":131.26104,"reference":"Sorong","aliases":["Kota Sorong"]},{"id":"7910924","name":"Sorong Selatan","province":"Papua Barat Daya","country":"Indonesia","kind":"Kabupaten","latitude":-1.4416,"longitude":132.01428,"reference":"Teminabuan","aliases":["Kabupaten Sorong Selatan","Teminabuan"]},{"id":"1213519","name":"South Tapanuli Regency","province":"Sumatera Utara","country":"Indonesia","kind":"Kabupaten","latitude":1.60248,"longitude":99.27377,"reference":"Sipirok","aliases":["Sipirok"]},{"id":"6266177","name":"Sragen","province":"Jawa Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-7.42639,"longitude":111.02222,"reference":"Sragen","aliases":["Kabupaten Sragen"]},{"id":"6581948","name":"Subang","province":"Jawa Barat","country":"Indonesia","kind":"Kabupaten","latitude":-6.57,"longitude":107.75667,"reference":"Subang","aliases":["Kabupaten Subang"]},{"id":"8571638","name":"Subulussalam","province":"Aceh","country":"Indonesia","kind":"Kota","latitude":2.73333,"longitude":97.93333,"reference":"Titik acuan Kota Subulussalam","aliases":["Kota Subulussalam"]},{"id":"1626380","name":"Sukabumi","province":"Jawa Barat","country":"Indonesia","kind":"Kabupaten","latitude":-6.9875,"longitude":106.55139,"reference":"Pelabuhanratu","aliases":["Kabupaten Sukabumi","Pelabuhanratu"]},{"id":"1626379","name":"Sukabumi","province":"Jawa Barat","country":"Indonesia","kind":"Kota","latitude":-6.93333,"longitude":106.93333,"reference":"Titik acuan Kota Sukabumi","aliases":["Kota Sukabumi"]},{"id":"9166125","name":"Sukamara","province":"Kalimantan Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-2.62675,"longitude":111.23681,"reference":"Titik acuan Kabupaten Sukamara","aliases":["Kabupaten Sukamara"]},{"id":"1626271","name":"Sukoharjo","province":"Jawa Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-7.6725,"longitude":110.83806,"reference":"Sukoharjo","aliases":["Kabupaten Sukoharjo"]},{"id":"1626193","name":"Sumba Barat","province":"Nusa Tenggara Timur","country":"Indonesia","kind":"Kabupaten","latitude":-9.6475,"longitude":119.3889,"reference":"Waikabubak","aliases":["Kabupaten Sumba Barat","Waikabubak"]},{"id":"9845472","name":"Sumba Barat Daya","province":"Nusa Tenggara Timur","country":"Indonesia","kind":"Kabupaten","latitude":-9.4283,"longitude":119.238,"reference":"Tambolaka","aliases":["Kabupaten Sumba Barat Daya","Tambolaka"]},{"id":"9845473","name":"Sumba Tengah","province":"Nusa Tenggara Timur","country":"Indonesia","kind":"Kabupaten","latitude":-9.62941,"longitude":119.61914,"reference":"Titik acuan Kabupaten Sumba Tengah","aliases":["Kabupaten Sumba Tengah"]},{"id":"1626190","name":"Sumba Timur","province":"Nusa Tenggara Timur","country":"Indonesia","kind":"Kabupaten","latitude":-9.6567,"longitude":120.2641,"reference":"Waingapu","aliases":["Kabupaten Sumba Timur","Waingapu"]},{"id":"8594735","name":"Sumbawa","province":"Nusa Tenggara Barat","country":"Indonesia","kind":"Kabupaten","latitude":-8.49317,"longitude":117.42024,"reference":"Sumbawa Besar","aliases":["Kabupaten Sumbawa","Sumbawa Besar"]},{"id":"6984549","name":"Sumbawa Barat","province":"Nusa Tenggara Barat","country":"Indonesia","kind":"Kabupaten","latitude":-8.7449,"longitude":116.8532,"reference":"Taliwang","aliases":["Kabupaten Sumbawa Barat","Taliwang"]},{"id":"1626102","name":"Sumedang","province":"Jawa Barat","country":"Indonesia","kind":"Kabupaten","latitude":-6.85861,"longitude":107.91639,"reference":"Sumedang","aliases":["Kabupaten Sumedang"]},{"id":"8541464","name":"Sumenep","province":"Jawa Timur","country":"Indonesia","kind":"Kabupaten","latitude":-7.01152,"longitude":113.86042,"reference":"Sumenep","aliases":["Kabupaten Sumenep"]},{"id":"9845476","name":"Sungai Penuh","province":"Jambi","country":"Indonesia","kind":"Kota","latitude":-2.10896,"longitude":101.32175,"reference":"Titik acuan Kota Sungai Penuh","aliases":["Kota Sungai Penuh"]},{"id":"9172047","name":"Supiori","province":"Papua","country":"Indonesia","kind":"Kabupaten","latitude":-0.73389,"longitude":135.73611,"reference":"Sorendiweri","aliases":["Kabupaten Supiori","Sorendiweri"]},{"id":"1625820","name":"Surabaya","province":"Jawa Timur","country":"Indonesia","kind":"Kota","latitude":-7.24917,"longitude":112.75083,"reference":"Surabaya","aliases":["Kota Surabaya"]},{"id":"1625811","name":"Surakarta","province":"Jawa Tengah","country":"Indonesia","kind":"Kota","latitude":-7.55806,"longitude":110.82333,"reference":"Titik acuan Kota Surakarta","aliases":["Kota Surakarta","Solo"]},{"id":"1625714","name":"Tabalong","province":"Kalimantan Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-2.1709,"longitude":115.4077,"reference":"Tanjung","aliases":["Kabupaten Tabalong","Tanjung"]},{"id":"1625707","name":"Tabanan","province":"Bali","country":"Indonesia","kind":"Kabupaten","latitude":-8.5413,"longitude":115.12522,"reference":"Tabanan","aliases":["Kabupaten Tabanan"]},{"id":"1625545","name":"Takalar","province":"Sulawesi Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-5.4258,"longitude":119.4384,"reference":"Takalar","aliases":["Kabupaten Takalar"]},{"id":"9845477","name":"Tambrauw","province":"Papua Barat Daya","country":"Indonesia","kind":"Kabupaten","latitude":-0.80889,"longitude":132.43222,"reference":"Fef","aliases":["Fef","Kabupaten Tambrauw"]},{"id":"8613361","name":"Tana Tidung","province":"Kalimantan Utara","country":"Indonesia","kind":"Kabupaten","latitude":3.60815,"longitude":116.90668,"reference":"Tideng Pale","aliases":["Kabupaten Tana Tidung","Tideng Pale"]},{"id":"1625123","name":"Tana Toraja","province":"Sulawesi Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-3.1019,"longitude":119.8539,"reference":"Makale","aliases":["Kabupaten Tana Toraja","Makale"]},{"id":"9780988","name":"Tanah Bumbu","province":"Kalimantan Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-3.42022,"longitude":116.00611,"reference":"Batulicin","aliases":["Batulicin","Kabupaten Tanah Bumbu"]},{"id":"8594799","name":"Tanah Datar","province":"Sumatera Barat","country":"Indonesia","kind":"Kabupaten","latitude":-0.4606,"longitude":100.6107,"reference":"Batusangkar","aliases":["Batusangkar","Kabupaten Tanah Datar"]},{"id":"1625166","name":"Tanah Laut","province":"Kalimantan Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-3.7987,"longitude":114.7788,"reference":"Pelaihari","aliases":["Kabupaten Tanah Laut","Pelaihari"]},{"id":"1625083","name":"Tangerang","province":"Banten","country":"Indonesia","kind":"Kabupaten","latitude":-6.22806,"longitude":106.51389,"reference":"Tigaraksa","aliases":["Kabupaten Tangerang","Tigaraksa"]},{"id":"9849891","name":"Tangerang","province":"Banten","country":"Indonesia","kind":"Kota","latitude":-6.17944,"longitude":106.62991,"reference":"Titik acuan Kota Tangerang","aliases":["Kota Tangerang"]},{"id":"9845480","name":"Tangerang Selatan","province":"Banten","country":"Indonesia","kind":"Kota","latitude":-6.29373,"longitude":106.71244,"reference":"Titik acuan Kota Tangerang Selatan","aliases":["Kota Tangerang Selatan"]},{"id":"9845482","name":"Tanggamus","province":"Lampung","country":"Indonesia","kind":"Kabupaten","latitude":-5.50257,"longitude":104.64538,"reference":"Kota Agung","aliases":["Kabupaten Tanggamus","Kota Agung"]},{"id":"1213546","name":"Tanjung Balai","province":"Sumatera Utara","country":"Indonesia","kind":"Kota","latitude":2.95,"longitude":99.8,"reference":"Titik acuan Kota Tanjung Balai","aliases":["Kota Tanjung Balai"]},{"id":"9845496","name":"Tanjung Jabung Barat","province":"Jambi","country":"Indonesia","kind":"Kabupaten","latitude":-0.81623,"longitude":103.46111,"reference":"Kuala Tungkal","aliases":["Kabupaten Tanjung Jabung Barat","Kuala Tungkal"]},{"id":"9845498","name":"Tanjung Jabung Timur","province":"Jambi","country":"Indonesia","kind":"Kabupaten","latitude":-1.13612,"longitude":103.84987,"reference":"Muara Sabak","aliases":["Kabupaten Tanjung Jabung Timur","Muara Sabak"]},{"id":"9849940","name":"Tanjung Pinang","province":"Kepulauan Riau","country":"Indonesia","kind":"Kota","latitude":0.91667,"longitude":104.45833,"reference":"Tanjung Pinang","aliases":["Kota Tanjung Pinang"]},{"id":"1213518","name":"Tapanuli Tengah","province":"Sumatera Utara","country":"Indonesia","kind":"Kabupaten","latitude":1.6838,"longitude":98.822,"reference":"Pandan","aliases":["Kabupaten Tapanuli Tengah","Pandan"]},{"id":"6726149","name":"Tapanuli Utara","province":"Sumatera Utara","country":"Indonesia","kind":"Kabupaten","latitude":2.0028,"longitude":99.0707,"reference":"Titik acuan Kabupaten Tapanuli Utara","aliases":["Kabupaten Tapanuli Utara"]},{"id":"1624750","name":"Tapin","province":"Kalimantan Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-2.9334,"longitude":115.1621,"reference":"Rantau","aliases":["Kabupaten Tapin","Rantau"]},{"id":"8613334","name":"Tarakan","province":"Kalimantan Utara","country":"Indonesia","kind":"Kabupaten","latitude":3.35,"longitude":117.6,"reference":"Titik acuan Kabupaten Tarakan","aliases":["Kabupaten Tarakan"]},{"id":"1624646","name":"Tasikmalaya","province":"Jawa Barat","country":"Indonesia","kind":"Kabupaten","latitude":-7.3515,"longitude":108.111,"reference":"Singaparna","aliases":["Kabupaten Tasikmalaya","Singaparna"]},{"id":"1624645","name":"Tasikmalaya","province":"Jawa Barat","country":"Indonesia","kind":"Kota","latitude":-7.35472,"longitude":108.22139,"reference":"Titik acuan Kota Tasikmalaya","aliases":["Kota Tasikmalaya"]},{"id":"1213498","name":"Tebing Tinggi","province":"Sumatera Utara","country":"Indonesia","kind":"Kota","latitude":3.325,"longitude":99.14167,"reference":"Titik acuan Kota Tebing Tinggi","aliases":["Kota Tebing Tinggi"]},{"id":"9845500","name":"Tebo","province":"Jambi","country":"Indonesia","kind":"Kabupaten","latitude":-1.476,"longitude":102.4435,"reference":"Muara Tebo","aliases":["Kabupaten Tebo","Muara Tebo"]},{"id":"1624493","name":"Tegal","province":"Jawa Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-6.9816,"longitude":109.1407,"reference":"Slawi","aliases":["Kabupaten Tegal","Slawi"]},{"id":"6769512","name":"Tegal","province":"Jawa Tengah","country":"Indonesia","kind":"Kota","latitude":-6.8686,"longitude":109.1129,"reference":"Titik acuan Kota Tegal","aliases":["Kota Tegal"]},{"id":"9166002","name":"Teluk Bintuni","province":"Papua Barat","country":"Indonesia","kind":"Kabupaten","latitude":-2.10967,"longitude":133.52461,"reference":"Bintuni","aliases":["Bintuni","Kabupaten Teluk Bintuni"]},{"id":"7910908","name":"Teluk Wondama","province":"Papua Barat","country":"Indonesia","kind":"Kabupaten","latitude":-2.817,"longitude":134.5292,"reference":"Rasiei","aliases":["Kabupaten Teluk Wondama","Rasiei"]},{"id":"1624237","name":"Temanggung","province":"Jawa Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-7.31917,"longitude":110.19278,"reference":"Temanggung","aliases":["Kabupaten Temanggung"]},{"id":"7910935","name":"Ternate","province":"Maluku Utara","country":"Indonesia","kind":"Kota","latitude":0.89618,"longitude":127.31016,"reference":"Titik acuan Kota Ternate","aliases":["Kota Ternate"]},{"id":"9845501","name":"Tidore Kepulauan","province":"Maluku Utara","country":"Indonesia","kind":"Kota","latitude":0.73729,"longitude":127.5588,"reference":"Sofifi","aliases":["Kota Tidore Kepulauan","Sofifi"]},{"id":"1623840","name":"Timor Tengah Selatan","province":"Nusa Tenggara Timur","country":"Indonesia","kind":"Kabupaten","latitude":-9.83333,"longitude":124.4,"reference":"Titik acuan Kabupaten Timor Tengah Selatan","aliases":["Kabupaten Timor Tengah Selatan"]},{"id":"1623839","name":"Timor Tengah Utara","province":"Nusa Tenggara Timur","country":"Indonesia","kind":"Kabupaten","latitude":-9.44667,"longitude":124.47806,"reference":"Kefamenanu","aliases":["Kabupaten Timor Tengah Utara","Kefamenanu"]},{"id":"9165769","name":"Toba Samosir","province":"Sumatera Utara","country":"Indonesia","kind":"Kabupaten","latitude":2.3328,"longitude":99.0657,"reference":"Balige","aliases":["Balige","Kabupaten Toba Samosir"]},{"id":"9165688","name":"Tojo Una-Una Regency","province":"Sulawesi Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-0.86901,"longitude":121.58367,"reference":"Ampana","aliases":["Ampana"]},{"id":"9846654","name":"Toli-Toli","province":"Sulawesi Tengah","country":"Indonesia","kind":"Kabupaten","latitude":1.04018,"longitude":120.81764,"reference":"Toli-Toli","aliases":["Kabupaten Toli-Toli"]},{"id":"9846653","name":"Tolikara","province":"Papua Pegunungan","country":"Indonesia","kind":"Kabupaten","latitude":-3.6994,"longitude":138.4579,"reference":"Karubaga","aliases":["Kabupaten Tolikara","Karubaga"]},{"id":"9846655","name":"Tomohon","province":"Sulawesi Utara","country":"Indonesia","kind":"Kota","latitude":1.31307,"longitude":124.83404,"reference":"Titik acuan Kota Tomohon","aliases":["Kota Tomohon"]},{"id":"9846656","name":"Toraja Utara","province":"Sulawesi Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-2.9701,"longitude":119.8978,"reference":"Rantepao","aliases":["Kabupaten Toraja Utara","Rantepao"]},{"id":"1623250","name":"Trenggalek","province":"Jawa Timur","country":"Indonesia","kind":"Kabupaten","latitude":-8.0764,"longitude":111.70641,"reference":"Trenggalek","aliases":["Kabupaten Trenggalek"]},{"id":"9846657","name":"Tual","province":"Maluku","country":"Indonesia","kind":"Kota","latitude":-5.64301,"longitude":132.74935,"reference":"Titik acuan Kota Tual","aliases":["Kota Tual"]},{"id":"1623178","name":"Tuban","province":"Jawa Timur","country":"Indonesia","kind":"Kabupaten","latitude":-6.8976,"longitude":112.0649,"reference":"Tuban","aliases":["Kabupaten Tuban"]},{"id":"9846658","name":"Tulang Bawang Barat","province":"Lampung","country":"Indonesia","kind":"Kabupaten","latitude":-4.47784,"longitude":105.08142,"reference":"Panaragan","aliases":["Kabupaten Tulang Bawang Barat","Panaragan"]},{"id":"9164018","name":"Tulangbawang","province":"Lampung","country":"Indonesia","kind":"Kabupaten","latitude":-4.47131,"longitude":105.25214,"reference":"Menggala","aliases":["Kabupaten Tulangbawang","Menggala"]},{"id":"1623079","name":"Tulungagung","province":"Jawa Timur","country":"Indonesia","kind":"Kabupaten","latitude":-8.0657,"longitude":111.9025,"reference":"Tulungagung","aliases":["Kabupaten Tulungagung"]},{"id":"1622267","name":"Wajo","province":"Sulawesi Selatan","country":"Indonesia","kind":"Kabupaten","latitude":-4.0,"longitude":120.16667,"reference":"Titik acuan Kabupaten Wajo","aliases":["Kabupaten Wajo"]},{"id":"9165996","name":"Wakatobi Regency","province":"Sulawesi Tenggara","country":"Indonesia","kind":"Kabupaten","latitude":-5.3271,"longitude":123.5388,"reference":"Wanci","aliases":["Wanci"]},{"id":"1621238","name":"Waropen","province":"Papua","country":"Indonesia","kind":"Kabupaten","latitude":-2.21,"longitude":136.44722,"reference":"Botawa","aliases":["Botawa","Kabupaten Waropen"]},{"id":"9163828","name":"Way Kanan","province":"Lampung","country":"Indonesia","kind":"Kabupaten","latitude":-4.50263,"longitude":104.51926,"reference":"Blambangan Umpu","aliases":["Blambangan Umpu","Kabupaten Way Kanan"]},{"id":"9828028","name":"West Pesisir Regency","province":"Lampung","country":"Indonesia","kind":"Kabupaten","latitude":-5.19131,"longitude":103.932,"reference":"Krui","aliases":["Krui"]},{"id":"1621430","name":"Wonogiri","province":"Jawa Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-7.81444,"longitude":110.92056,"reference":"Wonogiri","aliases":["Kabupaten Wonogiri"]},{"id":"6405140","name":"Wonosobo","province":"Jawa Tengah","country":"Indonesia","kind":"Kabupaten","latitude":-7.35889,"longitude":109.90306,"reference":"Wonosobo","aliases":["Kabupaten Wonosobo"]},{"id":"9846659","name":"Yahukimo","province":"Papua Pegunungan","country":"Indonesia","kind":"Kabupaten","latitude":-4.68944,"longitude":139.35472,"reference":"Sumohai","aliases":["Kabupaten Yahukimo","Sumohai"]},{"id":"9846662","name":"Yalimo","province":"Papua Pegunungan","country":"Indonesia","kind":"Kabupaten","latitude":-3.759,"longitude":139.7075,"reference":"Elelim","aliases":["Elelim","Kabupaten Yalimo"]},{"id":"1621175","name":"Yogyakarta","province":"Daerah Istimewa Yogyakarta","country":"Indonesia","kind":"Kota","latitude":-7.80139,"longitude":110.36472,"reference":"Yogyakarta","aliases":["Jogja","Kota Yogyakarta"]}]
''';
