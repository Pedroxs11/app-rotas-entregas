import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:app_rotas_entregas/app_state.dart';
import 'package:app_rotas_entregas/domain/models.dart';
import 'package:app_rotas_entregas/screens/load_screen.dart';
import 'package:app_rotas_entregas/services/package_store.dart';

class _SelectionStore implements PackageStore {
  _SelectionStore(this.items);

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
    'selects and moves all 1000 active packages from one compartment for car and motorcycle',
    (tester) async {
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      for (final vehicle in VehicleType.values) {
        final sourceZone = vehicle == VehicleType.car
            ? 'Frente esquerda'
            : 'Baú traseiro';
        final targetZone = vehicle == VehicleType.car
            ? 'Porta-malas'
            : 'Bolsa lateral direita';

        SharedPreferences.setMockInitialValues({
          'load_vehicle_type': vehicle.name,
        });

        final originalPackages = [
          ...List.generate(
            1000,
            (index) => _package(index + 1, zone: sourceZone),
          ),
          _package(1001, zone: sourceZone, delivered: true),
        ];
        final store = _SelectionStore(originalPackages);
        final state = AppState(store: store);
        await state.init();

        expect(state.vehicleType, vehicle);
        expect(state.routeOptimized, isTrue);
        expect(state.packages, hasLength(1001));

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
          reason: 'Selecting all packages in a compartment must not persist a move.',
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
        expect(store.items, hasLength(1001));
        expect(store.saves, 1);
        expect(find.text('0 pacote(s) selecionado(s)'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        state.dispose();
      }
    },
  );
}
