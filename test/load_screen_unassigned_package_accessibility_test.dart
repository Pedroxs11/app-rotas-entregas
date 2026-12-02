import 'package:app_rotas_entregas/app_state.dart';
import 'package:app_rotas_entregas/domain/models.dart';
import 'package:app_rotas_entregas/screens/load_screen.dart';
import 'package:app_rotas_entregas/services/package_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _UnassignedAccessibilityStore implements PackageStore {
  _UnassignedAccessibilityStore(this.items);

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

DeliveryPackage _unassignedPackage() => DeliveryPackage(
      id: 'unassigned-accessibility-package',
      scanNumber: 1,
      trackingCode: 'BR123456789',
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
      scannedAt: DateTime.utc(2026, 11, 29, 10),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'unassigned package rows announce recipient, tracking, address and selection for car and motorcycle',
    (tester) async {
      final semantics = tester.ensureSemantics();
      tester.view.physicalSize = const Size(400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      try {
        for (final vehicle in VehicleType.values) {
          SharedPreferences.setMockInitialValues({
            'load_vehicle_type': vehicle.name,
          });
          final package = _unassignedPackage();
          final state = AppState(
            store: _UnassignedAccessibilityStore([package]),
          );
          await state.init();

          await tester.pumpWidget(
            MaterialApp(home: LoadScreen(state: state)),
          );
          await tester.pumpAndSettle();

          final packageNode = find.byKey(
            ValueKey('load-unassigned-package-${package.id}'),
          );

          // The unassigned rows live in a lazy SliverList below the vehicle
          // diagram. Scroll until the row is built before asking Flutter to
          // reveal it; ensureVisible cannot locate an off-screen lazy child.
          await tester.scrollUntilVisible(
            packageNode,
            300,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.ensureVisible(packageNode);
          await tester.pumpAndSettle();

          var data = tester.getSemantics(packageNode).getSemanticsData();
          expect(data.label, contains('Pacote 01'));
          expect(data.label, contains('Destinatário Ana Souza'));
          expect(data.label, contains('Código de rastreio BR123456789'));
          expect(
            data.label,
            contains('Endereço Rua das Flores, 123, Centro, São Paulo, SP'),
          );
          expect(
            data.hint,
            'Toque para selecionar este pacote. Mantenha pressionado por 1 segundo para selecionar vários.',
          );
          expect(data.hasAction(SemanticsAction.tap), isTrue);
          expect(data.hasFlag(SemanticsFlag.isButton), isTrue);
          expect(data.hasFlag(SemanticsFlag.isSelected), isFalse);

          await tester.tap(packageNode);
          await tester.pumpAndSettle();

          data = tester.getSemantics(packageNode).getSemanticsData();
          expect(data.hasFlag(SemanticsFlag.isSelected), isTrue);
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
