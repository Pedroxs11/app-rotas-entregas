import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:app_rotas_entregas/app_state.dart';
import 'package:app_rotas_entregas/domain/models.dart';
import 'package:app_rotas_entregas/screens/load_screen.dart';
import 'package:app_rotas_entregas/services/package_store.dart';

class _CanceledDragTapStore implements PackageStore {
  _CanceledDragTapStore(this.items);

  List<DeliveryPackage> items;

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
  }
}

DeliveryPackage _package(int number) => DeliveryPackage(
      id: 'cancel-next-tap-$number',
      scanNumber: number,
      address: AddressData(
        raw: 'Rua do Próximo Toque, $number',
        street: 'Rua do Próximo Toque',
        number: '$number',
        city: 'São Paulo',
        state: 'SP',
        confidence: 1,
        validation: ValidationStatus.confirmed,
      ),
      scannedAt: DateTime.utc(2026, 12, 1).add(Duration(minutes: number)),
    );

int _selectedCount(WidgetTester tester) {
  final label = find.textContaining('pacote(s) selecionado(s)');
  expect(label, findsOneWidget);
  final data = tester.widget<Text>(label).data!;
  return int.parse(data.split(' ').first);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'the first tap after canceling a long-press drag still selects its package for car and motorcycle',
    (tester) async {
      tester.view.physicalSize = const Size(360, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      for (final vehicle in [VehicleType.car, VehicleType.motorcycle]) {
        SharedPreferences.setMockInitialValues({
          'load_vehicle_type': vehicle.name,
        });
        final store = _CanceledDragTapStore(
          List.generate(3, (index) => _package(index + 1)),
        );
        final state = AppState(store: store);
        await state.init();

        await tester.pumpWidget(
          MaterialApp(home: LoadScreen(state: state)),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Selecionar vários'));
        await tester.pumpAndSettle();

        // The vehicle diagram and search controls precede the lazy package
        // sliver. Mount both rows explicitly before using their text finders;
        // a tall test surface does not guarantee that lazy children exist.
        final scrollable = find.descendant(
          of: find.byType(CustomScrollView),
          matching: find.byType(Scrollable),
        ).first;
        final firstPackage = find.text('Pacote 01');
        await tester.scrollUntilVisible(
          firstPackage,
          80,
          scrollable: scrollable,
        );
        await tester.ensureVisible(firstPackage);
        await tester.pumpAndSettle();

        final secondPackage = find.text('Pacote 02');
        await tester.scrollUntilVisible(
          secondPackage,
          80,
          scrollable: scrollable,
        );
        await tester.ensureVisible(secondPackage);
        await tester.pumpAndSettle();

        expect(firstPackage, findsOneWidget);
        expect(secondPackage, findsOneWidget);

        final canceledGesture = await tester.startGesture(
          tester.getCenter(firstPackage),
        );
        await tester.pump(const Duration(milliseconds: 600));
        expect(_selectedCount(tester), 1);

        // Do not pump a frame between cancellation and the next tap: the
        // canceled pointer must not leave a stale tap-suppression flag behind.
        await canceledGesture.cancel();
        await tester.tap(secondPackage);
        await tester.pumpAndSettle();

        expect(
          _selectedCount(tester),
          2,
          reason: 'A fresh tap must select the second package after pointer cancellation in $vehicle mode.',
        );
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        state.dispose();
      }
    },
  );
  testWidgets(
    'a fresh tap is not swallowed by the previous completed drag before the next frame for car and motorcycle',
    (tester) async {
      tester.view.physicalSize = const Size(360, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      for (final vehicle in [VehicleType.car, VehicleType.motorcycle]) {
        SharedPreferences.setMockInitialValues({
          'load_vehicle_type': vehicle.name,
        });
        final store = _CanceledDragTapStore(
          List.generate(3, (index) => _package(index + 1)),
        );
        final state = AppState(store: store);
        await state.init();

        await tester.pumpWidget(
          MaterialApp(home: LoadScreen(state: state)),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Selecionar vários'));
        await tester.pumpAndSettle();

        final scrollable = find.descendant(
          of: find.byType(CustomScrollView),
          matching: find.byType(Scrollable),
        ).first;
        final firstPackage = find.text('Pacote 01');
        await tester.scrollUntilVisible(
          firstPackage,
          80,
          scrollable: scrollable,
        );
        await tester.ensureVisible(firstPackage);
        await tester.pumpAndSettle();

        final secondPackage = find.text('Pacote 02');
        await tester.scrollUntilVisible(
          secondPackage,
          80,
          scrollable: scrollable,
        );
        await tester.ensureVisible(secondPackage);
        await tester.pumpAndSettle();

        final completedDrag = await tester.startGesture(
          tester.getCenter(firstPackage),
        );
        await tester.pump(const Duration(milliseconds: 600));
        expect(_selectedCount(tester), 1);

        // Release the long-press selection, then begin a separate tap before
        // a frame can run the old post-frame suppression cleanup.
        await completedDrag.up();
        final nextTap = await tester.startGesture(
          tester.getCenter(secondPackage),
        );
        await nextTap.up();
        await tester.pumpAndSettle();

        expect(
          _selectedCount(tester),
          2,
          reason: 'A new pointer must not inherit tap suppression from the completed drag in $vehicle mode.',
        );
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        state.dispose();
      }
    },
  );

}
