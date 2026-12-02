import 'dart:io';

import 'package:app_rotas_entregas/app_state.dart';
import 'package:app_rotas_entregas/domain/models.dart';
import 'package:app_rotas_entregas/services/sqlite_package_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

DeliveryPackage _package(
  int number, {
  required String zone,
  bool delivered = false,
}) =>
    DeliveryPackage(
      id: 'zone-bulk-sqlite-$number',
      scanNumber: number,
      physicalZone: zone,
      status: delivered ? DeliveryStatus.delivered : DeliveryStatus.pending,
      address: AddressData(
        raw: 'Rua da Carga, $number',
        street: 'Rua da Carga',
        number: '$number',
        city: 'São Paulo',
        state: 'SP',
        confidence: 1,
        validation: ValidationStatus.confirmed,
      ),
      scannedAt: DateTime.utc(2026, 12, 1).add(Duration(minutes: number)),
      completedAt: delivered ? DateTime.utc(2026, 12, 1, 18) : null,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test(
    'SQLite persists a 1000-package compartment bulk assignment and exact positions after restart for car and motorcycle',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'rotas-sqlite-zone-bulk-selection-',
      );

      try {
        for (final vehicle in VehicleType.values) {
          SharedPreferences.setMockInitialValues({
            'load_vehicle_type': vehicle.name,
          });

          final sourceZone = vehicle == VehicleType.car
              ? 'Frente esquerda'
              : 'Baú traseiro';
          final targetZone = vehicle == VehicleType.car
              ? 'Porta-malas'
              : 'Bolsa lateral direita';
          final vehicleDirectory = Directory(
            p.join(root.path, vehicle.name),
          );
          await vehicleDirectory.create(recursive: true);
          await databaseFactory.setDatabasesPath(vehicleDirectory.path);

          SqlitePackageStore? store;
          SqlitePackageStore? reopenedStore;
          AppState? state;
          AppState? restoredState;

          try {
            final originalPackages = [
              ...List.generate(
                1000,
                (index) => _package(index + 1, zone: sourceZone),
              ),
              _package(1001, zone: sourceZone, delivered: true),
            ];
            final originalIds =
                originalPackages.map((package) => package.id).toList();

            store = SqlitePackageStore();
            await store.save(originalPackages, routeOptimized: true);

            state = AppState(store: store);
            await state.init();

            expect(state.startupError, isNull);
            expect(state.vehicleType, vehicle);
            expect(state.routeOptimized, isTrue);
            expect(state.packages, hasLength(1001));
            expect(
              state.packages.map((package) => package.id).toList(),
              originalIds,
            );

            final activeIds = state.packages
                .where((package) => package.status != DeliveryStatus.delivered)
                .map((package) => package.id)
                .toSet();
            expect(activeIds, hasLength(1000));

            // This is the same atomic bulk mutation called by the organizer
            // after the driver selects every package in a compartment.
            await state.setPhysicalZones(activeIds, targetZone);

            expect(state.packages, hasLength(1001));
            expect(
              state.packages
                  .where((package) => package.status != DeliveryStatus.delivered)
                  .every((package) => package.physicalZone == targetZone),
              isTrue,
            );
            final delivered = state.packages.singleWhere(
              (package) => package.status == DeliveryStatus.delivered,
            );
            expect(delivered.physicalZone, sourceZone);
            expect(delivered.completedAt, DateTime.utc(2026, 12, 1, 18));

            final expectedZonesByPackage = <String, String?>{
              for (final package in state.packages)
                package.id: package.physicalZone,
            };
            final savedSnapshot = await store.load();
            expect(
              savedSnapshot.map((package) => package.id).toList(),
              originalIds,
            );
            expect(
              <String, String?>{
                for (final package in savedSnapshot)
                  package.id: package.physicalZone,
              },
              expectedZonesByPackage,
            );

            // Close the first connection and create a fresh store/state pair.
            state.dispose();
            state = null;
            await store.close();
            store = null;

            reopenedStore = SqlitePackageStore();
            restoredState = AppState(store: reopenedStore);
            await restoredState.init();

            expect(restoredState.startupError, isNull);
            expect(restoredState.vehicleType, vehicle);
            expect(restoredState.activePhysicalZones, contains(targetZone));
            expect(restoredState.routeOptimized, isTrue);
            expect(restoredState.packages, hasLength(1001));
            expect(
              restoredState.packages.map((package) => package.id).toList(),
              originalIds,
            );
            expect(
              <String, String?>{
                for (final package in restoredState.packages)
                  package.id: package.physicalZone,
              },
              expectedZonesByPackage,
              reason: 'Every package must recover its exact compartment after SQLite restart.',
            );

            final restoredDelivered = restoredState.packages.singleWhere(
              (package) => package.status == DeliveryStatus.delivered,
            );
            expect(restoredDelivered.physicalZone, sourceZone);
            expect(
              restoredDelivered.completedAt,
              DateTime.utc(2026, 12, 1, 18),
            );
            expect(
              restoredState.packages
                  .where((package) => package.status != DeliveryStatus.delivered)
                  .length,
              1000,
            );
          } finally {
            state?.dispose();
            restoredState?.dispose();
            await store?.close();
            await reopenedStore?.close();
          }
        }
      } finally {
        await root.delete(recursive: true);
      }
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
