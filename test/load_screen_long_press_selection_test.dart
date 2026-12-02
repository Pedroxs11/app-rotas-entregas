import 'package:app_rotas_entregas/app_state.dart';
import 'package:app_rotas_entregas/domain/models.dart';
import 'package:app_rotas_entregas/screens/load_screen.dart';
import 'package:app_rotas_entregas/services/package_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _LongPressSelectionStore implements PackageStore {
  _LongPressSelectionStore(this.items);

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

Future<void> _ensurePackageVisible(
  WidgetTester tester,
  String label,
) async {
  final scrollable = find.descendant(
    of: find.byType(CustomScrollView),
    matching: find.byType(Scrollable),
  ).first;
  await tester.scrollUntilVisible(
    find.text(label),
    120,
    scrollable: scrollable,
  );
  await tester.pumpAndSettle();
}

Future<void> _holdForOneSecond(WidgetTester tester, Finder target) async {
  final gesture = await tester.startGesture(tester.getCenter(target));
  await tester.pump(const Duration(seconds: 1));
  await gesture.up();
  await tester.pumpAndSettle();
}

DeliveryPackage _package(String id, int number) => DeliveryPackage(
      id: id,
      scanNumber: number,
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
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'one-second long press starts multi-select for car and motorcycle',
    (tester) async {
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      for (final vehicle in [VehicleType.car, VehicleType.motorcycle]) {
        SharedPreferences.setMockInitialValues({
          'load_vehicle_type': vehicle.name,
        });
        final packages = [
          _package('long-press-${vehicle.name}-1', 1),
          _package('long-press-${vehicle.name}-2', 2),
        ];
        final store = _LongPressSelectionStore(packages);
        final state = AppState(store: store);
        await state.init();

        await tester.pumpWidget(
          MaterialApp(home: LoadScreen(state: state)),
        );
        await tester.pumpAndSettle();

        await _ensurePackageVisible(tester, 'Pacote 01');
        final firstTile = find.byKey(
          ValueKey('load-unassigned-package-${packages.first.id}'),
        );
        expect(firstTile, findsOneWidget);
        await _holdForOneSecond(tester, firstTile);

        expect(find.byTooltip('Cancelar seleção múltipla'), findsOneWidget);
        expect(find.text('1 pacote(s) selecionado(s)'), findsOneWidget);
        expect(store.saves, 0);

        await _ensurePackageVisible(tester, 'Pacote 02');
        final secondTile = find.byKey(
          ValueKey('load-unassigned-package-${packages.last.id}'),
        );
        await tester.tap(secondTile);
        await tester.pumpAndSettle();

        expect(find.text('2 pacote(s) selecionado(s)'), findsOneWidget);
        expect(state.packages.every((package) => package.physicalZone == null), isTrue);
        expect(store.saves, 0);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        state.dispose();
      }
    },
  );

  testWidgets(
    'long press upgrades an existing single-package selection without losing it',
    (tester) async {
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      SharedPreferences.setMockInitialValues({
        'load_vehicle_type': 'car',
      });
      final packages = [
        _package('long-press-preserve-1', 1),
        _package('long-press-preserve-2', 2),
      ];
      final state = AppState(
        store: _LongPressSelectionStore(packages),
      );
      await state.init();

      await tester.pumpWidget(
        MaterialApp(home: LoadScreen(state: state)),
      );
      await tester.pumpAndSettle();

      await _ensurePackageVisible(tester, 'Pacote 01');
      final firstTile = find.byKey(
        ValueKey('load-unassigned-package-${packages.first.id}'),
      );
      await _ensurePackageVisible(tester, 'Pacote 02');
      final secondTile = find.byKey(
        ValueKey('load-unassigned-package-${packages.last.id}'),
      );

      await tester.tap(firstTile);
      await tester.pumpAndSettle();
      expect(find.byTooltip('Selecionar vários'), findsOneWidget);
      expect(find.text('1 pacote(s) selecionado(s)'), findsNothing);

      await _holdForOneSecond(tester, secondTile);

      expect(find.byTooltip('Cancelar seleção múltipla'), findsOneWidget);
      expect(find.text('2 pacote(s) selecionado(s)'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      state.dispose();
    },
  );

  testWidgets(
    'selection mode gives one haptic confirmation for car and motorcycle',
    (tester) async {
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final hapticCalls = <MethodCall>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'HapticFeedback.vibrate') {
            hapticCalls.add(call);
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null),
      );

      // Flutter's platform-channel payload is an implementation detail and
      // can vary between stable SDK versions. The behavior under test is that
      // enabling selection dispatches exactly one haptic request.
      int selectionFeedbackCount() => hapticCalls
          .where((call) => call.method == 'HapticFeedback.vibrate')
          .length;

      var expectedFeedbackCount = 0;
      for (final vehicle in [VehicleType.car, VehicleType.motorcycle]) {
        SharedPreferences.setMockInitialValues({
          'load_vehicle_type': vehicle.name,
        });
        final packages = [
          _package('haptic-${vehicle.name}-1', 1),
          _package('haptic-${vehicle.name}-2', 2),
        ];
        final state = AppState(
          store: _LongPressSelectionStore(packages),
        );
        await state.init();

        await tester.pumpWidget(
          MaterialApp(home: LoadScreen(state: state)),
        );
        await tester.pumpAndSettle();
        await _ensurePackageVisible(tester, 'Pacote 01');

        final firstTile = find.byKey(
          ValueKey('load-unassigned-package-${packages.first.id}'),
        );
        await _holdForOneSecond(tester, firstTile);
        expectedFeedbackCount++;
        expect(selectionFeedbackCount(), expectedFeedbackCount);

        // Turning selection mode off is intentionally silent.
        await tester.tap(find.byTooltip('Cancelar seleção múltipla'));
        await tester.pumpAndSettle();
        expect(selectionFeedbackCount(), expectedFeedbackCount);

        // The toolbar uses the same confirmation when it enables the mode.
        await tester.tap(find.byTooltip('Selecionar vários'));
        await tester.pumpAndSettle();
        expectedFeedbackCount++;
        expect(selectionFeedbackCount(), expectedFeedbackCount);

        // Selecting another package must not produce repeated vibration.
        await _ensurePackageVisible(tester, 'Pacote 02');
        await tester.tap(
          find.byKey(
            ValueKey('load-unassigned-package-${packages.last.id}'),
          ),
        );
        await tester.pumpAndSettle();
        expect(selectionFeedbackCount(), expectedFeedbackCount);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        state.dispose();
      }
    },
  );
}
