import 'dart:io';

import 'package:app_rotas_entregas/app_state.dart';
import 'package:app_rotas_entregas/domain/models.dart';
import 'package:app_rotas_entregas/services/sqlite_package_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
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
        raw: 'Rua da Carga, $number',
        street: 'Rua da Carga',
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

  for (final vehicle in VehicleType.values) {
    final targetZone = vehicle == VehicleType.car
        ? AppState.carPhysicalZones.first
        : AppState.motorcyclePhysicalZones.first;

    test(
      'SQLite bulk compartment assignment rolls back every row and retries for ${vehicle.name}',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'rotas-sqlite-assignment-atomicity-${vehicle.name}-',
        );
        SqlitePackageStore? store;
        AppState? state;
        SqlitePackageStore? reopenedStore;
        AppState? reopenedState;

        try {
          await databaseFactory.setDatabasesPath(directory.path);
          SharedPreferences.setMockInitialValues({
            'load_vehicle_type': vehicle.name,
          });

          final original = [
            _package('assignment-first', 1),
            _package('assignment-failure', 2),
            _package('assignment-third', 3),
            _package(
              'assignment-delivered-history',
              4,
              zone: 'HISTORICO',
              status: DeliveryStatus.delivered,
            ),
          ];
          final seedStore = SqlitePackageStore();
          await seedStore.save(original, routeOptimized: true);
          await seedStore.close();

          // Abort the second package update after the first update has already
          // been queued in SQLite's batch. The transaction must roll back both.
          final database = await databaseFactory.openDatabase(
            p.join(directory.path, 'delivery_routes.db'),
          );
          await database.execute('''
            CREATE TRIGGER abort_bulk_assignment
            BEFORE UPDATE ON packages
            WHEN NEW.id = 'assignment-failure'
            BEGIN
              SELECT RAISE(ABORT, 'forced bulk assignment failure');
            END
          ''');
          await database.close();

          store = SqlitePackageStore();
          state = AppState(store: store);
          await state.init();

          expect(state.startupError, isNull);
          expect(state.vehicleType, vehicle);
          expect(state.routeOptimized, isTrue);
          expect(state.packages, hasLength(4));

          const activeIds = {
            'assignment-first',
            'assignment-failure',
            'assignment-third',
          };
          await expectLater(
            state.setPhysicalZones(activeIds, targetZone),
            throwsA(isA<Exception>()),
          );

          final expectedAfterFailure = [
            null,
            null,
            null,
            'HISTORICO',
          ];
          expect(
            state.packages.map((package) => package.physicalZone).toList(),
            expectedAfterFailure,
            reason: 'The in-memory snapshot must roll back as one operation.',
          );
          expect(
            (await store.load())
                .map((package) => package.physicalZone)
                .toList(),
            expectedAfterFailure,
            reason: 'SQLite must not retain a partial bulk assignment.',
          );
          expect(await store.loadRouteOptimized(), isTrue);
          expect(state.routeOptimized, isTrue);

          state.dispose();
          state = null;
          await store.close();
          store = null;

          // Remove the injected failure, then retry using a fresh store and
          // state so the assertion also covers recovery after a restart.
          final repairDatabase = await databaseFactory.openDatabase(
            p.join(directory.path, 'delivery_routes.db'),
          );
          await repairDatabase.execute(
            'DROP TRIGGER abort_bulk_assignment',
          );
          await repairDatabase.close();

          store = SqlitePackageStore();
          state = AppState(store: store);
          await state.init();

          expect(state.vehicleType, vehicle);
          expect(state.routeOptimized, isTrue);
          expect(
            state.packages.map((package) => package.physicalZone).toList(),
            expectedAfterFailure,
          );

          await state.setPhysicalZones(activeIds, targetZone);

          expect(
            state.packages.map((package) => package.physicalZone).toList(),
            [targetZone, targetZone, targetZone, 'HISTORICO'],
          );
          expect(
            (await store.load())
                .map((package) => package.physicalZone)
                .toList(),
            [targetZone, targetZone, targetZone, 'HISTORICO'],
          );
          expect(await store.loadRouteOptimized(), isTrue);

          state.dispose();
          state = null;
          await store.close();
          store = null;

          reopenedStore = SqlitePackageStore();
          reopenedState = AppState(store: reopenedStore);
          await reopenedState.init();

          expect(reopenedState.startupError, isNull);
          expect(reopenedState.vehicleType, vehicle);
          expect(reopenedState.activePhysicalZones, isNotEmpty);
          expect(reopenedState.routeOptimized, isTrue);
          expect(reopenedState.packages, hasLength(4));
          expect(
            reopenedState.packages.map((package) => package.physicalZone).toList(),
            [targetZone, targetZone, targetZone, 'HISTORICO'],
            reason: 'The successful retry must survive a process restart.',
          );
          expect(
            reopenedState.packages
                .singleWhere(
                  (package) => package.id == 'assignment-delivered-history',
                )
                .status,
            DeliveryStatus.delivered,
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

    test(
      'SQLite single compartment assignment rolls back and retries for ${vehicle.name}',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'rotas-sqlite-single-assignment-${vehicle.name}-',
        );
        SqlitePackageStore? store;
        AppState? state;
        SqlitePackageStore? reopenedStore;
        AppState? reopenedState;

        try {
          await databaseFactory.setDatabasesPath(directory.path);
          SharedPreferences.setMockInitialValues({
            'load_vehicle_type': vehicle.name,
          });

          final original = [
            _package('single-assignment-first', 1),
            _package('single-assignment-failure', 2),
            _package('single-assignment-third', 3),
            _package(
              'single-assignment-delivered-history',
              4,
              zone: 'HISTORICO',
              status: DeliveryStatus.delivered,
            ),
          ];
          final seedStore = SqlitePackageStore();
          await seedStore.save(original, routeOptimized: true);
          await seedStore.close();

          final database = await databaseFactory.openDatabase(
            p.join(directory.path, 'delivery_routes.db'),
          );
          await database.execute('''
            CREATE TRIGGER abort_single_assignment
            BEFORE UPDATE ON packages
            WHEN NEW.id = 'single-assignment-failure'
            BEGIN
              SELECT RAISE(ABORT, 'forced single assignment failure');
            END
          ''');
          await database.close();

          store = SqlitePackageStore();
          state = AppState(store: store);
          await state.init();

          await expectLater(
            state.setPhysicalZone('single-assignment-failure', targetZone),
            throwsA(isA<Exception>()),
          );

          const unchangedZones = [null, null, null, 'HISTORICO'];
          expect(
            state.packages.map((package) => package.physicalZone).toList(),
            unchangedZones,
            reason: 'A failed single assignment must restore the in-memory snapshot.',
          );
          expect(
            (await store.load())
                .map((package) => package.physicalZone)
                .toList(),
            unchangedZones,
            reason: 'SQLite must retain the previous single-package position.',
          );
          expect(await store.loadRouteOptimized(), isTrue);

          state.dispose();
          state = null;
          await store.close();
          store = null;

          final repairDatabase = await databaseFactory.openDatabase(
            p.join(directory.path, 'delivery_routes.db'),
          );
          await repairDatabase.execute('DROP TRIGGER abort_single_assignment');
          await repairDatabase.close();

          store = SqlitePackageStore();
          state = AppState(store: store);
          await state.init();
          await state.setPhysicalZone('single-assignment-failure', targetZone);

          final expectedZones = [null, targetZone, null, 'HISTORICO'];
          expect(
            state.packages.map((package) => package.physicalZone).toList(),
            expectedZones,
          );
          expect(
            (await store.load())
                .map((package) => package.physicalZone)
                .toList(),
            expectedZones,
          );
          expect(await store.loadRouteOptimized(), isTrue);

          state.dispose();
          state = null;
          await store.close();
          store = null;

          reopenedStore = SqlitePackageStore();
          reopenedState = AppState(store: reopenedStore);
          await reopenedState.init();

          expect(reopenedState.startupError, isNull);
          expect(reopenedState.vehicleType, vehicle);
          expect(reopenedState.routeOptimized, isTrue);
          expect(reopenedState.packages, hasLength(4));
          expect(
            reopenedState.packages
                .map((package) => package.physicalZone)
                .toList(),
            expectedZones,
            reason: 'The single assignment must survive a process restart.',
          );
          expect(
            reopenedState.packages
                .singleWhere(
                  (package) => package.id == 'single-assignment-delivered-history',
                )
                .status,
            DeliveryStatus.delivered,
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
