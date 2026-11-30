import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:app_rotas_entregas/app_state.dart';
import 'package:app_rotas_entregas/domain/models.dart';
import 'package:app_rotas_entregas/screens/load_screen.dart';
import 'package:app_rotas_entregas/services/package_store.dart';

class _PendingAssignmentStore implements PackageStore {
  _PendingAssignmentStore(this.items);

  List<DeliveryPackage> items;
  Completer<void>? saveGate;
  int saveAttempts = 0;
  int successfulSaves = 0;
  bool failNextSave = false;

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
    saveAttempts++;
    final gate = saveGate;
    saveGate = null;
    if (gate != null) await gate.future;
    if (failNextSave) {
      failNextSave = false;
      throw StateError('Falha simulada ao salvar atribuição.');
    }
    items = [...value];
    successfulSaves++;
  }
}

Future<void> _scrollToBuiltPackage(
  WidgetTester tester,
  Finder packageRow,
) async {
  final viewport = find.byType(CustomScrollView);
  var attempts = 0;

  // The unassigned packages live in a lazy SliverList. Build the row by
  // scrolling the organizer viewport before asking ensureVisible to position it.
  while (packageRow.evaluate().isEmpty && attempts < 20) {
    await tester.drag(viewport, const Offset(0, -320));
    await tester.pumpAndSettle();
    attempts++;
  }

  expect(
    packageRow,
    findsOneWidget,
    reason: 'The package row should be built after scrolling the organizer list.',
  );
  await tester.ensureVisible(packageRow);
  await tester.pumpAndSettle();
}

DeliveryPackage _package(VehicleType vehicle) => DeliveryPackage(
      id: 'pending-assignment-${vehicle.name}',
      scanNumber: 1,
      status: DeliveryStatus.pending,
      address: AddressData(
        raw: 'Rua da Persistência, 123, São Paulo, SP',
        street: 'Rua da Persistência',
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
    'vehicle and compartment controls stay locked during package assignment for car and motorcycle',
    (tester) async {
      tester.view.physicalSize = const Size(400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final scenarios = [
        (
          initial: VehicleType.car,
          zone: 'Frente esquerda',
          target: VehicleType.motorcycle,
          targetLabel: '🏍️ Moto',
        ),
        (
          initial: VehicleType.motorcycle,
          zone: 'Baú traseiro',
          target: VehicleType.car,
          targetLabel: '🚗 Carro',
        ),
      ];

      for (final scenario in scenarios) {
        SharedPreferences.setMockInitialValues({
          'load_vehicle_type': scenario.initial.name,
        });
        final store = _PendingAssignmentStore([_package(scenario.initial)]);
        final saveGate = Completer<void>();
        store.saveGate = saveGate;
        final state = AppState(store: store);
        await state.init();

        try {
          await tester.pumpWidget(
            MaterialApp(home: LoadScreen(state: state)),
          );
          await tester.pumpAndSettle();

          final packageId = 'pending-assignment-${scenario.initial.name}';
          final packageRow = find.byKey(
            ValueKey('load-unassigned-package-$packageId'),
          );
          await _scrollToBuiltPackage(tester, packageRow);
          await tester.tap(packageRow);
          await tester.pump();

          final compartment = find.byKey(
            ValueKey('load-zone-assignment-${scenario.zone}'),
          );
          // The compartment diagram belongs to the first non-lazy sliver, so
          // ensureVisible can return to it after the package row is selected.
          await tester.ensureVisible(compartment);
          await tester.pumpAndSettle();
          await tester.tap(compartment);
          await tester.pump();

          expect(store.saveAttempts, 1);
          // AppState applies the assignment optimistically in memory while
          // the store write is pending, but the durable store must remain
          // unchanged until the gated save completes.
          expect(state.packages.single.physicalZone, scenario.zone);
          expect(store.items.single.physicalZone, isNull);

          // byTooltip finds the RawTooltip wrapper, not the control
          // itself. Use widget predicates so the enabled/onPressed state is
          // read from the actual controls.
          final vehicleMenu = find.byWidgetPredicate(
            (widget) =>
                widget is PopupMenuButton<VehicleType> &&
                widget.tooltip == 'Veículo',
          );
          final configureButton = find.byWidgetPredicate(
            (widget) =>
                widget is IconButton &&
                widget.tooltip == 'Configurar compartimentos',
          );
          expect(
            tester.widget<PopupMenuButton<VehicleType>>(vehicleMenu).enabled,
            isFalse,
            reason: 'Vehicle switching must wait for the package assignment to finish.',
          );
          expect(
            tester.widget<IconButton>(configureButton).onPressed,
            isNull,
            reason: 'Compartment configuration must not overlap a pending assignment.',
          );
          final multiSelectButton = find.byWidgetPredicate(
            (widget) =>
                widget is IconButton && widget.tooltip == 'Selecionar vários',
          );
          expect(multiSelectButton, findsOneWidget);
          expect(
            tester.widget<IconButton>(multiSelectButton).onPressed,
            isNull,
            reason: 'Multi-selection must stay locked while a package save is pending.',
          );
          final absorbingBody = find.byWidgetPredicate(
            (widget) => widget is AbsorbPointer && widget.absorbing,
          );
          expect(
            absorbingBody,
            findsOneWidget,
            reason: 'Package rows and compartment taps must be blocked during persistence.',
          );

          // A blocked menu must not expose the other vehicle while the old
          // compartment write is still in flight.
          await tester.tap(vehicleMenu, warnIfMissed: false);
          await tester.tap(configureButton, warnIfMissed: false);
          await tester.pump();
          expect(find.text(scenario.targetLabel), findsNothing);
          expect(
            find.text(
              scenario.initial == VehicleType.car
                  ? 'Compartimentos do carro'
                  : 'Compartimentos da moto',
            ),
            findsNothing,
          );
          expect(store.saveAttempts, 1);

          // The compartment diagram remains mounted while the optimistic
          // assignment is waiting for durable storage. A second tap must be
          // absorbed by the screen lock instead of queuing another save.
          await tester.ensureVisible(compartment);
          await tester.tap(compartment, warnIfMissed: false);
          await tester.pump();
          expect(state.packages.single.physicalZone, scenario.zone);
          expect(store.saveAttempts, 1);

          saveGate.complete();
          await tester.pumpAndSettle();

          expect(store.successfulSaves, 1);
          expect(state.packages.single.physicalZone, scenario.zone);
          expect(
            tester.widget<PopupMenuButton<VehicleType>>(vehicleMenu).enabled,
            isTrue,
          );
          expect(
            tester.widget<IconButton>(configureButton).onPressed,
            isNotNull,
          );
          expect(
            tester.widget<IconButton>(multiSelectButton).onPressed,
            isNotNull,
          );
          expect(
            find.byWidgetPredicate(
              (widget) => widget is AbsorbPointer && widget.absorbing,
            ),
            findsNothing,
            reason: 'The organizer must become interactive after persistence.',
          );

          // Once the assignment is durable, switching vehicles is available
          // again and the old physical position is cleared exactly once.
          await tester.tap(vehicleMenu);
          await tester.pumpAndSettle();
          await tester.tap(find.text(scenario.targetLabel));
          await tester.pumpAndSettle();

          expect(state.vehicleType, scenario.target);
          expect(state.packages.single.physicalZone, isNull);
          expect(store.saveAttempts, 2);
          expect(store.successfulSaves, 2);
          expect(tester.takeException(), isNull);
        } finally {
          if (!saveGate.isCompleted) saveGate.complete();
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pumpAndSettle();
          state.dispose();
        }
      }
    },
  );

  testWidgets(
    'failed single-package assignment keeps selection and can be retried for car and motorcycle',
    (tester) async {
      tester.view.physicalSize = const Size(400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final scenarios = [
        (vehicle: VehicleType.car, zone: 'Frente esquerda'),
        (vehicle: VehicleType.motorcycle, zone: 'Baú traseiro'),
      ];

      for (final scenario in scenarios) {
        SharedPreferences.setMockInitialValues({
          'load_vehicle_type': scenario.vehicle.name,
        });
        final store = _PendingAssignmentStore([_package(scenario.vehicle)])
          ..failNextSave = true;
        final state = AppState(store: store);
        await state.init();

        try {
          await tester.pumpWidget(
            MaterialApp(home: LoadScreen(state: state)),
          );
          await tester.pumpAndSettle();

          final packageId = 'pending-assignment-${scenario.vehicle.name}';
          final packageRow = find.byKey(
            ValueKey('load-unassigned-package-$packageId'),
          );
          await _scrollToBuiltPackage(tester, packageRow);
          await tester.tap(packageRow);
          await tester.pump();

          final compartment = find.byKey(
            ValueKey('load-zone-assignment-${scenario.zone}'),
          );
          await tester.ensureVisible(compartment);
          await tester.pumpAndSettle();
          await tester.tap(compartment);
          await tester.pumpAndSettle();

          expect(store.saveAttempts, 1);
          expect(store.successfulSaves, 0);
          expect(state.packages.single.physicalZone, isNull);
          expect(store.items.single.physicalZone, isNull);
          expect(
            find.textContaining('Falha simulada ao salvar atribuição.'),
            findsOneWidget,
          );
          expect(
            find.byWidgetPredicate(
              (widget) => widget is AbsorbPointer && widget.absorbing,
            ),
            findsNothing,
            reason: 'A failed single-package assignment must unlock the organizer.',
          );

          // The single selected package must remain selected after rollback.
          // Tapping the same compartment again proves the selection survived.
          await tester.ensureVisible(compartment);
          await tester.pumpAndSettle();
          await tester.tap(compartment);
          await tester.pumpAndSettle();

          expect(store.saveAttempts, 2);
          expect(store.successfulSaves, 1);
          expect(state.packages.single.physicalZone, scenario.zone);
          expect(store.items.single.physicalZone, scenario.zone);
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
