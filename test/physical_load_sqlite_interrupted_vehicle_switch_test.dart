import 'dart:io';

import 'package:app_rotas_entregas/app_state.dart';
import 'package:app_rotas_entregas/domain/models.dart';
import 'package:app_rotas_entregas/services/sqlite_package_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

DeliveryPackage _package(
  String id,
  int number, {
  String? zone,
  DeliveryStatus status = DeliveryStatus.pending,
}) =>
    DeliveryPackage(
      id: id,
      scanNumber: number,
      physicalZone: zone,
      status: status,
      address: AddressData(
        raw: 'Rua da Recuperação, $number',
        street: 'Rua da Recuperação',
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

  final scenarios = [
    (
      previousVehicle: VehicleType.car,
      savedVehicle: VehicleType.motorcycle,
      previousZone: 'Porta-malas',
      savedZone: 'Baú traseiro',
      savedZones: <String>['Baú traseiro', 'Bolsa lateral esquerda'],
    ),
    (
      previousVehicle: VehicleType.motorcycle,
      savedVehicle: VehicleType.car,
      previousZone: 'Bolsa lateral direita',
      savedZone: 'Frente esquerda',
      savedZones: <String>['Frente esquerda', 'Porta-malas'],
    ),
  ];

  for (final scenario in scenarios) {
    test(
      'SQLite startup recovers an interrupted ${scenario.previousVehicle.name}-to-${scenario.savedVehicle.name} switch',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'rotas-interrupted-vehicle-switch-${scenario.savedVehicle.name}-',
        );
        SqlitePackageStore? store;
        AppState? state;
        SqlitePackageStore? reopenedStore;
        AppState? reopenedState;

        try {
          await databaseFactory.setDatabasesPath(directory.path);

          final original = [
            _package(
              'old-vehicle-position',
              1,
              zone: scenario.previousZone,
            ),
            _package('custom-package-label', 2, zone: 'A-01'),
            _package(
              'delivered-history',
              3,
              zone: scenario.previousZone,
              status: DeliveryStatus.delivered,
            ),
            _package(
              'target-vehicle-position',
              4,
              zone: scenario.savedZone,
            ),
          ];

          // Persist the old vehicle's package positions first.
          final seedStore = SqlitePackageStore();
          await seedStore.save(original, routeOptimized: true);
          await seedStore.close();

          // Simulate process termination after the selected vehicle and its
          // compartment preferences were saved, but before SQLite positions
          // for the old vehicle were reconciled.
          final savedZonesKey = scenario.savedVehicle == VehicleType.car
              ? 'load_zones_car'
              : 'load_zones_motorcycle';
          final previousZonesKey = scenario.previousVehicle == VehicleType.car
              ? 'load_zones_car'
              : 'load_zones_motorcycle';
          final previousZones = scenario.previousVehicle == VehicleType.car
              ? AppState.carPhysicalZones
              : AppState.motorcyclePhysicalZones;
          SharedPreferences.setMockInitialValues({
            'load_vehicle_type': scenario.savedVehicle.name,
            savedZonesKey: scenario.savedZones,
            previousZonesKey: previousZones,
          });

          store = SqlitePackageStore();
          state = AppState(store: store);
          await state.init();

          expect(state.startupError, isNull);
          expect(state.vehicleType, scenario.savedVehicle);
          expect(state.activePhysicalZones, scenario.savedZones);
          expect(state.routeOptimized, isTrue);
          expect(state.packages, hasLength(4));

          final expectedZones = [
            null,
            'A-01',
            scenario.previousZone,
            scenario.savedZone,
          ];
          expect(
            state.packages.map((package) => package.physicalZone).toList(),
            expectedZones,
            reason:
                'Only stale active positions from the previous vehicle should be cleared.',
          );
          expect(
            (await store.load())
                .map((package) => package.physicalZone)
                .toList(),
            expectedZones,
            reason: 'Startup recovery must be persisted to SQLite.',
          );
          expect(await store.loadRouteOptimized(), isTrue);
          expect(
            state.packages
                .singleWhere((package) => package.id == 'delivered-history')
                .completedAt,
            DateTime.utc(2026, 11, 30, 9, 3),
          );

          state.dispose();
          state = null;
          await store.close();
          store = null;

          // A second process start must see the repaired route, not repeat a
          // destructive normalization or lose custom/delivered labels.
          reopenedStore = SqlitePackageStore();
          reopenedState = AppState(store: reopenedStore);
          await reopenedState.init();

          expect(reopenedState.startupError, isNull);
          expect(reopenedState.vehicleType, scenario.savedVehicle);
          expect(reopenedState.activePhysicalZones, scenario.savedZones);
          expect(reopenedState.routeOptimized, isTrue);
          expect(
            reopenedState.packages
                .map((package) => package.physicalZone)
                .toList(),
            expectedZones,
          );
          expect(
            reopenedState.packages
                .singleWhere((package) => package.id == 'delivered-history')
                .status,
            DeliveryStatus.delivered,
          );
          expect(
            reopenedState.packages
                .singleWhere((package) => package.id == 'custom-package-label')
                .physicalZone,
            'A-01',
          );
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
}
