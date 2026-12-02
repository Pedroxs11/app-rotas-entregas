import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:app_rotas_entregas/app_state.dart';
import 'package:app_rotas_entregas/domain/models.dart';
import 'package:app_rotas_entregas/screens/load_screen.dart';
import 'package:app_rotas_entregas/services/package_store.dart';

class _PackageChipSemanticsStore implements PackageStore {
  _PackageChipSemanticsStore(this.items);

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

class _VehicleScenario {
  const _VehicleScenario(this.vehicle, this.zone);

  final VehicleType vehicle;
  final String zone;
}

const _scenarios = <_VehicleScenario>[
  _VehicleScenario(VehicleType.car, 'Porta-malas'),
  _VehicleScenario(VehicleType.motorcycle, 'Baú traseiro'),
];

DeliveryPackage _package(String zone) => DeliveryPackage(
      id: 'accessible-chip-$zone',
      scanNumber: 1,
      trackingCode: 'BR123456789',
      recipient: 'Ana Souza',
      physicalZone: zone,
      address: AddressData(
        raw: 'Rua das Flores, 123, São Paulo, SP',
        street: 'Rua das Flores',
        number: '123',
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
    'assigned package chips announce recipient, tracking and address for car and motorcycle',
    (tester) async {
      final semantics = tester.ensureSemantics();

      tester.view.physicalSize = const Size(400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      for (final scenario in _scenarios) {
        SharedPreferences.setMockInitialValues({
          'load_vehicle_type': scenario.vehicle.name,
        });
        final package = _package(scenario.zone);
        final state = AppState(
          store: _PackageChipSemanticsStore([package]),
        );
        await state.init();

        await tester.pumpWidget(
          MaterialApp(home: LoadScreen(state: state)),
        );
        await tester.pumpAndSettle();

        final chipKey = find.byKey(
          ValueKey('load-zone-package-${package.id}'),
        );
        expect(chipKey, findsOneWidget);

        final chip = find.byType(InputChip);
        expect(chip, findsOneWidget);
        // The compartment diagram is inside a scrollable. Bring the chip into
        // the visible viewport before querying the exposed semantics tree.
        await tester.ensureVisible(chipKey);
        await tester.pumpAndSettle();

        final chipNode = find.bySemanticsLabel(
          RegExp('Pacote 01.*Destinatário Ana Souza.*Código de rastreio BR123456789'),
        );
        expect(chipNode, findsOneWidget);
        var data = tester.getSemantics(chipNode).getSemanticsData();
        expect(data.label, contains('Pacote 01'));
        expect(data.label, contains('Destinatário Ana Souza'));
        expect(data.label, contains('Código de rastreio BR123456789'));
        expect(
          data.label,
          contains('Endereço Rua das Flores, 123, São Paulo, SP'),
        );
        expect(
          data.hint,
          'Toque para selecionar ou desmarcar este pacote.',
        );
        expect(data.hasAction(SemanticsAction.tap), isTrue);
        expect(data.hasFlag(SemanticsFlag.isButton), isTrue);
        expect(data.hasFlag(SemanticsFlag.isSelected), isFalse);

        await tester.tap(chip);
        await tester.pumpAndSettle();

        data = tester.getSemantics(chipNode).getSemanticsData();
        expect(data.hasFlag(SemanticsFlag.isSelected), isTrue);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        state.dispose();
      }
      // Dispose before the test binding verifies semantics handles.
      semantics.dispose();
    },
  );
}
