import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:app_rotas_entregas/app_state.dart';
import 'package:app_rotas_entregas/domain/models.dart';
import 'package:app_rotas_entregas/screens/load_screen.dart';
import 'package:app_rotas_entregas/services/package_store.dart';

class _CarDiagramSemanticsStore implements PackageStore {
  _CarDiagramSemanticsStore(this.items);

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

DeliveryPackage _package() => DeliveryPackage(
      id: 'car-diagram-semantics',
      scanNumber: 1,
      recipient: 'Ana Souza',
      address: AddressData(
        raw: 'Rua de teste, 123, São Paulo, SP',
        street: 'Rua de teste',
        number: '123',
        city: 'São Paulo',
        state: 'SP',
        confidence: 1,
        validation: ValidationStatus.confirmed,
      ),
      scannedAt: DateTime.utc(2026, 12, 2),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'car diagram announces front-to-rear orientation without hiding compartment actions',
    (tester) async {
      tester.view.physicalSize = const Size(400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final semantics = tester.ensureSemantics();

      SharedPreferences.setMockInitialValues({
        'load_vehicle_type': VehicleType.car.name,
      });
      final state = AppState(
        store: _CarDiagramSemanticsStore([_package()]),
      );
      await state.init();

      await tester.pumpWidget(
        MaterialApp(home: LoadScreen(state: state)),
      );
      await tester.pumpAndSettle();

      final diagram = find.byKey(const ValueKey('car-load-diagram'));
      expect(diagram, findsOneWidget);
      final diagramData = tester.getSemantics(diagram).getSemanticsData();
      expect(diagramData.hasFlag(SemanticsFlag.isImage), isTrue);
      expect(
        diagramData.label,
        'Carro visto de cima. A frente fica na parte superior, o para-brisa indica a dianteira e o porta-malas fica na traseira.',
      );

      // The four seat quadrants now identify their real passenger position,
      // while the trunk is clearly separated as the luggage compartment.
      expect(find.text('MOTORISTA'), findsOneWidget);
      expect(find.text('PASSAGEIRO'), findsOneWidget);
      expect(find.text('BANCO TRASEIRO'), findsNWidgets(2));
      expect(find.text('BAGAGEM'), findsOneWidget);

      // The diagram description is an additional image node. It must not
      // absorb the independently actionable compartment semantics.
      final frontLeft = find.byKey(
        const ValueKey('load-zone-assignment-Frente esquerda'),
      );
      await tester.ensureVisible(frontLeft);
      await tester.pumpAndSettle();
      expect(frontLeft, findsOneWidget);
      final compartmentData =
          tester.getSemantics(frontLeft).getSemanticsData();
      expect(compartmentData.hasAction(SemanticsAction.tap), isTrue);
      expect(compartmentData.label, contains('Compartimento FRENTE E'));

      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      state.dispose();
      semantics.dispose();
    },
  );
}
