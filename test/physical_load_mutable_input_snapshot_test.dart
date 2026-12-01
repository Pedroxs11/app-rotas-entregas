import 'dart:async';

import 'package:app_rotas_entregas/app_state.dart';
import 'package:app_rotas_entregas/domain/models.dart';
import 'package:app_rotas_entregas/services/package_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _QueuedSnapshotStore implements PackageStore {
  _QueuedSnapshotStore(this.items);

  List<DeliveryPackage> items;
  Completer<void>? nextSaveGate;
  Completer<void>? saveStarted;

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
    List<DeliveryPackage> packages, {
    bool? routeOptimized,
  }) async {
    final gate = nextSaveGate;
    if (gate != null) {
      nextSaveGate = null;
      final started = saveStarted;
      if (started != null && !started.isCompleted) started.complete();
      await gate.future;
    }
    items = [...packages];
  }
}

DeliveryPackage _package(int number, {String? zone}) => DeliveryPackage(
      id: 'snapshot-$number',
      scanNumber: number,
      physicalZone: zone,
      status: DeliveryStatus.pending,
      address: AddressData(
        raw: 'Rua da Fila, $number',
        street: 'Rua da Fila',
        number: '$number',
        city: 'São Paulo',
        state: 'SP',
        confidence: 1,
        validation: ValidationStatus.confirmed,
      ),
      scannedAt: DateTime.utc(2026, 11, 30, 10).add(Duration(minutes: number)),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'bulk assignment snapshots package IDs before waiting in the mutation queue',
    () async {
      final store = _QueuedSnapshotStore([
        _package(1),
        _package(2),
        _package(3),
      ]);
      final state = AppState(store: store);
      await state.init();

      final gate = Completer<void>();
      final started = Completer<void>();
      store.nextSaveGate = gate;
      store.saveStarted = started;

      try {
        final firstMutation = state.setPhysicalZone(
          'snapshot-1',
          'Frente esquerda',
        );
        await started.future;

        final mutableIds = <String>{'snapshot-2'};
        final queuedAssignment = state.setPhysicalZones(
          mutableIds,
          'Porta-malas',
        );
        mutableIds
          ..clear()
          ..add('snapshot-3');

        gate.complete();
        await firstMutation;
        await queuedAssignment;

        expect(state.packages[0].physicalZone, 'Frente esquerda');
        expect(state.packages[1].physicalZone, 'Porta-malas');
        expect(
          state.packages[2].physicalZone,
          isNull,
          reason: 'Changing the caller-owned set must not retarget the queued assignment.',
        );
        expect(store.items[1].physicalZone, 'Porta-malas');
        expect(store.items[2].physicalZone, isNull);
      } finally {
        if (!gate.isCompleted) gate.complete();
        state.dispose();
      }
    },
  );

  test(
    'bulk clearing snapshots package IDs before waiting in the mutation queue',
    () async {
      final store = _QueuedSnapshotStore([
        _package(1, zone: 'Porta-malas'),
        _package(2, zone: 'Porta-malas'),
        _package(3),
      ]);
      final state = AppState(store: store);
      await state.init();

      final gate = Completer<void>();
      final started = Completer<void>();
      store.nextSaveGate = gate;
      store.saveStarted = started;

      try {
        final firstMutation = state.setPhysicalZone(
          'snapshot-3',
          'Frente esquerda',
        );
        await started.future;

        final mutableIds = <String>{'snapshot-1'};
        final queuedClearing = state.clearPhysicalZones(mutableIds);
        mutableIds
          ..clear()
          ..add('snapshot-2');

        gate.complete();
        await firstMutation;
        await queuedClearing;

        expect(state.packages[0].physicalZone, isNull);
        expect(state.packages[1].physicalZone, 'Porta-malas');
        expect(state.packages[2].physicalZone, 'Frente esquerda');
        expect(store.items[0].physicalZone, isNull);
        expect(store.items[1].physicalZone, 'Porta-malas');
      } finally {
        if (!gate.isCompleted) gate.complete();
        state.dispose();
      }
    },
  );

  test(
    'compartment configuration snapshots the requested list before waiting in the mutation queue',
    () async {
      final store = _QueuedSnapshotStore([
        _package(1, zone: 'Porta-malas'),
        _package(2),
      ]);
      final state = AppState(store: store);
      await state.init();

      final gate = Completer<void>();
      final started = Completer<void>();
      store.nextSaveGate = gate;
      store.saveStarted = started;

      try {
        final firstMutation = state.setPhysicalZone(
          'snapshot-2',
          'Frente esquerda',
        );
        await started.future;

        final mutableZones = <String>['Frente esquerda'];
        final queuedConfiguration = state.setActivePhysicalZones(mutableZones);
        mutableZones
          ..clear()
          ..add('Porta-malas');

        gate.complete();
        await firstMutation;
        await queuedConfiguration;

        expect(state.activePhysicalZones, ['Frente esquerda']);
        expect(state.packages[0].physicalZone, isNull);
        expect(state.packages[1].physicalZone, 'Frente esquerda');
        expect(store.items[0].physicalZone, isNull);

        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getStringList('load_zones_car'), ['Frente esquerda']);
      } finally {
        if (!gate.isCompleted) gate.complete();
        state.dispose();
      }
    },
  );

  test(
    'package removal snapshots IDs before waiting in the mutation queue',
    () async {
      final store = _QueuedSnapshotStore([
        _package(1),
        _package(2),
        _package(3),
      ]);
      final state = AppState(store: store);
      await state.init();

      final gate = Completer<void>();
      final started = Completer<void>();
      store.nextSaveGate = gate;
      store.saveStarted = started;

      try {
        final firstMutation = state.setPhysicalZone(
          'snapshot-1',
          'Frente esquerda',
        );
        await started.future;

        final mutableIds = <String>{'snapshot-2'};
        final queuedRemoval = state.removePackages(mutableIds);
        mutableIds
          ..clear()
          ..add('snapshot-3');

        gate.complete();
        await firstMutation;
        await queuedRemoval;

        expect(
          state.packages.map((package) => package.id).toList(),
          ['snapshot-1', 'snapshot-3'],
        );
        expect(
          store.items.map((package) => package.id).toList(),
          ['snapshot-1', 'snapshot-3'],
        );
      } finally {
        if (!gate.isCompleted) gate.complete();
        state.dispose();
      }
    },
  );
}
