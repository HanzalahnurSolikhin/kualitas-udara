import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:kualitas_udara/main.dart';

class MemoryStore implements LocationStore {
  City? city;
  bool fail = false;
  @override
  Future<City?> read() async => city;
  @override
  Future<String?> readLegacy() async => null;
  @override
  Future<void> save(City value) async {
    if (fail) throw Exception('Storage unavailable');
    city = value;
  }
}

Map<String, dynamic> airJson({dynamic aqi = 42}) => {
  'timezone': 'Asia/Makassar',
  'current': {
    'time': '2026-10-24T12:00',
    'us_aqi': aqi,
    'pm2_5': 7.2,
    'pm10': 11.4,
  },
};

http.Response response(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

City get gowa => indonesiaCities.firstWhere((city) => city.name == 'Gowa');

Future<void> tapVisible(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pump();
  expect(target.hitTestable(), findsOneWidget);
  await tester.tap(target);
}

void main() {
  setUp(() => WidgetController.hitTestWarningShouldBeFatal = true);
  tearDown(() => WidgetController.hitTestWarningShouldBeFatal = false);
  test('daftar mencakup 514 kabupaten/kota dan Jakarta', () {
    expect(indonesiaCities.length, 515);
    expect(indonesiaCities.map((city) => city.id).toSet().length, 515);
  });
  test('Goa diberi saran Gowa Sulawesi Selatan', () {
    final result = searchLocal('goa');
    expect(result.first.name, 'Gowa');
    expect(result.first.province, contains('Sulawesi Selatan'));
    expect(result.first.reference, 'Sungguminasa');
  });
  test('huruf tertukar dan hilang ditangani', () {
    expect(searchLocal('makssar').first.name, 'Makassar');
    expect(searchLocal('makasaar').first.name, 'Makassar');
    expect(editDistance('gowa', 'gowwa'), 1);
    expect(editDistance('gowa', 'gwoa'), 1);
  });
  test('normalisasi nama resmi dan huruf kapital', () {
    expect(searchLocal('KABUPATEN GOWA').first.name, 'Gowa');
    expect(searchLocal('Gowa, Sulawesi Selatan').first.name, 'Gowa');
    expect(searchLocal('Gowa, Jawa Barat'), isEmpty);
  });
  test('nama kota dan kabupaten sama tetap punya pilihan berbeda', () {
    final exact = searchLocal(
      'Bandung',
    ).where((city) => city.name == 'Bandung');
    expect(
      exact.map((city) => city.kind).toSet(),
      containsAll(['Kota', 'Kabupaten']),
    );
  });
  test('teks acak tidak dipaksa cocok dan input kosong aman', () {
    expect(searchLocal('zzzzzzzz'), isEmpty);
    expect(searchLocal(''), isEmpty);
    expect(searchLocal('a'), isEmpty);
  });
  test('lokasi tersimpan dapat dibaca kembali', () {
    final restored = City.fromJson(jsonDecode(jsonEncode(gowa.toJson())));
    expect(restored.latitude, gowa.latitude);
    expect(restored.province, gowa.province);
    expect(
      () => City.fromJson({'name': 'Gowa', 'latitude': 999, 'longitude': 119}),
      throwsFormatException,
    );
  });
  test('AQI null tidak diganti nol', () {
    expect(
      () => AirReading.fromJson(gowa, airJson(aqi: null)),
      throwsA(isA<AppError>()),
    );
    expect(AirReading.fromJson(gowa, airJson(aqi: 0)).aqi, 0);
    expect(
      () => AirReading.fromJson(gowa, airJson(aqi: -1)),
      throwsA(isA<AppError>()),
    );
  });
  test(
    'permintaan menggunakan koordinat lokasi pilihan dan skala US AQI',
    () async {
      final api = AirApi(
        client: MockClient((request) async {
          expect(request.url.host, 'air-quality-api.open-meteo.com');
          expect(request.url.queryParameters['latitude'], '${gowa.latitude}');
          expect(request.url.queryParameters['longitude'], '${gowa.longitude}');
          expect(request.url.queryParameters['current'], 'us_aqi,pm2_5,pm10');
          expect(request.url.queryParameters.containsKey('token'), isFalse);
          return response(airJson());
        }),
      );
      expect((await api.fetch(gowa)).aqi, 42);
      api.close();
    },
  );
  test(
    'mode Indonesia memakai countryCode dan Dunia meminta hasil global',
    () async {
      final api = AirApi(
        client: MockClient((request) async {
          if (request.url.queryParameters['name'] == 'Surabaya') {
            expect(request.url.queryParameters['countryCode'], 'ID');
          } else {
            expect(
              request.url.queryParameters.containsKey('countryCode'),
              isFalse,
            );
          }
          return response({});
        }),
      );
      expect(await api.search('Surabaya', worldwide: false), isEmpty);
      expect(await api.search('London', worldwide: true), isEmpty);
      api.close();
    },
  );
  test('HTTP gagal dan JSON rusak menghasilkan pesan yang aman', () async {
    final api = AirApi(client: MockClient((_) async => response({}, 429)));
    await expectLater(api.fetch(gowa), throwsA(isA<AppError>()));
    api.close();
    final broken = AirApi(
      client: MockClient((_) async => http.Response('bad', 200)),
    );
    await expectLater(broken.fetch(gowa), throwsA(isA<AppError>()));
    broken.close();
  });
  testWidgets('Goa meminta konfirmasi Gowa lalu memuat dan menyimpan data', (
    tester,
  ) async {
    final pending = Completer<http.Response>();
    final store = MemoryStore();
    var calls = 0;
    final api = AirApi(
      client: MockClient((request) {
        if (request.url.host.startsWith('geocoding')) {
          return Future.value(response({}));
        }
        calls++;
        return pending.future;
      }),
    );
    await tester.pumpWidget(MyApp(api: api, store: store));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'goa');
    await tester.pumpAndSettle();
    expect(find.text('Mungkin maksud Anda Gowa?'), findsOneWidget);
    expect(calls, 0);
    await tapVisible(tester, find.widgetWithText(ListTile, 'Gowa').first);
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    pending.complete(response(airJson()));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('42'),
      150,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(find.text('42'), findsOneWidget);
    expect(find.text('US AQI · Estimasi model'), findsOneWidget);
    expect(store.city?.name, 'Gowa');
    expect(tester.takeException(), isNull);
    api.close();
  });
  testWidgets('hasil pencarian lama tidak mengganti input terbaru', (
    tester,
  ) async {
    final pending = Completer<http.Response>();
    final api = AirApi(
      client: MockClient(
        (request) => request.url.queryParameters['name'] == 'zzzzzzzz'
            ? pending.future
            : Future.value(response({})),
      ),
    );
    await tester.pumpWidget(MyApp(api: api, store: MemoryStore()));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'zzzzzzzz');
    await tester.pump(const Duration(milliseconds: 450));
    await tester.enterText(find.byType(TextField), 'goa');
    await tester.pump();
    pending.complete(
      response({
        'results': [
          {
            'id': 123,
            'name': 'Salah Lokasi',
            'latitude': -6,
            'longitude': 107,
            'country': 'Indonesia',
          },
        ],
      }),
    );
    await tester.pumpAndSettle();
    expect(find.text('Mungkin maksud Anda Gowa?'), findsOneWidget);
    expect(find.text('Salah Lokasi'), findsNothing);
    api.close();
  });
  testWidgets('kota terakhir dipulihkan tanpa meminta AQI otomatis', (
    tester,
  ) async {
    final store = MemoryStore()..city = gowa;
    var calls = 0;
    final api = AirApi(
      client: MockClient((_) async {
        calls++;
        return response(airJson());
      }),
    );
    await tester.pumpWidget(MyApp(api: api, store: store));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'Gowa',
    );
    expect(calls, 0);
    api.close();
  });
  testWidgets('penyimpanan gagal tidak menggagalkan hasil AQI', (tester) async {
    final api = AirApi(client: MockClient((_) async => response(airJson())));
    await tester.pumpWidget(MyApp(api: api, store: MemoryStore()..fail = true));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Gowa');
    await tapVisible(tester, find.text('Cek kualitas udara'));
    await tester.pumpAndSettle();
    expect(find.text('Lokasi gagal disimpan.'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('42'),
      150,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(find.text('42'), findsOneWidget);
    expect(tester.takeException(), isNull);
    api.close();
  });
  testWidgets('layar sempit tidak menimbulkan overflow', (tester) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = AirApi(client: MockClient((_) async => response(airJson())));
    await tester.pumpWidget(MyApp(api: api, store: MemoryStore()));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'goa');
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.widgetWithText(ListTile, 'Gowa').first);
    await tapVisible(tester, find.widgetWithText(ListTile, 'Gowa').first);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    api.close();
  });
  testWidgets('hasil AQI lama disembunyikan ketika lokasi pencarian berubah', (
    tester,
  ) async {
    final api = AirApi(client: MockClient((_) async => response(airJson())));
    await tester.pumpWidget(MyApp(api: api, store: MemoryStore()));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Gowa');
    await tapVisible(tester, find.text('Cek kualitas udara'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('42'),
      150,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(find.text('42'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.byType(TextField),
      -200,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.enterText(find.byType(TextField), 'Makassar');
    await tester.pumpAndSettle();
    expect(find.text('42'), findsNothing);
    expect(find.text('Pilih lokasi yang sesuai'), findsOneWidget);
    api.close();
  });
  test('kecamatan lokal punya koordinat sendiri dan koreksi ejaan', () {
    expect(indonesiaDistricts.length, 7113);
    final result = searchLocal('Kecamatan Somba Opu, Sulawesi Selatan');
    expect(result.first.name, 'Somba Opu');
    expect(result.first.kind, 'Kecamatan / distrik');
    expect(result.first.latitude, -5.20722);
    expect(searchLocal('pallanga, Sulawesi Selatan').first.name, 'Pallangga');
  });

  test('batas kategori sesuai angka US AQI yang ditampilkan', () {
    final cases = <double, String>{
      0: 'Baik',
      50: 'Baik',
      51: 'Sedang',
      100: 'Sedang',
      101: 'Tidak sehat bagi kelompok sensitif',
      150: 'Tidak sehat bagi kelompok sensitif',
      151: 'Tidak sehat',
      200: 'Tidak sehat',
      201: 'Sangat tidak sehat',
      300: 'Sangat tidak sehat',
      301: 'Berbahaya',
      650: 'Berbahaya',
    };
    for (final entry in cases.entries) {
      expect(aqiCategory(entry.key).$1, entry.value);
    }
    expect(aqiCategory(50.6).$1, 'Sedang');
  });

  test('API Dunia menyaring ID sebelum membatasi jumlah hasil', () async {
    final api = AirApi(
      client: MockClient((request) async {
        expect(request.url.queryParameters['count'], '100');
        return response({
          'results': [
            for (var i = 0; i < 15; i++)
              {
                'id': i,
                'name': 'Indonesia $i',
                'country': 'Indonesia',
                'country_code': 'ID',
                'latitude': -5,
                'longitude': 119,
              },
            {
              'id': 90,
              'name': 'London',
              'country': 'United Kingdom',
              'country_code': 'GB',
              'latitude': 51.5,
              'longitude': -0.12,
            },
          ],
        });
      }),
    );
    final world = await api.search('London', worldwide: true);
    expect(world.map((c) => c.name), ['London']);
    final local = await api.search('London', worldwide: false);
    expect(local.every((c) => c.isIndonesia), isTrue);
    expect(local.length, 12);
    api.close();
  });

  test('metadata kecamatan online dan koordinat grid dibaca benar', () {
    final city = City.fromJson({
      'id': 1,
      'name': 'Pallangga',
      'feature_code': 'ADM3',
      'country': 'Indonesia',
      'country_code': 'ID',
      'admin1': 'Sulawesi Selatan',
      'admin2': 'Gowa',
      'latitude': -5.25,
      'longitude': 119.46,
    });
    expect(city.kind, 'Kecamatan / distrik');
    expect(city.subtitle, contains('Gowa'));
    expect(City.fromJson(city.toJson()).district, 'Gowa');
    final reading = AirReading.fromJson(city, {
      ...airJson(),
      'latitude': -5.2,
      'longitude': 119.6,
    });
    expect(reading.gridLatitude, -5.2);
    expect(reading.gridLongitude, 119.6);
  });

  testWidgets('Dunia tidak menampilkan daftar lokal Indonesia', (tester) async {
    final api = AirApi(
      client: MockClient(
        (request) async => response({
          'results': [
            {
              'id': 10,
              'name': 'Gowa',
              'country': 'Indonesia',
              'country_code': 'ID',
              'latitude': -5.2,
              'longitude': 119.5,
            },
            {
              'id': 11,
              'name': 'Goa',
              'country': 'India',
              'country_code': 'IN',
              'latitude': 15.5,
              'longitude': 73.8,
            },
          ],
        }),
      ),
    );
    await tester.pumpWidget(MyApp(api: api, store: MemoryStore()));
    await tester.pumpAndSettle();
    await tapVisible(tester, find.widgetWithText(ChoiceChip, 'Dunia'));
    await tester.enterText(find.byType(TextField), 'goa');
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ListTile, 'Gowa'), findsNothing);
    expect(find.widgetWithText(ListTile, 'Goa'), findsOneWidget);
    expect(find.text('Dunia: hanya lokasi di luar Indonesia.'), findsOneWidget);
    api.close();
  });

  testWidgets('pencarian online tetap berjalan saat saran lokal tersedia', (
    tester,
  ) async {
    var searches = 0;
    final api = AirApi(
      client: MockClient((request) async {
        searches++;
        return response({
          'results': [
            {
              'id': 998899,
              'name': 'Gowa Online',
              'country': 'Indonesia',
              'country_code': 'ID',
              'latitude': -5.2,
              'longitude': 119.5,
            },
          ],
        });
      }),
    );
    await tester.pumpWidget(MyApp(api: api, store: MemoryStore()));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Gowa');
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pumpAndSettle();
    expect(searches, 1);
    expect(find.widgetWithText(ListTile, 'Gowa Online'), findsOneWidget);
    api.close();
  });

  testWidgets('pilihan kecamatan meminta AQI dengan koordinat kecamatan', (
    tester,
  ) async {
    final district = searchLocal('Somba Opu').first;
    final store = MemoryStore();
    final api = AirApi(
      client: MockClient((request) async {
        if (request.url.host.startsWith('geocoding')) return response({});
        expect(request.url.queryParameters['latitude'], '${district.latitude}');
        expect(
          request.url.queryParameters['longitude'],
          '${district.longitude}',
        );
        expect(request.url.queryParameters['domains'], 'cams_global');
        return response({
          ...airJson(aqi: 101),
          'latitude': -5.2,
          'longitude': 119.6,
        });
      }),
    );
    await tester.pumpWidget(MyApp(api: api, store: store));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Somba Opu');
    await tester.pumpAndSettle();
    await tapVisible(tester, find.widgetWithText(ListTile, 'Somba Opu').first);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('101'),
      150,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(find.text('101'), findsOneWidget);
    expect(find.text('Tidak sehat bagi kelompok sensitif'), findsOneWidget);
    expect(store.city?.id, district.id);
    expect(find.text('Pusat grid model: -5.2000, 119.6000'), findsOneWidget);
    expect(tester.takeException(), isNull);
    api.close();
  });

  testWidgets('lokasi luar Indonesia dipulihkan dengan mode Dunia', (
    tester,
  ) async {
    final store = MemoryStore()
      ..city = const City(
        id: 'GB1',
        name: 'London',
        province: 'England',
        country: 'United Kingdom',
        countryCode: 'GB',
        kind: 'Lokasi',
        latitude: 51.5,
        longitude: -0.12,
        reference: 'London',
      );
    final api = AirApi(client: MockClient((_) async => response({})));
    await tester.pumpWidget(MyApp(api: api, store: store));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Dunia'))
          .selected,
      isTrue,
    );
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'London',
    );
    api.close();
  });
}
