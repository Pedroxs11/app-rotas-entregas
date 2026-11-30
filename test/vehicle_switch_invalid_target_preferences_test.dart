import 'dart:io';

import 'package:app_rotas_entregas/app_state.dart';
import 'package:app_rotas_entregas/domain/models.dart';
import 'package:app_rotas_entregas/services/package_store.dart';
import 'package:app_rotas_entregas/services/sqlite_package_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _FailOncePackageStore implements PackageStore {
  _FailOncePackageStore(this.delegate);

  final SqlitePackageStore delegate;
  bool failNextSave = false;
  int saveCalls = 0;

  @override
  Future<void> clear() => delegate.clear();

  @override
  Future<List<DeliveryPackage>> load() => delegate.load();

  @override
  Future<bool> loadRouteOptimized() => delegate.loadRouteOptimized();

  @override
  Future<void> save(
    List<DeliveryPackage> packages, {
    bool? routeOptimized,
  }) async {
    saveCalls++;
    if (failNextSave) {
      failNextSave = false;
      throw StateError('Falha simulada durante a troca de veículo.');
    }
    await delegate.save(packages, routeOptimized: routeOptimized);
  }
}

DeliveryPackage _package(
  String id,
  int number, {
  required String zone,
  DeliveryStatus status = DeliveryStatus.pending,
}) =>
    DeliveryPackage(
      id: id,
      scanNumber: number,
      physicalZone: zone,
      status: status,
      address: AddressData(
        raw: 'Rua das Preferências, $number',
        street: 'Rua das Preferências',
        number: '$number',
        city: 'São Paulo',
        state: 'SP',
        confidence: 1,
        validation: ValidationStatus.confirmed,
      ),
      scannedAt: DateTime.utc(2026, 11, 30, 8, number),
      completedAt: status == DeliveryStatus.delivered
          ? DateTime.utc(2026, 11, 30, 9, number)
          : null,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test(
    'failed vehicle switch restores a malformed target compartment preference and retry repairs it',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'rotas-invalid-target-vehicle-preference-',
      );
      SqlitePackageStore? store;
      SqlitePackageStore? reopenedStore;
      AppState? state;
      AppState? reopenedState;

      try {
        await databaseFactory.setDatabasesPath(directory.path);
        SharedPreferences.setMockInitialValues({
          'load_vehicle_type': 'car',
          // Simulate a preference left by an older or corrupted app version.
          // The motorcycle setting is intentionally stored with the wrong type.
          'load_zones_motorcycle': true,
        });

        store = SqlitePackageStore();
        await store.save([
          _package('active-car-package', 1, zone: 'Porta-malas'),
          _package(
            'delivered-history',
            2,
            zone: 'Porta-malas',
            status: DeliveryStatus.delivered,
          ),
        ], routeOptimized: true);

        final failingStore = _FailOncePackageStore(store);
        state = AppState(store: failingStore);
        await state.init();

        expect(state.startupError, isNull);
        expect(state.vehicleType, VehicleType.car);
        expect(state.routeOptimized, isTrue);
        expect(state.packages, hasLength(2));

        failingStore.failNextSave = true;
        await expectLater(
          state.setVehicleType(VehicleType.motorcycle),
          throwsA(isA<StateError>()),
        );

        final preferences = await SharedPreferences.getInstance();
        expect(state.vehicleType, VehicleType.car);
        expect(state.activePhysicalZones, AppState.carPhysicalZones);
        expect(
          state.packages.first.physicalZone,
          'Porta-malas',
          reason: 'A failed switch must restore the in-memory car assignment.',
        );
        expect(
          preferences.getString('load_vehicle_type'),
          'car',
        );
        expect(
          preferences.getBool('load_zones_motorcycle'),
          isTrue,
          reason:
              'Rollback must restore the original preference type and value.',
        );

        final databaseAfterFailure = await store.load();
        expect(databaseAfterFailure, hasLength(2));
        expect(databaseAfterFailure.first.physicalZone, 'Porta-malas');
        expect(await store.loadRouteOptimized(), isTrue);

        // The failed operation must release the mutation queue. The retry
        // should treat the malformed preference as absent and restore the
        // motorcycle defaults before persisting the new vehicle layout.
        await state.setVehicleType(VehicleType.motorcycle);

        expect(state.vehicleType, VehicleType.motorcycle);
        expect(
          state.activePhysicalZones,
          AppState.motorcyclePhysicalZones,
        );
        expect(state.packages.first.physicalZone, isNull);
        expect(
          state.packages.last.status,
          DeliveryStatus.delivered,
        );
        expect(
          state.packages.last.physicalZone,
          'Porta-malas',
          reason: 'Delivered history must not be rewritten during a switch.',
        );
        expect(failingStore.saveCalls, 2);
        expect(
          preferences.getStringList('load_zones_motorcycle'),
          AppState.motorcyclePhysicalZones,
        );

        final savedPackages = await store.load();
        expect(savedPackages.first.physicalZone, isNull);
        expect(savedPackages.last.status, DeliveryStatus.delivered);
        expect(savedPackages.last.physicalZone, 'Porta-malas');

        state.dispose();
        state = null;
        await store.close();
        store = null;

        reopenedStore = SqlitePackageStore();
        reopenedState = AppState(store: reopenedStore);
        await reopenedState.init();

        expect(reopenedState.startupError, isNull);
        expect(reopenedState.vehicleType, VehicleType.motorcycle);
        expect(
          reopenedState.activePhysicalZones,
          AppState.motorcyclePhysicalZones,
        );
        expect(reopenedState.routeOptimized, isTrue);
        expect(reopenedState.packages, hasLength(2));
        expect(reopenedState.packages.first.physicalZone, isNull);
        expect(reopenedState.packages.last.status, DeliveryStatus.delivered);
        expect(reopenedState.packages.last.physicalZone, 'Porta-malas');
      } finally {
        state?.dispose();
        reopenedState?.dispose();
        await store?.close();
        await reopenedStore?.close();
        await directory.delete(recursive: true);
      }
    },
  );

  test(
    'failed motorcycle-to-car switch restores a malformed target compartment preference and retry repairs it',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'rotas-invalid-car-target-preference-',
      );
      SqlitePackageStore? store;
      SqlitePackageStore? reopenedStore;
      AppState? state;
      AppState? reopenedState;

      try {
        await databaseFactory.setDatabasesPath(directory.path);
        SharedPreferences.setMockInitialValues({
          'load_vehicle_type': 'motorcycle',
          'load_zones_motorcycle': [
            'Baú traseiro',
            'Bolsa lateral esquerda',
          ],
          // The car preference is intentionally stored with the wrong type.
          'load_zones_car': true,
        });

        store = SqlitePackageStore();
        await store.save([
          _package('active-motorcycle-package', 1, zone: 'Baú traseiro'),
          _package(
            'delivered-motorcycle-history',
            2,
            zone: 'Baú traseiro',
            status: DeliveryStatus.delivered,
          ),
        ], routeOptimized: true);

        final failingStore = _FailOncePackageStore(store);
        state = AppState(store: failingStore);
        await state.init();

        expect(state.startupError, isNull);
        expect(state.vehicleType, VehicleType.motorcycle);
        expect(
          state.activePhysicalZones,
          ['Baú traseiro', 'Bolsa lateral esquerda'],
        );
        expect(state.routeOptimized, isTrue);

        failingStore.failNextSave = true;
        await expectLater(
          state.setVehicleType(VehicleType.car),
          throwsA(isA<StateError>()),
        );

        final preferences = await SharedPreferences.getInstance();
        expect(state.vehicleType, VehicleType.motorcycle);
        expect(
          state.activePhysicalZones,
          ['Baú traseiro', 'Bolsa lateral esquerda'],
        );
        expect(
          state.packages.first.physicalZone,
          'Baú traseiro',
          reason: 'A failed switch must restore the motorcycle assignment.',
        );
        expect(preferences.getString('load_vehicle_type'), 'motorcycle');
        expect(
          preferences.getBool('load_zones_car'),
          isTrue,
          reason: 'Rollback must restore the malformed car preference.',
        );

        final databaseAfterFailure = await store.load();
        expect(databaseAfterFailure, hasLength(2));
        expect(databaseAfterFailure.first.physicalZone, 'Baú traseiro');
        expect(await store.loadRouteOptimized(), isTrue);

        // A retry must repair the malformed car preference and commit the
        // vehicle change without rewriting delivered-package history.
        await state.setVehicleType(VehicleType.car);

        expect(state.vehicleType, VehicleType.car);
        expect(state.activePhysicalZones, AppState.carPhysicalZones);
        expect(state.packages.first.physicalZone, isNull);
        expect(state.packages.last.status, DeliveryStatus.delivered);
        expect(state.packages.last.physicalZone, 'Baú traseiro');
        expect(failingStore.saveCalls, 2);
        expect(
          preferences.getStringList('load_zones_car'),
          AppState.carPhysicalZones,
        );

        final savedPackages = await store.load();
        expect(savedPackages.first.physicalZone, isNull);
        expect(savedPackages.last.status, DeliveryStatus.delivered);
        expect(savedPackages.last.physicalZone, 'Baú traseiro');

        state.dispose();
        state = null;
        await store.close();
        store = null;

        reopenedStore = SqlitePackageStore();
        reopenedState = AppState(store: reopenedStore);
        await reopenedState.init();

        expect(reopenedState.startupError, isNull);
        expect(reopenedState.vehicleType, VehicleType.car);
        expect(reopenedState.activePhysicalZones, AppState.carPhysicalZones);
        expect(reopenedState.routeOptimized, isTrue);
        expect(reopenedState.packages, hasLength(2));
        expect(reopenedState.packages.first.physicalZone, isNull);
        expect(reopenedState.packages.last.status, DeliveryStatus.delivered);
        expect(reopenedState.packages.last.physicalZone, 'Baú traseiro');
      } finally {
        state?.dispose();
        reopenedState?.dispose();
        await store?.close();
        await reopenedStore?.close();
        await directory.delete(recursive: true);
      }
    },
  );
}
