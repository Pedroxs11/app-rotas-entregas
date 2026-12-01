import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:app_rotas_entregas/app_state.dart';
import 'package:app_rotas_entregas/domain/models.dart';
import 'package:app_rotas_entregas/screens/load_screen.dart';
import 'package:app_rotas_entregas/services/package_store.dart';

class _ZoneBulkSelectionStore implements PackageStore {
  _ZoneBulkSelectionStore(this.items);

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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'selects and redistributes every package in one compartment without touching delivered history for car and motorcycle',
    (tester) async {
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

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

        final originalPackages = [
          ...List.generate(
            1000,
            (index) => _package(index + 1, zone: sourceZone),
          ),
          _package(1001, zone: sourceZone, delivered: true),
        ];
        final expectedIds =
            originalPackages.map((package) => package.id).toSet();
        final store = _ZoneBulkSelectionStore(originalPackages);
        final state = AppState(store: store);
        await state.init();

        await tester.pumpWidget(
          MaterialApp(home: LoadScreen(state: state)),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('Selecionar vários'));
        await tester.pumpAndSettle();

        final selectZone = find.byKey(
          ValueKey('load-zone-select-all-$sourceZone'),
        );
        await tester.ensureVisible(selectZone);
        await tester.pumpAndSettle();
        expect(selectZone.hitTestable(), findsOneWidget);
        await tester.tap(selectZone);
        await tester.pumpAndSettle();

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
        await tester.pumpAndSettle();
        expect(targetCompartment.hitTestable(), findsOneWidget);
        await tester.tap(targetCompartment);
        await tester.pumpAndSettle();

        expect(state.packages, hasLength(1001));
        expect(
          state.packages.map((package) => package.id).toSet(),
          expectedIds,
        );
        expect(
          state.packages.where(
            (package) => package.status != DeliveryStatus.delivered,
          ),
          everyElement(predicate<DeliveryPackage>(
            (package) => package.physicalZone == targetZone,
          )),
        );

        final delivered = state.packages.singleWhere(
          (package) => package.status == DeliveryStatus.delivered,
        );
        expect(delivered.physicalZone, sourceZone);
        expect(delivered.completedAt, DateTime.utc(2026, 12, 1, 18));
        expect(store.items, hasLength(1001));
        expect(store.items.map((package) => package.id).toSet(), expectedIds);
        expect(
          store.items.where(
            (package) => package.status != DeliveryStatus.delivered,
          ),
          everyElement(predicate<DeliveryPackage>(
            (package) => package.physicalZone == targetZone,
          )),
        );
        expect(store.saves, 1);
        expect(find.text('0 pacote(s) selecionado(s)'), findsOneWidget);
        expect(tester.takeException(), isNull);

        final restoredState = AppState(store: store);
        await restoredState.init();
        expect(restoredState.startupError, isNull);
        expect(restoredState.packages, hasLength(1001));
        expect(
          restoredState.packages.map((package) => package.id).toSet(),
          expectedIds,
        );
        expect(
          restoredState.packages.where(
            (package) => package.status != DeliveryStatus.delivered,
          ),
          everyElement(predicate<DeliveryPackage>(
            (package) => package.physicalZone == targetZone,
          )),
        );
        expect(
          restoredState.packages
              .singleWhere(
                (package) => package.status == DeliveryStatus.delivered,
              )
              .physicalZone,
          sourceZone,
        );
        expect(store.saves, 1);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        state.dispose();
        restoredState.dispose();
      }
    },
  );
}
