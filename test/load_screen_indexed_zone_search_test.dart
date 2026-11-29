import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:app_rotas_entregas/app_state.dart';
import 'package:app_rotas_entregas/domain/models.dart';
import 'package:app_rotas_entregas/screens/load_screen.dart';
import 'package:app_rotas_entregas/services/package_store.dart';

class _IndexedZoneStore implements PackageStore {
  _IndexedZoneStore(this.items);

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

class _VehicleZoneScenario {
  const _VehicleZoneScenario({
    required this.vehicle,
    required this.firstZone,
    required this.firstLabel,
    required this.secondZone,
    required this.secondLabel,
  });

  final VehicleType vehicle;
  final String firstZone;
  final String firstLabel;
  final String secondZone;
  final String secondLabel;
}

DeliveryPackage _package(int number, String street) => DeliveryPackage(
      id: 'indexed-zone-$number',
      scanNumber: number,
      trackingCode: number == 1
          ? 'BR-TRACK-ALFA-01'
          : number == 7
              ? 'BR-TRACK-BETA-07'
              : null,
      recipient: number == 1
          ? 'Maria Oliveira'
          : number == 7
              ? 'João Santos'
              : null,
      address: AddressData(
        raw: '$street, $number',
        street: street,
        number: '$number',
        city: 'São Paulo',
        state: 'SP',
        confidence: 1,
        validation: ValidationStatus.confirmed,
      ),
      scannedAt: DateTime.utc(2026, 11, 24).add(Duration(minutes: number)),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'indexed compartment groups keep search counts isolated for car and motorcycle',
    (tester) async {
      tester.view.physicalSize = const Size(360, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const scenarios = <_VehicleZoneScenario>[
        _VehicleZoneScenario(
          vehicle: VehicleType.car,
          firstZone: 'Porta-malas',
          firstLabel: 'PORTA-MALAS',
          secondZone: 'Frente esquerda',
          secondLabel: 'FRENTE E',
        ),
        _VehicleZoneScenario(
          vehicle: VehicleType.motorcycle,
          firstZone: 'Bolsa lateral esquerda',
          firstLabel: 'BOLSA ESQUERDA',
          secondZone: 'Bolsa lateral direita',
          secondLabel: 'BOLSA DIREITA',
        ),
      ];

      final semantics = tester.ensureSemantics();

      for (final scenario in scenarios) {
        SharedPreferences.setMockInitialValues({
          'load_vehicle_type': scenario.vehicle.name,
        });

        final packages = [
          for (var number = 1; number <= 6; number++)
            _package(number, 'Rua Alfa'),
          for (var number = 7; number <= 12; number++)
            _package(number, 'Rua Beta'),
        ];
        final state = AppState(store: _IndexedZoneStore(packages));
        await state.init();
        await state.setPhysicalZones(
          packages.take(6).map((package) => package.id).toSet(),
          scenario.firstZone,
        );
        await state.setPhysicalZones(
          packages.skip(6).map((package) => package.id).toSet(),
          scenario.secondZone,
        );

        await tester.pumpWidget(
          MaterialApp(home: LoadScreen(state: state)),
        );
        await tester.pumpAndSettle();

        Finder compartment(String label) => find
            .ancestor(
              of: find.text(label),
              matching: find.byType(InkWell),
            )
            .first;

        final firstCompartment = compartment(scenario.firstLabel);
        final secondCompartment = compartment(scenario.secondLabel);

        await tester.enterText(find.byType(TextField), 'alfa');
        await tester.pumpAndSettle();

        expect(
          find.descendant(
            of: firstCompartment,
            matching: find.text('6/6'),
          ),
          findsOneWidget,
          reason: 'The first vehicle compartment must keep all six Alfa matches.',
        );
        expect(
          find.descendant(
            of: secondCompartment,
            matching: find.text('0/6'),
          ),
          findsOneWidget,
          reason: 'The second vehicle compartment must not inherit another zone\'s search matches.',
        );
        expect(
          find.descendant(
            of: secondCompartment,
            matching: find.text('Sem resultados'),
          ),
          findsOneWidget,
        );

        final firstAssignmentSemantics = tester
            .getSemantics(
              find.byKey(ValueKey('load-zone-assignment-${scenario.firstZone}')),
            )
            .getSemanticsData();
        final secondAssignmentSemantics = tester
            .getSemantics(
              find.byKey(ValueKey('load-zone-assignment-${scenario.secondZone}')),
            )
            .getSemanticsData();
        expect(
          firstAssignmentSemantics.label,
          contains('Filtro: 6 de 6 pacotes encontrados.'),
        );
        expect(
          secondAssignmentSemantics.label,
          contains('Filtro: 0 de 6 pacotes encontrados.'),
          reason: 'A screen reader must hear when a compartment has no search matches.',
        );

        await tester.enterText(find.byType(TextField), 'beta');
        await tester.pumpAndSettle();

        expect(
          find.descendant(
            of: firstCompartment,
            matching: find.text('0/6'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: secondCompartment,
            matching: find.text('6/6'),
          ),
          findsOneWidget,
          reason: 'The second vehicle compartment must show only its own Beta matches.',
        );

        final betaFirstSemantics = tester
            .getSemantics(
              find.byKey(ValueKey('load-zone-assignment-${scenario.firstZone}')),
            )
            .getSemanticsData();
        final betaSecondSemantics = tester
            .getSemantics(
              find.byKey(ValueKey('load-zone-assignment-${scenario.secondZone}')),
            )
            .getSemanticsData();
        expect(
          betaFirstSemantics.label,
          contains('Filtro: 0 de 6 pacotes encontrados.'),
        );
        expect(
          betaSecondSemantics.label,
          contains('Filtro: 6 de 6 pacotes encontrados.'),
        );

        // Address matching must ignore accents even though the stored city is
        // "São Paulo". Both physical zones should independently show six hits.
        await tester.enterText(find.byType(TextField), 'sao paulo');
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: firstCompartment,
            matching: find.text('6/6'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: secondCompartment,
            matching: find.text('6/6'),
          ),
          findsOneWidget,
        );

        // Address search accepts punctuation that differs from the stored
        // street/number separators, without mixing the vehicle compartments.
        await tester.enterText(find.byType(TextField), 'rua-alfa-1');
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: firstCompartment,
            matching: find.text('1/6'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: secondCompartment,
            matching: find.text('0/6'),
          ),
          findsOneWidget,
        );

        // Padded scan identifiers remain searchable and must not leak into
        // the other compartment's count.
        await tester.enterText(find.byType(TextField), 'p01');
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: firstCompartment,
            matching: find.text('1/6'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: secondCompartment,
            matching: find.text('0/6'),
          ),
          findsOneWidget,
        );

        // Partial tracking-code fragments are searchable without separators.
        await tester.enterText(find.byType(TextField), 'track-alfa');
        await tester.pumpAndSettle();
        expect(
          find.descendant(of: firstCompartment, matching: find.text('1/6')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: secondCompartment, matching: find.text('0/6')),
          findsOneWidget,
        );

        // Recipient names use the same accent-insensitive search as addresses.
        await tester.enterText(find.byType(TextField), 'joao');
        await tester.pumpAndSettle();
        expect(
          find.descendant(of: firstCompartment, matching: find.text('0/6')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: secondCompartment, matching: find.text('1/6')),
          findsOneWidget,
        );

        // Recipient search also ignores punctuation typed by the driver.
        await tester.enterText(find.byType(TextField), 'joao-santos');
        await tester.pumpAndSettle();
        expect(
          find.descendant(of: firstCompartment, matching: find.text('0/6')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: secondCompartment, matching: find.text('1/6')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        state.dispose();
      }

      semantics.dispose();
    },
  );
}
