import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:app_rotas_entregas/app_state.dart';
import 'package:app_rotas_entregas/domain/models.dart';
import 'package:app_rotas_entregas/screens/load_screen.dart';
import 'package:app_rotas_entregas/services/package_store.dart';
import 'package:app_rotas_entregas/services/sqlite_package_store.dart';

class _CountingSqlitePackageStore implements PackageStore {
  _CountingSqlitePackageStore(this.inner);

  final SqlitePackageStore inner;
  int saves = 0;
  Completer<void>? _nextSave;

  Future<void> waitForNextSave() {
    if (_nextSave != null) {
      throw StateError('A package save is already being observed.');
    }
    final completer = Completer<void>();
    _nextSave = completer;
    return completer.future;
  }

  @override
  Future<void> clear() => inner.clear();

  @override
  Future<List<DeliveryPackage>> load() => inner.load();

  @override
  Future<bool> loadRouteOptimized() => inner.loadRouteOptimized();

  @override
  Future<void> save(
    List<DeliveryPackage> value, {
    bool? routeOptimized,
  }) async {
    try {
      await inner.save(value, routeOptimized: routeOptimized);
      saves++;
      final waiter = _nextSave;
      _nextSave = null;
      if (waiter != null && !waiter.isCompleted) waiter.complete();
    } catch (error, stackTrace) {
      final waiter = _nextSave;
      _nextSave = null;
      if (waiter != null && !waiter.isCompleted) {
        waiter.completeError(error, stackTrace);
      }
      rethrow;
    }
  }

  Future<void> close() => inner.close();
}

DeliveryPackage _package(
  int number, {
  required String zone,
  bool delivered = false,
}) =>
    DeliveryPackage(
      id: 'zone-bulk-$number',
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

Future<void> _pumpUi(WidgetTester tester) async {
  // Avoid waiting for indeterminate progress indicators while SQLite saves.
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 200));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  testWidgets(
    'selects and redistributes every package in one compartment through SQLite for car and motorcycle',
    (tester) async {
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final root = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('rotas-zone-bulk-selection-'),
      ))!;

      try {
        for (final vehicle in [VehicleType.car, VehicleType.motorcycle]) {
          SharedPreferences.setMockInitialValues({
            'load_vehicle_type': vehicle.name,
          });

          final vehicleDirectory = Directory(
            p.join(root.path, vehicle.name),
          );
          await tester.runAsync(
            () => vehicleDirectory.create(recursive: true),
          );
          await tester.runAsync(
            () => databaseFactory.setDatabasesPath(vehicleDirectory.path),
          );

          final store = _CountingSqlitePackageStore(SqlitePackageStore());
          SqlitePackageStore? reopenedStore;
          AppState? state;
          AppState? restoredState;

          try {
            final sourceZone = vehicle == VehicleType.car
                ? 'Frente esquerda'
                : 'Baú traseiro';
            final targetZone = vehicle == VehicleType.car
                ? 'Porta-malas'
                : 'Bolsa lateral direita';

            final originalPackages = [
              ...List.generate(
                1000,
                (index) => _package(index + 1, zone: sourceZone),
              ),
              _package(1001, zone: sourceZone, delivered: true),
            ];
            final expectedIds =
                originalPackages.map((package) => package.id).toSet();

            await tester.runAsync(
              () => store.save(originalPackages, routeOptimized: true),
            );
            // Ignore the seed write; the assertion below counts only UI actions.
            store.saves = 0;

            state = AppState(store: store);
            await tester.runAsync(() => state!.init());

            expect(state.packages, hasLength(1001));
            expect(state.packages.map((package) => package.id).toSet(), expectedIds);
            expect(state.routeOptimized, isTrue);
            expect(state.vehicleType, vehicle);

            await tester.pumpWidget(
              MaterialApp(home: LoadScreen(state: state)),
            );
            await _pumpUi(tester);

            await tester.tap(find.byTooltip('Selecionar vários'));
            await _pumpUi(tester);

            final selectZone = find.byKey(
              ValueKey('load-zone-select-all-$sourceZone'),
            );
            await tester.ensureVisible(selectZone);
            await _pumpUi(tester);
            expect(selectZone.hitTestable(), findsOneWidget);
            await tester.tap(selectZone);
            await _pumpUi(tester);

            expect(find.text('1000 pacote(s) selecionado(s)'), findsOneWidget);
            expect(
              store.saves,
              0,
              reason: 'Selecting a compartment must not persist a package move.',
            );

            final targetCompartment = find.byKey(
              ValueKey('load-zone-assignment-$targetZone'),
            );
            await tester.ensureVisible(targetCompartment);
            await _pumpUi(tester);
            expect(targetCompartment.hitTestable(), findsOneWidget);
            final assignmentSaved = store.waitForNextSave();
            await tester.tap(targetCompartment);
            await tester.runAsync(
              () => assignmentSaved.timeout(const Duration(seconds: 30)),
            );
            await _pumpUi(tester);

            expect(state.packages, hasLength(1001));
            expect(
              state.packages.map((package) => package.id).toSet(),
              expectedIds,
            );
            expect(
              state.packages.where(
                (package) => package.status != DeliveryStatus.delivered,
              ),
              everyElement(
                predicate<DeliveryPackage>(
                  (package) => package.physicalZone == targetZone,
                ),
              ),
            );

            final delivered = state.packages.singleWhere(
              (package) => package.status == DeliveryStatus.delivered,
            );
            expect(delivered.physicalZone, sourceZone);
            expect(delivered.completedAt, DateTime.utc(2026, 12, 1, 18));
            expect(store.saves, 1);
            expect(find.text('0 pacote(s) selecionado(s)'), findsOneWidget);
            expect(tester.takeException(), isNull);

            final expectedZonesByPackage = <String, String?>{
              for (final package in state.packages)
                package.id: package.physicalZone,
            };

            // Close the real SQLite connection before restoring the route.
            await tester.pumpWidget(const SizedBox.shrink());
            await _pumpUi(tester);
            state.dispose();
            state = null;
            await tester.runAsync(() => store.close());

            reopenedStore = SqlitePackageStore();
            restoredState = AppState(store: reopenedStore);
            await tester.runAsync(() => restoredState!.init());

            expect(restoredState.startupError, isNull);
            expect(restoredState.vehicleType, vehicle);
            expect(restoredState.activePhysicalZones, contains(targetZone));
            expect(restoredState.routeOptimized, isTrue);
            expect(restoredState.packages, hasLength(1001));
            expect(
              restoredState.packages.map((package) => package.id).toSet(),
              expectedIds,
            );
            expect(
              <String, String?>{
                for (final package in restoredState.packages)
                  package.id: package.physicalZone,
              },
              expectedZonesByPackage,
              reason: 'Every package must recover its exact compartment after SQLite restart.',
            );
            expect(
              restoredState.packages
                  .singleWhere(
                    (package) => package.status == DeliveryStatus.delivered,
                  )
                  .completedAt,
              DateTime.utc(2026, 12, 1, 18),
            );
          } finally {
            restoredState?.dispose();
            if (reopenedStore != null) {
              await tester.runAsync(() => reopenedStore!.close());
            }
            state?.dispose();
            await tester.runAsync(() => store.close());
          }
        }
      } finally {
        await tester.runAsync(() => root.delete(recursive: true));
      }
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
