import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:app_rotas_entregas/app_state.dart';
import 'package:app_rotas_entregas/domain/models.dart';
import 'package:app_rotas_entregas/screens/load_screen.dart';
import 'package:app_rotas_entregas/services/package_store.dart';

class _LargeSearchStore implements PackageStore {
  _LargeSearchStore(this.items);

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

DeliveryPackage _largeSearchPackage(
  int number, {
  String? physicalZone,
}) => DeliveryPackage(
      id: 'large-search-$number',
      scanNumber: number,
      physicalZone: physicalZone,
      trackingCode: number == 1000 ? 'BR-TRACK-FIM-1000' : 'BR-TRACK-$number',
      recipient: number == 1000 ? 'João Último' : 'Destinatário $number',
      address: AddressData(
        raw: 'Rua das Entregas, $number',
        street: 'Rua das Entregas',
        number: '$number',
        city: 'São Paulo',
        state: 'SP',
        confidence: 1,
        validation: ValidationStatus.confirmed,
      ),
      scannedAt: DateTime.utc(2026, 11, 26).add(Duration(minutes: number)),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'search finds the last package in a 1000-package car and motorcycle load',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      for (final vehicle in VehicleType.values) {
        SharedPreferences.setMockInitialValues({
          'load_vehicle_type': vehicle.name,
        });
        final state = AppState(
          store: _LargeSearchStore(
            List.generate(1000, (index) => _largeSearchPackage(index + 1)),
          ),
        );
        await state.init();

        await tester.pumpWidget(
          MaterialApp(home: LoadScreen(state: state)),
        );
        await tester.pumpAndSettle();

        // The match is deliberately at the end of the 1000-package route and
        // differs by accents and punctuation from the stored recipient name.
        await tester.enterText(find.byType(TextField), 'joao-ultimo');
        await tester.pumpAndSettle();

        // The package list is lazy and sits below the vehicle diagram. Scroll
        // to the filtered row before asserting that the end-of-route match is
        // mounted in the viewport.
        final scrollable = find
            .descendant(
              of: find.byType(CustomScrollView),
              matching: find.byType(Scrollable),
            )
            .first;
        await tester.scrollUntilVisible(
          find.text('Pacote 1000'),
          300,
          scrollable: scrollable,
        );
        await tester.pumpAndSettle();

        expect(find.text('Pacote 1000'), findsOneWidget);
        expect(
          find.text('Nenhum pacote encontrado para essa busca.'),
          findsNothing,
        );

        // The same last package must also be discoverable by its tracking
        // code and by the compact scan-code notation used by drivers.
        for (final query in [
          'br-track-fim-1000',
          'p1000',
          'joa\u0303o-ultimo',
        ]) {
          // Return to the search field before changing the query, just as a
          // driver would on the phone after scrolling down to the result row.
          await Scrollable.ensureVisible(
            tester.element(find.byType(TextField)),
            alignment: 0,
            duration: Duration.zero,
          );
          await tester.pumpAndSettle();
          await tester.enterText(find.byType(TextField), query);
          await tester.pumpAndSettle();

          // Filtering can move the matching row outside the current lazy-list
          // viewport. Bring it into view before asserting the rendered result.
          await tester.scrollUntilVisible(
            find.text('Pacote 1000'),
            300,
            scrollable: scrollable,
          );
          await tester.pumpAndSettle();

          expect(
            find.text('Pacote 1000'),
            findsOneWidget,
            reason: 'The final package must match the search "$query".',
          );
          expect(
            find.text('Nenhum pacote encontrado para essa busca.'),
            findsNothing,
          );
          expect(tester.takeException(), isNull);
        }

        // Numeric package identifiers should remain searchable when a driver
        // enters additional leading zeroes (P1, P01, and P0001 are equivalent).
        await Scrollable.ensureVisible(
          tester.element(find.byType(TextField)),
          alignment: 0,
          duration: Duration.zero,
        );
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), 'p0001');
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.text('Pacote 01'),
          300,
          scrollable: scrollable,
        );
        await tester.pumpAndSettle();
        expect(find.text('Pacote 01'), findsOneWidget);
        expect(
          find.text('Nenhum pacote encontrado para essa busca.'),
          findsNothing,
        );
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        state.dispose();
      }
    },
  );

  testWidgets(
    'search feedback recognizes a matching package already assigned to the active vehicle',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      for (final vehicle in VehicleType.values) {
        final assignedZone = vehicle == VehicleType.car
            ? AppState.carPhysicalZones.first
            : AppState.motorcyclePhysicalZones.first;
        SharedPreferences.setMockInitialValues({
          'load_vehicle_type': vehicle.name,
        });
        final state = AppState(
          store: _LargeSearchStore(
            List.generate(
              1000,
              (index) => _largeSearchPackage(
                index + 1,
                physicalZone: index == 999 ? assignedZone : null,
              ),
            ),
          ),
        );
        await state.init();

        await tester.pumpWidget(
          MaterialApp(home: LoadScreen(state: state)),
        );
        await tester.pumpAndSettle();

        await tester.enterText(find.byType(TextField), 'joa\u0303o-ultimo');
        await tester.pumpAndSettle();

        expect(
          find.text(
            'O pacote encontrado já está posicionado em um compartimento.',
          ),
          findsOneWidget,
          reason:
              'The search feedback must recognize packages assigned in ${vehicle.name}.',
        );
        expect(
          find.text('Nenhum pacote encontrado para essa busca.'),
          findsNothing,
        );
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        state.dispose();
      }
    },
  );

  testWidgets(
    'search index refreshes after recipient, tracking code, and address edits',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      SharedPreferences.setMockInitialValues({'load_vehicle_type': 'car'});
      final state = AppState(
        store: _LargeSearchStore([
          _largeSearchPackage(1),
          _largeSearchPackage(2),
        ]),
      );
      await state.init();

      await tester.pumpWidget(
        MaterialApp(home: LoadScreen(state: state)),
      );
      await tester.pumpAndSettle();

      // This first miss populates the per-package search cache.
      await tester.enterText(find.byType(TextField), 'joao-alterado');
      await tester.pumpAndSettle();
      expect(
        find.text('Nenhum pacote encontrado para essa busca.'),
        findsOneWidget,
      );

      final updatedAddress = AddressData(
        raw: 'Rua Nova, 200',
        street: 'Rua Nova',
        number: '200',
        city: 'Campinas',
        state: 'SP',
        confidence: 1,
        validation: ValidationStatus.confirmed,
      );
      // Change only the immutable AddressData instance first. This isolates
      // address-identity invalidation from recipient and tracking-code edits.
      await state.update(
        1,
        state.packages[1].copyWith(address: updatedAddress),
      );

      // In the app, the route host rebuilds when AppState notifies listeners.
      // This test mounts LoadScreen directly, so refresh the same widget tree
      // explicitly while retaining its State and the populated search cache.
      await tester.pumpWidget(
        MaterialApp(home: LoadScreen(state: state)),
      );
      await tester.pumpAndSettle();

      final scrollable = find
          .descendant(
            of: find.byType(CustomScrollView),
            matching: find.byType(Scrollable),
          )
          .first;

      await tester.enterText(find.byType(TextField), 'rua-nova');
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Pacote 02'),
        200,
        scrollable: scrollable,
      );
      await tester.pumpAndSettle();
      expect(
        find.text('Pacote 02'),
        findsOneWidget,
        reason: 'Replacing only AddressData must refresh the cached address index.',
      );
      expect(
        find.text('Nenhum pacote encontrado para essa busca.'),
        findsNothing,
      );

      await state.update(
        1,
        state.packages[1].copyWith(recipient: 'João Alterado'),
      );
      await tester.pumpWidget(
        MaterialApp(home: LoadScreen(state: state)),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'joao-alterado');
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Pacote 02'),
        200,
        scrollable: scrollable,
      );
      await tester.pumpAndSettle();
      expect(find.text('Pacote 02'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await state.update(
        1,
        state.packages[1].copyWith(trackingCode: 'BR-NOVO-TRACK'),
      );
      await tester.pumpWidget(
        MaterialApp(home: LoadScreen(state: state)),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'br-novo-track');
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Pacote 02'),
        200,
        scrollable: scrollable,
      );
      await tester.pumpAndSettle();
      expect(
        find.text('Pacote 02'),
        findsOneWidget,
        reason: 'The updated tracking code must refresh its search index.',
      );
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      state.dispose();
    },
  );

}
