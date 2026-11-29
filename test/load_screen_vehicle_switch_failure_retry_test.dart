import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:app_rotas_entregas/app_state.dart';
import 'package:app_rotas_entregas/domain/models.dart';
import 'package:app_rotas_entregas/screens/load_screen.dart';
import 'package:app_rotas_entregas/services/package_store.dart';

class _VehicleSwitchFailureStore implements PackageStore {
  _VehicleSwitchFailureStore(this.items);

  List<DeliveryPackage> items;
  bool failNextSave = false;
  int saveCalls = 0;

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
    saveCalls++;
    if (failNextSave) {
      failNextSave = false;
      throw StateError('Falha simulada ao salvar a troca de veículo.');
    }
    items = [...value];
  }
}

DeliveryPackage _assignedPackage(String zone) => DeliveryPackage(
      id: 'vehicle-switch-failure-package',
      scanNumber: 1,
      physicalZone: zone,
      status: DeliveryStatus.pending,
      recipient: 'Ana Souza',
      address: AddressData(
        raw: 'Rua da Troca, 123, São Paulo, SP',
        street: 'Rua da Troca',
        number: '123',
        city: 'São Paulo',
        state: 'SP',
        confidence: 1,
        validation: ValidationStatus.confirmed,
      ),
      scannedAt: DateTime.utc(2026, 11, 29, 10),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'failed vehicle switch keeps the current organizer usable and can be retried for car and motorcycle',
    (tester) async {
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final scenarios = [
        (
          initial: VehicleType.car,
          initialZone: 'Porta-malas',
          initialLabel: 'PORTA-MALAS',
          target: VehicleType.motorcycle,
          targetLabel: '🏍️ Moto',
          targetZone: 'Baú traseiro',
        ),
        (
          initial: VehicleType.motorcycle,
          initialZone: 'Baú traseiro',
          initialLabel: 'BAÚ TRASEIRO',
          target: VehicleType.car,
          targetLabel: '🚗 Carro',
          targetZone: 'Porta-malas',
        ),
      ];

      for (final scenario in scenarios) {
        SharedPreferences.setMockInitialValues({
          'load_vehicle_type': scenario.initial.name,
        });
        final original = _assignedPackage(scenario.initialZone);
        final store = _VehicleSwitchFailureStore([original]);
        final state = AppState(store: store);
        await state.init();

        try {
          await tester.pumpWidget(
            MaterialApp(home: LoadScreen(state: state)),
          );
          await tester.pumpAndSettle();

          expect(state.vehicleType, scenario.initial);
          expect(find.text(scenario.initialLabel), findsOneWidget);

          // Force the package-store write in setVehicleType to fail after the
          // target vehicle preference has been written. AppState must roll
          // back both the preference and the package position.
          store.failNextSave = true;
          await tester.tap(find.byTooltip('Veículo'));
          await tester.pumpAndSettle();
          await tester.tap(find.text(scenario.targetLabel));
          await tester.pumpAndSettle();

          expect(state.vehicleType, scenario.initial);
          expect(
            state.activePhysicalZones,
            scenario.initial == VehicleType.car
                ? AppState.carPhysicalZones
                : AppState.motorcyclePhysicalZones,
          );
          expect(state.packages.single.physicalZone, scenario.initialZone);
          expect(store.items.single.physicalZone, scenario.initialZone);
          expect(find.text(scenario.initialLabel), findsOneWidget);
          expect(
            find.textContaining('Não foi possível trocar o veículo'),
            findsOneWidget,
          );

          // The failed attempt must not leave the screen locked. A second
          // attempt should persist the target vehicle and clear the old
          // physical position exactly once.
          await tester.tap(find.byTooltip('Veículo'));
          await tester.pumpAndSettle();
          await tester.tap(find.text(scenario.targetLabel));
          await tester.pumpAndSettle();

          expect(state.vehicleType, scenario.target);
          expect(
            state.activePhysicalZones,
            scenario.target == VehicleType.car
                ? AppState.carPhysicalZones
                : AppState.motorcyclePhysicalZones,
          );
          expect(state.packages.single.physicalZone, isNull);
          expect(store.items.single.physicalZone, isNull);
          expect(store.saveCalls, 2);
          expect(tester.takeException(), isNull);
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pumpAndSettle();
          state.dispose();
        }
      }
    },
  );
}
