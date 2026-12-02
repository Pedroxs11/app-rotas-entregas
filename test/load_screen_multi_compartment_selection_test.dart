import 'package:app_rotas_entregas/app_state.dart';
import 'package:app_rotas_entregas/domain/models.dart';
import 'package:app_rotas_entregas/screens/load_screen.dart';
import 'package:app_rotas_entregas/services/package_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MultiCompartmentStore implements PackageStore {
  _MultiCompartmentStore(this.items);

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
      scannedAt: DateTime.utc(2026, 12, 1, 8, number),
      completedAt: status == DeliveryStatus.delivered
          ? DateTime.utc(2026, 12, 1, 12, number)
          : null,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'selecting and deselecting multiple compartments preserves the remaining selection for car and motorcycle',
    (tester) async {
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      for (final vehicle in VehicleType.values) {
        final firstZone = vehicle == VehicleType.car
            ? 'Frente esquerda'
            : 'Baú traseiro';
        final secondZone = vehicle == VehicleType.car
            ? 'Frente direita'
            : 'Bolsa lateral esquerda';
        final targetZone = vehicle == VehicleType.car
            ? 'Porta-malas'
            : 'Mochila de entrega';

        SharedPreferences.setMockInitialValues({
          'load_vehicle_type': vehicle.name,
        });

        final packages = [
          _package('multi-zone-${vehicle.name}-1', 1, zone: firstZone),
          _package('multi-zone-${vehicle.name}-2', 2, zone: firstZone),
          _package('multi-zone-${vehicle.name}-3', 3, zone: secondZone),
          _package('multi-zone-${vehicle.name}-4', 4, zone: secondZone),
          _package('multi-zone-${vehicle.name}-5', 5),
          _package(
            'multi-zone-${vehicle.name}-6',
            6,
            zone: firstZone,
            status: DeliveryStatus.delivered,
          ),
        ];
        final store = _MultiCompartmentStore(packages);
        final state = AppState(store: store);
        await state.init();

        expect(state.vehicleType, vehicle);
        expect(state.routeOptimized, isTrue);
        expect(state.packages, hasLength(6));

        await tester.pumpWidget(
          MaterialApp(home: LoadScreen(state: state)),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('Selecionar vários'));
        await tester.pumpAndSettle();

        Future<void> toggleZone(String zone) async {
          final action = find.byKey(
            ValueKey('load-zone-select-all-$zone'),
          );
          await tester.ensureVisible(action);
          await tester.pumpAndSettle();
          expect(action.hitTestable(), findsOneWidget);
          await tester.tap(action);
          await tester.pumpAndSettle();
        }

        await toggleZone(firstZone);
        expect(find.text('2 pacote(s) selecionado(s)'), findsOneWidget);
        expect(store.saves, 0);

        await toggleZone(secondZone);
        expect(find.text('4 pacote(s) selecionado(s)'), findsOneWidget);
        expect(store.saves, 0);

        // Deselecting one whole compartment must not discard the selection
        // that was made in another compartment.
        await toggleZone(firstZone);
        expect(find.text('2 pacote(s) selecionado(s)'), findsOneWidget);
        expect(store.saves, 0);

        final target = find.byKey(
          ValueKey('load-zone-assignment-$targetZone'),
        );
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        expect(target.hitTestable(), findsOneWidget);
        await tester.tap(target);
        await tester.pumpAndSettle();

        expect(state.packages, hasLength(6));
        expect(
          state.packages.map((package) => package.physicalZone).toList(),
          [
            firstZone,
            firstZone,
            targetZone,
            targetZone,
            null,
            firstZone,
          ],
        );
        expect(
          state.packages.map((package) => package.id).toSet(),
          packages.map((package) => package.id).toSet(),
        );
        expect(state.packages.last.status, DeliveryStatus.delivered);
        expect(
          state.packages.last.completedAt,
          DateTime.utc(2026, 12, 1, 12, 6),
        );
        expect(store.items, hasLength(6));
        expect(
          store.items.map((package) => package.physicalZone).toList(),
          state.packages.map((package) => package.physicalZone).toList(),
        );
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
