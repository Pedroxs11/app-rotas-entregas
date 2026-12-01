import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:app_rotas_entregas/app_state.dart';
import 'package:app_rotas_entregas/domain/models.dart';
import 'package:app_rotas_entregas/screens/load_screen.dart';
import 'package:app_rotas_entregas/services/package_store.dart';

class _ThousandPackageStore implements PackageStore {
  _ThousandPackageStore(this.items);

  List<DeliveryPackage> items;
  int saves = 0;

  @override
  Future<void> clear() async {
    items = [];
  }

  @override
  Future<List<DeliveryPackage>> load() async => [...items];

  @override
  Future<bool> loadRouteOptimized() async => true;

  @override
  Future<void> save(
    List<DeliveryPackage> value, {
    bool? routeOptimized,
  }) async {
    items = [...value];
    saves++;
  }
}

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

  testWidgets(
    'select all and assign 1000 packages without losing identity or load state for car and motorcycle',
    (tester) async {
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      for (final vehicle in VehicleType.values) {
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
        final store = _ThousandPackageStore(originalPackages);
        final state = AppState(store: store);
        await state.init();

        expect(state.packages, hasLength(1000));
        expect(state.packages.map((package) => package.id).toSet(),
            expectedPackageIds);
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
          store.saves,
          0,
          reason: 'Selecting the full list must not persist a load mutation.',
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
              'Bulk assignment must preserve the exact original package IDs.',
        );
        expect(
          state.packages.every(
            (package) => package.physicalZone == targetZone,
          ),
          isTrue,
          reason:
              'Every package must be assigned to the selected $vehicle compartment.',
        );
        expect(store.items, hasLength(1000));
        expect(
          store.items.map((package) => package.id).toSet(),
          expectedPackageIds,
          reason: 'The persisted load must retain every original package ID.',
        );
        expect(
          store.items.every((package) => package.physicalZone == targetZone),
          isTrue,
        );
        expect(
          store.saves,
          1,
          reason: 'The full assignment must be committed in one save.',
        );
        expect(state.routeOptimized, isTrue);
        expect(find.text('0 pacote(s) selecionado(s)'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Rehydrate from the persisted store to verify that the assignment is
        // not only visible in the current widget state but survives a restart.
        final restoredState = AppState(store: store);
        await restoredState.init();
        expect(restoredState.startupError, isNull);
        expect(restoredState.vehicleType, vehicle);
        expect(restoredState.activePhysicalZones, contains(targetZone));
        expect(restoredState.routeOptimized, isTrue);
        expect(restoredState.packages, hasLength(1000));
        expect(
          restoredState.packages.map((package) => package.id).toSet(),
          expectedPackageIds,
          reason: 'A restart must not lose or replace any package.',
        );
        expect(
          restoredState.packages.every(
            (package) => package.physicalZone == targetZone,
          ),
          isTrue,
          reason: 'A restart must restore every package compartment.',
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        state.dispose();
        restoredState.dispose();
      }
    },
  );
}
