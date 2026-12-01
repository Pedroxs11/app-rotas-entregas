import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:app_rotas_entregas/app_state.dart';
import 'package:app_rotas_entregas/domain/models.dart';
import 'package:app_rotas_entregas/screens/load_screen.dart';
import 'package:app_rotas_entregas/services/package_store.dart';

class _RestartDragStore implements PackageStore {
  _RestartDragStore(this.items);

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
      id: 'restart-drag-$number',
      scanNumber: number,
      address: AddressData(
        raw: 'Rua Reinicio, $number',
        street: 'Rua Reinicio',
        number: '$number',
        city: 'São Paulo',
        state: 'SP',
        confidence: 1,
        validation: ValidationStatus.confirmed,
      ),
      scannedAt: DateTime.utc(2026, 11, 25).add(Duration(minutes: number)),
    );

int _selectedCount(WidgetTester tester) {
  final label = find.textContaining('pacote(s) selecionado(s)');
  expect(label, findsOneWidget);
  final text = tester.widget<Text>(label).data!;
  return int.parse(text.split(' ').first);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'a new drag session remains usable after cancellation for car and motorcycle',
    (tester) async {
      tester.view.physicalSize = const Size(360, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      for (final vehicle in [VehicleType.car, VehicleType.motorcycle]) {
        SharedPreferences.setMockInitialValues({
          'load_vehicle_type': vehicle.name,
        });
        final store = _RestartDragStore(
          List.generate(1000, (index) => _package(index + 1)),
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
        final scrollPosition =
            tester.state<ScrollableState>(scrollable).position;
        final firstPackage = find.text('Pacote 01');
        await tester.scrollUntilVisible(
          firstPackage,
          80,
          scrollable: scrollable,
        );
        await tester.ensureVisible(firstPackage);
        await tester.pumpAndSettle();

        final viewport = tester.getRect(find.byType(CustomScrollView));
        final firstGesture = await tester.startGesture(
          tester.getCenter(firstPackage),
        );
        await tester.pump(const Duration(milliseconds: 600));
        expect(_selectedCount(tester), 1);

        final offsetBeforeFirstDrag = scrollPosition.pixels;
        await firstGesture.moveTo(
          Offset(viewport.center.dx, viewport.bottom - 4),
          timeStamp: const Duration(milliseconds: 700),
        );
        for (var frame = 0; frame < 24; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
        await tester.pump();
        expect(
          scrollPosition.pixels,
          greaterThan(offsetBeforeFirstDrag),
          reason: 'The first drag must start lower-edge auto-scroll in $vehicle mode.',
        );

        final offsetAtCancellation = scrollPosition.pixels;
        final selectedAtCancellation = _selectedCount(tester);
        expect(
          selectedAtCancellation,
          greaterThan(1),
          reason: 'The first drag must select more than its starting package in $vehicle mode.',
        );

        await firstGesture.cancel();
        for (var frame = 0; frame < 40; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
        await tester.pump();
        expect(
          scrollPosition.pixels,
          closeTo(offsetAtCancellation, 0.5),
          reason: 'The canceled session must stop auto-scroll before a new drag in $vehicle mode.',
        );
        final selectedAfterCancellation = _selectedCount(tester);
        expect(
          selectedAfterCancellation,
          selectedAtCancellation,
          reason: 'The canceled session must not add stale selections before a new drag in $vehicle mode.',
        );

        // Start a fresh session at a deterministic, mounted package. This
        // verifies that the canceled pointer no longer owns the drag slot.
        scrollPosition.jumpTo(scrollPosition.maxScrollExtent);
        await tester.pumpAndSettle();
        final lastPackage = find.text('Pacote 1000');
        expect(lastPackage, findsOneWidget);
        await tester.ensureVisible(lastPackage);
        await tester.pumpAndSettle();

        final secondGesture = await tester.startGesture(
          tester.getCenter(lastPackage),
        );
        await tester.pump(const Duration(milliseconds: 600));
        final selectedAfterRestart = _selectedCount(tester);
        expect(
          selectedAfterRestart,
          selectedAfterCancellation + 1,
          reason: 'A new pointer must be able to start a fresh selection in $vehicle mode.',
        );

        final offsetBeforeSecondAutoScroll = scrollPosition.pixels;
        final secondViewport = tester.getRect(find.byType(CustomScrollView));
        await secondGesture.moveTo(
          Offset(secondViewport.center.dx, secondViewport.top + 4),
          timeStamp: const Duration(milliseconds: 1400),
        );
        for (var frame = 0; frame < 24; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
        await tester.pump();

        expect(
          scrollPosition.pixels,
          lessThan(offsetBeforeSecondAutoScroll),
          reason: 'The restarted drag must be able to auto-scroll toward the start in $vehicle mode.',
        );
        expect(
          _selectedCount(tester),
          greaterThan(selectedAfterRestart),
          reason: 'The restarted drag must continue selecting packages after cancellation in $vehicle mode.',
        );

        await secondGesture.up();
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        state.dispose();
      }
    },
  );
}
