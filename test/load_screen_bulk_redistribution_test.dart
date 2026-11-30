import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:app_rotas_entregas/app_state.dart';
import 'package:app_rotas_entregas/domain/models.dart';
import 'package:app_rotas_entregas/screens/load_screen.dart';
import 'package:app_rotas_entregas/services/package_store.dart';

class _RedistributionStore implements PackageStore {
  _RedistributionStore(this.items);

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

DeliveryPackage _package(
  int number, {
  String? zone,
  DeliveryStatus status = DeliveryStatus.pending,
}) =>
    DeliveryPackage(
      id: 'redistribution-$number',
      scanNumber: number,
      physicalZone: zone,
      status: status,
      address: AddressData(
        raw: 'Rua Teste, $number',
        street: 'Rua Teste',
        number: '$number',
        city: 'São Paulo',
        state: 'SP',
        confidence: 1,
        validation: ValidationStatus.confirmed,
      ),
      scannedAt: DateTime.utc(2026, 11, 26, 10, number),
    );

Future<void> _selectAssignedChip(
  WidgetTester tester,
  String label,
) async {
  final chip = find.widgetWithText(InputChip, label);
  expect(chip, findsOneWidget);
  // Assigned chips live inside the vehicle diagram, below the fixed
  // summary card. Scroll the organizer until the chip is fully visible before
  // tapping; this avoids false misses when CI uses a shorter viewport.
  await Scrollable.ensureVisible(
    tester.element(chip),
    alignment: 0.5,
    duration: Duration.zero,
  );
  await tester.pumpAndSettle();
  expect(chip.hitTestable(), findsOneWidget);
  await tester.tap(chip);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'selected packages can be redistributed and removed without moving other packages for car and motorcycle',
    (tester) async {
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      for (final vehicle in VehicleType.values) {
        final isMotorcycle = vehicle == VehicleType.motorcycle;
        final firstZone = isMotorcycle
            ? 'Baú traseiro'
            : 'Frente esquerda';
        final secondZone = isMotorcycle
            ? 'Bolsa lateral esquerda'
            : 'Frente direita';
        final targetZone = isMotorcycle
            ? 'Bolsa lateral direita'
            : 'Porta-malas';
        final targetLabel = isMotorcycle ? 'BOLSA DIREITA' : 'PORTA-MALAS';

        SharedPreferences.setMockInitialValues({
          'load_vehicle_type': vehicle.name,
        });

        final store = _RedistributionStore([
          _package(1, zone: firstZone),
          _package(2, zone: secondZone),
          _package(3, zone: firstZone),
          _package(4, zone: secondZone),
          _package(5),
          _package(
            6,
            zone: firstZone,
            status: DeliveryStatus.delivered,
          ),
        ]);
        final state = AppState(store: store);
        await state.init();

        await tester.pumpWidget(
          MaterialApp(home: LoadScreen(state: state)),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('Selecionar vários'));
        await tester.pumpAndSettle();

        // Select packages from two different compartments, then move both
        // through the same compartment tap used by the driver.
        await _selectAssignedChip(tester, 'P01');
        expect(store.saves, 0,
            reason: 'Selecting a chip must not assign its parent compartment.');
        await _selectAssignedChip(tester, 'P04');
        expect(find.text('2 pacote(s) selecionado(s)'), findsOneWidget);
        expect(store.saves, 0,
            reason: 'Selecting packages from different compartments must not move them.');
        expect(state.packages[0].physicalZone, firstZone);
        expect(state.packages[3].physicalZone, secondZone);

        final targetCompartment = find.text(targetLabel);
        await Scrollable.ensureVisible(
          tester.element(targetCompartment),
          alignment: 0.5,
          duration: Duration.zero,
        );
        await tester.pumpAndSettle();
        expect(targetCompartment.hitTestable(), findsOneWidget);
        await tester.tap(targetCompartment);
        await tester.pumpAndSettle();

        expect(state.packages[0].physicalZone, targetZone);
        expect(state.packages[1].physicalZone, secondZone);
        expect(state.packages[2].physicalZone, firstZone);
        expect(state.packages[3].physicalZone, targetZone);
        expect(state.packages[4].physicalZone, isNull);
        expect(state.packages[5].physicalZone, firstZone);
        expect(
          find.text('4 de 5 pacotes posicionados'),
          findsOneWidget,
          reason: 'The summary must count only active packages after redistribution.',
        );
        expect(store.items.map((package) => package.physicalZone).toList(), [
          targetZone,
          secondZone,
          firstZone,
          targetZone,
          null,
          firstZone,
        ]);
        expect(find.text('0 pacote(s) selecionado(s)'), findsOneWidget);

        // Remove one reassigned package from its compartment. This must clear
        // only its physical position, not delete it or affect the other load.
        await _selectAssignedChip(tester, 'P01');
        final removeButton = find.text('RETIRAR PACOTE SELECIONADO');
        await Scrollable.ensureVisible(
          tester.element(removeButton),
          alignment: 0.5,
          duration: Duration.zero,
        );
        await tester.pumpAndSettle();
        expect(removeButton.hitTestable(), findsOneWidget);
        await tester.tap(removeButton);
        await tester.pumpAndSettle();

        expect(state.packages, hasLength(6));
        expect(state.packages[0].physicalZone, isNull);
        expect(state.packages[1].physicalZone, secondZone);
        expect(state.packages[2].physicalZone, firstZone);
        expect(state.packages[3].physicalZone, targetZone);
        expect(state.packages[4].physicalZone, isNull);
        expect(state.packages[5].status, DeliveryStatus.delivered);
        expect(state.packages[5].physicalZone, firstZone);
        expect(
          find.text('3 de 5 pacotes posicionados'),
          findsOneWidget,
          reason: 'Removing one active package must update the summary without counting delivered history.',
        );
        expect(store.items, hasLength(6));
        expect(find.text('0 pacote(s) selecionado(s)'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        state.dispose();

        // A new AppState simulates closing and reopening the app. All active
        // positions, the removed package, and delivered history must survive.
        final resumed = AppState(store: store);
        await resumed.init();

        expect(resumed.startupError, isNull);
        expect(resumed.vehicleType, vehicle);
        expect(resumed.packages, hasLength(6));
        expect(resumed.packages[0].physicalZone, isNull);
        expect(resumed.packages[1].physicalZone, secondZone);
        expect(resumed.packages[2].physicalZone, firstZone);
        expect(resumed.packages[3].physicalZone, targetZone);
        expect(resumed.packages[4].physicalZone, isNull);
        expect(resumed.packages[5].status, DeliveryStatus.delivered);
        expect(resumed.packages[5].physicalZone, firstZone);
        expect(store.saves, 2);

        resumed.dispose();
      }
    },
  );

  testWidgets(
    'removing assigned packages preserves selected unassigned packages for car and motorcycle',
    (tester) async {
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      for (final vehicle in VehicleType.values) {
        final isMotorcycle = vehicle == VehicleType.motorcycle;
        final firstZone = isMotorcycle ? 'Baú traseiro' : 'Frente esquerda';
        final secondZone = isMotorcycle
            ? 'Bolsa lateral esquerda'
            : 'Frente direita';

        SharedPreferences.setMockInitialValues({
          'load_vehicle_type': vehicle.name,
        });
        final store = _RedistributionStore([
          _package(1, zone: firstZone),
          _package(2),
          _package(3, zone: secondZone),
        ]);
        final state = AppState(store: store);
        await state.init();

        await tester.pumpWidget(
          MaterialApp(home: LoadScreen(state: state)),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('Selecionar vários'));
        await tester.pumpAndSettle();

        await _selectAssignedChip(tester, 'P01');

        final unassignedPackage = find.text('Pacote 02');
        final packageListScrollable = find.descendant(
          of: find.byType(CustomScrollView),
          matching: find.byType(Scrollable),
        ).first;
        await tester.scrollUntilVisible(
          unassignedPackage,
          80,
          scrollable: packageListScrollable,
        );
        await tester.pumpAndSettle();
        expect(unassignedPackage.hitTestable(), findsOneWidget);
        await tester.tap(unassignedPackage);
        await tester.pumpAndSettle();

        expect(find.text('2 pacote(s) selecionado(s)'), findsOneWidget);
        expect(store.saves, 0);

        final removeButton = find.text('RETIRAR PACOTE SELECIONADO');
        await Scrollable.ensureVisible(
          tester.element(removeButton),
          alignment: 0.5,
          duration: Duration.zero,
        );
        await tester.pumpAndSettle();
        expect(removeButton.hitTestable(), findsOneWidget);
        await tester.tap(removeButton);
        await tester.pumpAndSettle();

        // Only the assigned selection is removed from its compartment.
        // The unassigned package remains in the route and stays selected.
        expect(state.packages, hasLength(3));
        expect(state.packages[0].physicalZone, isNull);
        expect(state.packages[1].physicalZone, isNull);
        expect(state.packages[2].physicalZone, secondZone);
        expect(store.items, hasLength(3));
        expect(store.items[0].physicalZone, isNull);
        expect(store.items[1].physicalZone, isNull);
        expect(store.items[2].physicalZone, secondZone);
        expect(find.text('1 pacote(s) selecionado(s)'), findsOneWidget);
        expect(store.saves, 1);
        expect(tester.takeException(), isNull);

        // The unassigned package intentionally remains selected after the
        // assigned package is removed. The driver can immediately place that
        // remaining selection in another compartment without reselecting it.
        final targetZone = isMotorcycle
            ? 'Bolsa lateral direita'
            : 'Porta-malas';
        final targetLabel = isMotorcycle ? 'BOLSA DIREITA' : 'PORTA-MALAS';
        final targetCompartment = find.text(targetLabel);
        await Scrollable.ensureVisible(
          tester.element(targetCompartment),
          alignment: 0.5,
          duration: Duration.zero,
        );
        await tester.pumpAndSettle();
        expect(targetCompartment.hitTestable(), findsOneWidget);
        await tester.tap(targetCompartment);
        await tester.pumpAndSettle();

        expect(state.packages[0].physicalZone, isNull);
        expect(state.packages[1].physicalZone, targetZone);
        expect(state.packages[2].physicalZone, secondZone);
        expect(find.text('0 pacote(s) selecionado(s)'), findsOneWidget);
        expect(store.items[1].physicalZone, targetZone);
        expect(store.saves, 2);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        state.dispose();

        // Reopening the organizer must preserve the cleared package, the
        // newly assigned package, and the untouched compartment.
        final resumed = AppState(store: store);
        await resumed.init();

        expect(resumed.startupError, isNull);
        expect(resumed.vehicleType, vehicle);
        expect(resumed.packages, hasLength(3));
        expect(resumed.packages[0].physicalZone, isNull);
        expect(resumed.packages[1].physicalZone, targetZone);
        expect(resumed.packages[2].physicalZone, secondZone);
        expect(store.saves, 2);

        resumed.dispose();
      }
    },
  );

  testWidgets(
    'bulk redistribution preserves a 1000-package load for car and motorcycle',
    (tester) async {
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      for (final vehicle in VehicleType.values) {
        final isMotorcycle = vehicle == VehicleType.motorcycle;
        final firstZone = isMotorcycle
            ? 'Baú traseiro'
            : 'Frente esquerda';
        final secondZone = isMotorcycle
            ? 'Bolsa lateral esquerda'
            : 'Frente direita';
        final targetZone = isMotorcycle
            ? 'Bolsa lateral direita'
            : 'Porta-malas';
        final targetLabel = isMotorcycle ? 'BOLSA DIREITA' : 'PORTA-MALAS';

        SharedPreferences.setMockInitialValues({
          'load_vehicle_type': vehicle.name,
        });

        final store = _RedistributionStore(
          List.generate(1000, (index) {
            final number = index + 1;
            String? zone;
            if (number == 1 || number == 3 || number == 1000) {
              zone = firstZone;
            } else if (number == 2 || number == 4) {
              zone = secondZone;
            }
            return _package(
              number,
              zone: zone,
              status: number == 1000
                  ? DeliveryStatus.delivered
                  : DeliveryStatus.pending,
            );
          }),
        );
        final state = AppState(store: store);
        await state.init();

        expect(state.packages, hasLength(1000));
        await tester.pumpWidget(
          MaterialApp(home: LoadScreen(state: state)),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('Selecionar vários'));
        await tester.pumpAndSettle();

        // Move one package from each of two compartments. The remaining 996
        // active packages and the delivered history entry must not be touched.
        await _selectAssignedChip(tester, 'P01');
        await _selectAssignedChip(tester, 'P04');
        expect(find.text('2 pacote(s) selecionado(s)'), findsOneWidget);
        expect(store.saves, 0);

        final targetCompartment = find.text(targetLabel);
        await Scrollable.ensureVisible(
          tester.element(targetCompartment),
          alignment: 0.5,
          duration: Duration.zero,
        );
        await tester.pumpAndSettle();
        expect(targetCompartment.hitTestable(), findsOneWidget);
        await tester.tap(targetCompartment);
        await tester.pumpAndSettle();

        expect(state.packages, hasLength(1000));
        expect(
          state.packages.take(4).map((package) => package.physicalZone).toList(),
          [targetZone, secondZone, firstZone, targetZone],
        );
        expect(
          state.packages.skip(4).take(995).every(
                (package) => package.physicalZone == null,
              ),
          isTrue,
          reason: 'Redistribution must not move any of the other 995 active packages.',
        );
        expect(state.packages.last.status, DeliveryStatus.delivered);
        expect(state.packages.last.physicalZone, firstZone);
        expect(store.items, hasLength(1000));
        expect(
          store.items.map((package) => package.physicalZone).toList(),
          state.packages.map((package) => package.physicalZone).toList(),
        );
        expect(store.saves, 1);
        expect(
          find.text('4 de 999 pacotes posicionados'),
          findsOneWidget,
          reason: 'The 1,000-package summary must exclude delivered history from active load counts.',
        );
        expect(find.text('0 pacote(s) selecionado(s)'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        state.dispose();

        // Closing and reopening must preserve the complete 1000-package load.
        final resumed = AppState(store: store);
        await resumed.init();
        expect(resumed.startupError, isNull);
        expect(resumed.vehicleType, vehicle);
        expect(resumed.packages, hasLength(1000));
        expect(
          resumed.packages.take(4).map((package) => package.physicalZone).toList(),
          [targetZone, secondZone, firstZone, targetZone],
        );
        expect(resumed.packages.last.status, DeliveryStatus.delivered);
        expect(resumed.packages.last.physicalZone, firstZone);
        resumed.dispose();
      }
    },
  );
}
