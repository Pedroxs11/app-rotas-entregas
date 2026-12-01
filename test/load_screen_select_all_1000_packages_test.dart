import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:app_rotas_entregas/app_state.dart';
import 'package:app_rotas_entregas/domain/models.dart';
import 'package:app_rotas_entregas/screens/load_screen.dart';
import 'package:app_rotas_entregas/services/sqlite_package_store.dart';

DeliveryPackage _package(int number) => DeliveryPackage(
      id: 'select-all-1000-$number',
      scanNumber: number,
      trackingCode: 'TRACK-$number',
      recipient: 'Destinatário $number',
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
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  testWidgets(
    'select all and assign 1000 packages through the organizer and SQLite for car and motorcycle',
    (tester) async {
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final root = await Directory.systemTemp.createTemp(
        'rotas-select-all-1000-sqlite-',
      );

      try {
        for (final vehicle in VehicleType.values) {
          final vehicleDirectory = Directory(
            p.join(root.path, vehicle.name),
          );
          await vehicleDirectory.create(recursive: true);
          await databaseFactory.setDatabasesPath(vehicleDirectory.path);

          SharedPreferences.setMockInitialValues({
            'load_vehicle_type': vehicle.name,
          });

          final targetZone = vehicle == VehicleType.car
              ? 'Porta-malas'
              : 'Baú traseiro';
          final targetLabel = vehicle == VehicleType.car
              ? 'PORTA-MALAS'
              : 'BAÚ TRASEIRO';
          final originalPackages = List.generate(
            1000,
            (index) => _package(index + 1),
          );
          final expectedPackageIds =
              originalPackages.map((package) => package.id).toSet();

          SqlitePackageStore? store;
          SqlitePackageStore? reopenedStore;
          AppState? state;
          AppState? restoredState;

          try {
            store = SqlitePackageStore();
            await store.save(originalPackages, routeOptimized: true);

            state = AppState(store: store);
            await state.init();

            expect(state.startupError, isNull);
            expect(state.packages, hasLength(1000));
            expect(
              state.packages.map((package) => package.id).toSet(),
              expectedPackageIds,
            );
            expect(state.routeOptimized, isTrue);
            expect(state.vehicleType, vehicle);

            await tester.pumpWidget(
              MaterialApp(home: LoadScreen(state: state)),
            );
            await tester.pumpAndSettle();

            await tester.tap(find.byTooltip('Selecionar vários'));
            await tester.pumpAndSettle();

            final selectAll = find.text('Selecionar lista');
            await tester.ensureVisible(selectAll);
            await tester.pumpAndSettle();
            await tester.tap(selectAll);
            await tester.pumpAndSettle();

            expect(find.text('1000 pacote(s) selecionado(s)'), findsOneWidget);
            expect(
              await store.load(),
              hasLength(1000),
              reason: 'Selecting packages must not persist a load mutation.',
            );

            final compartment = find.text(targetLabel);
            await tester.ensureVisible(compartment);
            await tester.pumpAndSettle();
            expect(compartment.hitTestable(), findsOneWidget);
            await tester.tap(compartment);
            await tester.pumpAndSettle();

            expect(state.packages, hasLength(1000));
            expect(
              state.packages.map((package) => package.id).toSet(),
              expectedPackageIds,
              reason:
                  'Bulk assignment must preserve every original package ID.',
            );
            expect(
              state.packages.every(
                (package) => package.physicalZone == targetZone,
              ),
              isTrue,
              reason:
                  'Every package must be assigned to the selected $vehicle compartment.',
            );
            expect(
              (await store.load()).map((package) => package.id).toSet(),
              expectedPackageIds,
              reason: 'SQLite must persist the exact original package set.',
            );
            expect(
              (await store.load()).every(
                (package) => package.physicalZone == targetZone,
              ),
              isTrue,
              reason: 'SQLite must persist the complete compartment assignment.',
            );
            expect(await store.loadRouteOptimized(), isTrue);
            expect(state.routeOptimized, isTrue);
            expect(find.text('0 pacote(s) selecionado(s)'), findsOneWidget);
            expect(tester.takeException(), isNull);

            // Dispose the widget and state, close the real database connection,
            // then open a fresh store to exercise a process-style restart.
            await tester.pumpWidget(const SizedBox.shrink());
            await tester.pumpAndSettle();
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
            expect(restoredState.packages, hasLength(1000));
            expect(
              restoredState.packages.map((package) => package.id).toSet(),
              expectedPackageIds,
              reason: 'A real SQLite restart must not lose or replace packages.',
            );
            expect(
              restoredState.packages.every(
                (package) => package.physicalZone == targetZone,
              ),
              isTrue,
              reason:
                  'A real SQLite restart must restore every package compartment.',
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
  );
}
