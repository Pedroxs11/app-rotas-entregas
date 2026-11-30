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

DeliveryPackage _unassignedPackage(int number) => DeliveryPackage(
      id: 'vehicle-switch-selection-$number',
      scanNumber: number,
      physicalZone: null,
      status: DeliveryStatus.pending,
      recipient: 'Destinatário $number',
      address: AddressData(
        raw: 'Rua da Seleção, $number, São Paulo, SP',
        street: 'Rua da Seleção',
        number: '$number',
        city: 'São Paulo',
        state: 'SP',
        confidence: 1,
        validation: ValidationStatus.confirmed,
      ),
      scannedAt: DateTime.utc(2026, 11, 30, 10, number),
    );


Future<void> _ensureLoadPackageVisible(
  WidgetTester tester,
  Finder finder,
) async {
  final scrollable = find.descendant(
    of: find.byType(CustomScrollView),
    matching: find.byType(Scrollable),
  ).first;
  final position = tester.state<ScrollableState>(scrollable).position;
  final viewportFinder = find.byType(CustomScrollView);
  const tolerance = 1.0;

  for (var attempt = 0; attempt < 120; attempt++) {
    if (finder.evaluate().isNotEmpty) {
      final target = tester.getRect(finder.first);
      final viewport = tester.getRect(viewportFinder);
      if (target.top >= viewport.top - tolerance &&
          target.bottom <= viewport.bottom + tolerance) {
        return;
      }
      final delta = target.top < viewport.top
          ? target.top - viewport.top
          : target.bottom - viewport.bottom;
      final next = (position.pixels + delta)
          .clamp(position.minScrollExtent, position.maxScrollExtent)
          .toDouble();
      if ((next - position.pixels).abs() < 0.5) break;
      position.jumpTo(next);
    } else {
      // SliverList children outside the viewport are not mounted yet, so
      // scroll in bounded steps until the package row is built.
      final next = (position.pixels + 120)
          .clamp(position.minScrollExtent, position.maxScrollExtent)
          .toDouble();
      if ((next - position.pixels).abs() < 0.5) break;
      position.jumpTo(next);
    }
    await tester.pump(const Duration(milliseconds: 16));
  }

  expect(finder, findsOneWidget);
  final target = tester.getRect(finder.first);
  final viewport = tester.getRect(viewportFinder);
  expect(target.top, greaterThanOrEqualTo(viewport.top - tolerance));
  expect(target.bottom, lessThanOrEqualTo(viewport.bottom + tolerance));
}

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

  testWidgets(
    'failed vehicle switch restores multi-selection so the driver can continue organizing the load',
    (tester) async {
      tester.view.physicalSize = const Size(400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final scenarios = [
        (
          initial: VehicleType.car,
          initialZone: 'Porta-malas',
          assignmentZone: 'Frente esquerda',
          target: VehicleType.motorcycle,
          targetLabel: '🏍️ Moto',
        ),
        (
          initial: VehicleType.motorcycle,
          initialZone: 'Baú traseiro',
          assignmentZone: 'Bolsa lateral esquerda',
          target: VehicleType.car,
          targetLabel: '🚗 Carro',
        ),
      ];

      for (final scenario in scenarios) {
        SharedPreferences.setMockInitialValues({
          'load_vehicle_type': scenario.initial.name,
        });
        final store = _VehicleSwitchFailureStore([
          _assignedPackage(scenario.initialZone),
          _unassignedPackage(2),
          _unassignedPackage(3),
        ]);
        final state = AppState(store: store);
        await state.init();

        try {
          await tester.pumpWidget(
            MaterialApp(home: LoadScreen(state: state)),
          );
          await tester.pumpAndSettle();

          await tester.tap(find.byTooltip('Selecionar vários'));
          await tester.pumpAndSettle();

          final firstPackage = find.byKey(
            const ValueKey('load-unassigned-package-vehicle-switch-selection-2'),
          );
          final secondPackage = find.byKey(
            const ValueKey('load-unassigned-package-vehicle-switch-selection-3'),
          );

          Future<void> reveal(Finder finder) async {
            final viewport = find.byType(CustomScrollView);
            var attempts = 0;
            while (finder.evaluate().isEmpty && attempts < 12) {
              await tester.drag(viewport, const Offset(0, -300));
              await tester.pumpAndSettle();
              attempts++;
            }
            expect(finder, findsOneWidget);
            await tester.ensureVisible(finder);
            await tester.pumpAndSettle();
          }

          await reveal(firstPackage);
          await tester.tap(firstPackage);
          await tester.pump();
          await reveal(secondPackage);
          await tester.tap(secondPackage);
          await tester.pump();

          expect(
            tester.widget<Semantics>(firstPackage).properties.selected,
            isTrue,
          );
          expect(
            tester.widget<Semantics>(secondPackage).properties.selected,
            isTrue,
          );

          // The assigned package forces a SQLite/store write during the
          // vehicle switch. Fail it after the multi-selection is cleared by
          // the UI so the catch path must restore both selected package IDs.
          store.failNextSave = true;
          await tester.tap(find.byTooltip('Veículo'));
          await tester.pumpAndSettle();
          await tester.tap(find.text(scenario.targetLabel));
          await tester.pumpAndSettle();

          expect(state.vehicleType, scenario.initial);
          expect(state.packages, hasLength(3));
          expect(
            tester.widget<Semantics>(firstPackage).properties.selected,
            isTrue,
            reason: 'The first selected package must be restored after rollback.',
          );
          expect(
            tester.widget<Semantics>(secondPackage).properties.selected,
            isTrue,
            reason: 'The second selected package must be restored after rollback.',
          );

          final assignmentZone = find.byKey(
            ValueKey('load-zone-assignment-${scenario.assignmentZone}'),
          );
          await tester.ensureVisible(assignmentZone);
          await tester.pumpAndSettle();
          await tester.tap(assignmentZone);
          await tester.pumpAndSettle();

          expect(
            state.packages
                .where((package) => package.id.startsWith('vehicle-switch-selection-'))
                .map((package) => package.physicalZone)
                .toList(),
            [scenario.assignmentZone, scenario.assignmentZone],
            reason: 'Both restored selections should be assigned without selecting them again.',
          );
          expect(store.saveCalls, 2);

          // A fresh retry must now succeed and clear the old vehicle positions.
          await tester.tap(find.byTooltip('Veículo'));
          await tester.pumpAndSettle();
          await tester.tap(find.text(scenario.targetLabel));
          await tester.pumpAndSettle();

          expect(state.vehicleType, scenario.target);
          expect(
            state.packages
                .where((package) => package.id.startsWith('vehicle-switch-selection-'))
                .every((package) => package.physicalZone == null),
            isTrue,
          );
          expect(store.saveCalls, 3);
          expect(tester.takeException(), isNull);
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pumpAndSettle();
          state.dispose();
        }
      }
    },
  );

  testWidgets(
    'failed vehicle switch restores single selection so the driver can continue organizing the load',
    (tester) async {
      tester.view.physicalSize = const Size(400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final scenarios = [
        (
          initial: VehicleType.car,
          initialZone: 'Porta-malas',
          assignmentZone: 'Frente esquerda',
          target: VehicleType.motorcycle,
          targetLabel: '🏍️ Moto',
        ),
        (
          initial: VehicleType.motorcycle,
          initialZone: 'Baú traseiro',
          assignmentZone: 'Bolsa lateral esquerda',
          target: VehicleType.car,
          targetLabel: '🚗 Carro',
        ),
      ];

      for (final scenario in scenarios) {
        SharedPreferences.setMockInitialValues({
          'load_vehicle_type': scenario.initial.name,
        });
        final store = _VehicleSwitchFailureStore([
          _assignedPackage(scenario.initialZone),
          _unassignedPackage(2),
        ]);
        final state = AppState(store: store);
        await state.init();

        try {
          await tester.pumpWidget(
            MaterialApp(home: LoadScreen(state: state)),
          );
          await tester.pumpAndSettle();

          // Keep a search filter active while selecting the package. A failed
          // vehicle switch must restore the selection without discarding the
          // driver's current search context.
          final searchField = find.byType(TextField).first;
          await tester.enterText(searchField, 'P02');
          await tester.pumpAndSettle();

          final selectedPackage = find.byKey(
            const ValueKey(
              'load-unassigned-package-vehicle-switch-selection-2',
            ),
          );
          await _ensureLoadPackageVisible(tester, selectedPackage);
          await tester.pumpAndSettle();
          await tester.tap(selectedPackage);
          await tester.pump();

          expect(
            tester.widget<Semantics>(selectedPackage).properties.selected,
            isTrue,
            reason: 'The package must be selected before attempting the vehicle switch.',
          );

          store.failNextSave = true;
          await tester.tap(find.byTooltip('Veículo'));
          await tester.pumpAndSettle();
          await tester.tap(find.text(scenario.targetLabel));
          await tester.pumpAndSettle();

          expect(state.vehicleType, scenario.initial);
          expect(
            tester.widget<TextField>(searchField).controller!.text,
            'P02',
            reason: 'A failed vehicle switch must preserve the active search.',
          );

          // The list is lazy: opening and closing the vehicle menu may leave
          // the selected row outside the mounted sliver children. Bring it
          // back into the viewport before inspecting its semantics.
          await _ensureLoadPackageVisible(tester, selectedPackage);
          await tester.pumpAndSettle();
          expect(
            tester.widget<Semantics>(selectedPackage).properties.selected,
            isTrue,
            reason: 'The single selected package must be restored after rollback.',
          );

          final assignmentZone = find.byKey(
            ValueKey('load-zone-assignment-${scenario.assignmentZone}'),
          );
          await tester.ensureVisible(assignmentZone);
          await tester.pumpAndSettle();
          await tester.tap(assignmentZone);
          await tester.pumpAndSettle();

          expect(
            state.packages
                .singleWhere((package) =>
                    package.id == 'vehicle-switch-selection-2')
                .physicalZone,
            scenario.assignmentZone,
          );
          expect(store.saveCalls, 2);

          // After the driver assigns the restored package, switching vehicles
          // must still clear its old physical position and persist normally.
          await tester.tap(find.byTooltip('Veículo'));
          await tester.pumpAndSettle();
          await tester.tap(find.text(scenario.targetLabel));
          await tester.pumpAndSettle();

          expect(state.vehicleType, scenario.target);
          expect(
            state.packages
                .singleWhere((package) =>
                    package.id == 'vehicle-switch-selection-2')
                .physicalZone,
            isNull,
          );
          expect(store.saveCalls, 3);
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
