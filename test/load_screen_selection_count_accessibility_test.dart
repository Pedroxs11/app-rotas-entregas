import 'package:app_rotas_entregas/app_state.dart';
import 'package:app_rotas_entregas/domain/models.dart';
import 'package:app_rotas_entregas/screens/load_screen.dart';
import 'package:app_rotas_entregas/services/package_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _SelectionCountStore implements PackageStore {
  _SelectionCountStore(this.items);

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

DeliveryPackage _selectionCountPackage(String id, int scanNumber) => DeliveryPackage(
      id: id,
      scanNumber: scanNumber,
      trackingCode: 'BR123456789$scanNumber',
      recipient: 'Ana Souza',
      address: AddressData(
        raw: 'Rua das Flores, 123, Centro, São Paulo, SP',
        street: 'Rua das Flores',
        number: '123',
        neighborhood: 'Centro',
        city: 'São Paulo',
        state: 'SP',
        confidence: 1,
        validation: ValidationStatus.confirmed,
      ),
      scannedAt: DateTime.utc(2026, 11, 29, 10).add(
        Duration(minutes: scanNumber),
      ),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'multi-selection count is announced as a live region in car and motorcycle compact layouts',
    (tester) async {
      final semantics = tester.ensureSemantics();
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      try {
        for (final vehicle in [VehicleType.car, VehicleType.motorcycle]) {
          for (final height in [560.0, 280.0]) {
            tester.view.physicalSize = Size(320, height);
            tester.view.devicePixelRatio = 1;
            SharedPreferences.setMockInitialValues({
              'load_vehicle_type': vehicle.name,
            });

            final packagePrefix =
                'selection-count-${vehicle.name}-${height.toInt()}';
            final package = _selectionCountPackage('$packagePrefix-1', 1);
            final secondPackage =
                _selectionCountPackage('$packagePrefix-2', 2);
            final state = AppState(
              store: _SelectionCountStore([package, secondPackage]),
            );
            await state.init();

            await tester.pumpWidget(
              MaterialApp(home: LoadScreen(state: state)),
            );
            await tester.pumpAndSettle();

            final mainScrollView = find.byType(CustomScrollView);
            expect(mainScrollView, findsOneWidget);
            final mainScrollable = find.descendant(
              of: mainScrollView,
              matching: find.byType(Scrollable),
            ).first;

            await tester.tap(find.byTooltip('Selecionar vários'));
            await tester.pumpAndSettle();

            final countNode = find.byKey(
              const ValueKey('load-selection-count'),
            );
            var data = tester.getSemantics(countNode).getSemanticsData();
            expect(data.label, '0 pacotes selecionados');
            expect(data.hasFlag(SemanticsFlag.isLiveRegion), isTrue);

            final packageNode = find.byKey(
              ValueKey('load-unassigned-package-${package.id}'),
            );
            await tester.scrollUntilVisible(
              packageNode,
              160,
              scrollable: mainScrollable,
            );
            await tester.ensureVisible(packageNode);
            await tester.pumpAndSettle();

            // Exercise the semantic tap action directly. On short layouts the
            // semantics container can be partially covered by the viewport edge,
            // even after the lazy row has been built; TalkBack activates the
            // exposed action rather than relying on a pointer hit-test.
            final packageSemantics = tester.getSemantics(packageNode);
            final packageData = packageSemantics.getSemanticsData();
            expect(
              packageData.hasAction(SemanticsAction.tap),
              isTrue,
              reason: 'The package must expose an actionable TalkBack target.',
            );
            tester.binding.pipelineOwner.semanticsOwner!.performAction(
              packageSemantics.id,
              SemanticsAction.tap,
            );
            await tester.pumpAndSettle();

            data = tester.getSemantics(countNode).getSemanticsData();
            expect(data.label, '1 pacote selecionado');
            expect(data.hasFlag(SemanticsFlag.isLiveRegion), isTrue);

            final secondPackageNode = find.byKey(
              ValueKey('load-unassigned-package-${secondPackage.id}'),
            );
            await tester.scrollUntilVisible(
              secondPackageNode,
              160,
              scrollable: mainScrollable,
            );
            await tester.ensureVisible(secondPackageNode);
            await tester.pumpAndSettle();

            final secondPackageSemantics =
                tester.getSemantics(secondPackageNode);
            expect(
              secondPackageSemantics
                  .getSemanticsData()
                  .hasAction(SemanticsAction.tap),
              isTrue,
            );
            tester.binding.pipelineOwner.semanticsOwner!.performAction(
              secondPackageSemantics.id,
              SemanticsAction.tap,
            );
            await tester.pumpAndSettle();

            data = tester.getSemantics(countNode).getSemanticsData();
            expect(data.label, '2 pacotes selecionados');
            expect(data.hasFlag(SemanticsFlag.isLiveRegion), isTrue);
            expect(tester.takeException(), isNull);

            await tester.pumpWidget(const SizedBox.shrink());
            await tester.pumpAndSettle();
            state.dispose();
          }
        }
      } finally {
        semantics.dispose();
      }
    },
  );
}
