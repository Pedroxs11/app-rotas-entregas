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

DeliveryPackage _selectionCountPackage(
  String id, {
  int scanNumber = 1,
}) =>
    DeliveryPackage(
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

            final package = _selectionCountPackage(
              'selection-count-${vehicle.name}-${height.toInt()}',
            );
            final state = AppState(
              store: _SelectionCountStore([package]),
            );
            await state.init();

            await tester.pumpWidget(
              MaterialApp(home: LoadScreen(state: state)),
            );
            await tester.pumpAndSettle();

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
              scrollable: find.byType(Scrollable).first,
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

  testWidgets(
    'multi-selection count uses the plural label after selecting two packages for car and motorcycle',
    (tester) async {
      tester.view.physicalSize = const Size(400, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final semantics = tester.ensureSemantics();

      try {
        for (final vehicle in [VehicleType.car, VehicleType.motorcycle]) {
          SharedPreferences.setMockInitialValues({
            'load_vehicle_type': vehicle.name,
          });
          final packages = [
            _selectionCountPackage('selection-count-plural-${vehicle.name}-1'),
            _selectionCountPackage(
              'selection-count-plural-${vehicle.name}-2',
              scanNumber: 2,
            ),
          ];
          final state = AppState(
            store: _SelectionCountStore(packages),
          );
          await state.init();

          await tester.pumpWidget(
            MaterialApp(home: LoadScreen(state: state)),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byTooltip('Selecionar vários'));
          await tester.pumpAndSettle();

          final countNode = find.byKey(
            const ValueKey('load-selection-count'),
          );
          expect(
            tester.getSemantics(countNode).getSemanticsData().label,
            '0 pacotes selecionados',
          );

          for (final package in packages) {
            final packageNode = find.byKey(
              ValueKey('load-unassigned-package-${package.id}'),
            );
            expect(packageNode, findsOneWidget);
            await tester.ensureVisible(packageNode);
            await tester.pumpAndSettle();

            final packageSemantics = tester.getSemantics(packageNode);
            expect(
              packageSemantics
                  .getSemanticsData()
                  .hasAction(SemanticsAction.tap),
              isTrue,
            );
            tester.binding.pipelineOwner.semanticsOwner!.performAction(
              packageSemantics.id,
              SemanticsAction.tap,
            );
            await tester.pumpAndSettle();
          }

          final countData = tester.getSemantics(countNode).getSemanticsData();
          expect(countData.label, '2 pacotes selecionados');
          expect(countData.hasFlag(SemanticsFlag.isLiveRegion), isTrue);
          expect(tester.takeException(), isNull);

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pumpAndSettle();
          state.dispose();
        }
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'multi-selection count decreases on deselection and resets when selection mode is toggled for car and motorcycle',
    (tester) async {
      tester.view.physicalSize = const Size(400, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final semantics = tester.ensureSemantics();

      try {
        for (final vehicle in VehicleType.values) {
          SharedPreferences.setMockInitialValues({
            'load_vehicle_type': vehicle.name,
          });
          final packages = [
            _selectionCountPackage('selection-count-reset-${vehicle.name}-1'),
            _selectionCountPackage(
              'selection-count-reset-${vehicle.name}-2',
              scanNumber: 2,
            ),
          ];
          final state = AppState(
            store: _SelectionCountStore(packages),
          );
          await state.init();

          await tester.pumpWidget(
            MaterialApp(home: LoadScreen(state: state)),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byTooltip('Selecionar vários'));
          await tester.pumpAndSettle();
          expect(find.byTooltip('Cancelar seleção múltipla'), findsOneWidget);

          final countNode = find.byKey(
            const ValueKey('load-selection-count'),
          );

          Future<void> activatePackage(String id) async {
            final packageNode = find.byKey(
              ValueKey('load-unassigned-package-$id'),
            );
            await tester.scrollUntilVisible(
              packageNode,
              160,
              scrollable: find.byType(Scrollable).first,
            );
            await tester.ensureVisible(packageNode);
            await tester.pumpAndSettle();
            final node = tester.getSemantics(packageNode);
            expect(
              node.getSemanticsData().hasAction(SemanticsAction.tap),
              isTrue,
            );
            tester.binding.pipelineOwner.semanticsOwner!.performAction(
              node.id,
              SemanticsAction.tap,
            );
            await tester.pumpAndSettle();
          }

          expect(
            tester.getSemantics(countNode).getSemanticsData().label,
            '0 pacotes selecionados',
          );

          await activatePackage(packages[0].id);
          expect(
            tester.getSemantics(countNode).getSemanticsData().label,
            '1 pacote selecionado',
          );

          await activatePackage(packages[1].id);
          expect(
            tester.getSemantics(countNode).getSemanticsData().label,
            '2 pacotes selecionados',
          );

          // Deselecting one package must decrement the live count immediately.
          await activatePackage(packages[1].id);
          expect(
            tester.getSemantics(countNode).getSemanticsData().label,
            '1 pacote selecionado',
          );
          expect(
            tester
                .getSemantics(
                  find.byKey(
                    ValueKey('load-unassigned-package-${packages[1].id}'),
                  ),
                )
                .getSemanticsData()
                .hasFlag(SemanticsFlag.isSelected),
            isFalse,
          );

          await activatePackage(packages[0].id);
          final emptyCountData = tester
              .getSemantics(countNode)
              .getSemanticsData();
          expect(emptyCountData.label, '0 pacotes selecionados');
          expect(emptyCountData.hasFlag(SemanticsFlag.isLiveRegion), isTrue);

          // Leaving multi-select removes the live region; entering again starts
          // from zero and must not announce a stale selection.
          await tester.tap(find.byTooltip('Cancelar seleção múltipla'));
          await tester.pumpAndSettle();
          expect(find.byTooltip('Selecionar vários'), findsOneWidget);
          expect(countNode, findsNothing);

          await tester.tap(find.byTooltip('Selecionar vários'));
          await tester.pumpAndSettle();
          expect(find.byTooltip('Cancelar seleção múltipla'), findsOneWidget);
          expect(
            tester.getSemantics(countNode).getSemanticsData().label,
            '0 pacotes selecionados',
          );
          expect(tester.takeException(), isNull);

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pumpAndSettle();
          state.dispose();
        }
      } finally {
        semantics.dispose();
      }
    },
  );

}
