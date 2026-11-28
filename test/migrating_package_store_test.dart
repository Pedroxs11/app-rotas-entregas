import 'dart:async';

import 'package:app_rotas_entregas/app_state.dart';
import 'package:app_rotas_entregas/domain/models.dart';
import 'package:app_rotas_entregas/services/migrating_package_store.dart';
import 'package:app_rotas_entregas/services/package_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class FakeStore implements PackageStore {
  List<DeliveryPackage> packages;
  bool optimized;
  bool failNextSave;
  bool corruptNextSave;
  bool alterNextSave;
  bool failNextEmptySave;
  bool failClearBeforeMutation;
  bool failClearAfterMutation;
  int saves=0;
  int clears=0;
  final Duration loadDelay;
  Completer<void>? nextSaveGate;
  Completer<void>? saveStarted;

  FakeStore({
    List<DeliveryPackage>? packages,
    this.optimized=false,
    this.failNextSave=false,
    this.corruptNextSave=false,
    this.alterNextSave=false,
    this.failNextEmptySave=false,
    this.failClearBeforeMutation=false,
    this.failClearAfterMutation=false,
    this.loadDelay=Duration.zero,
  }):packages=[...?packages];

  @override
  Future<List<DeliveryPackage>> load() async {
    if(loadDelay>Duration.zero)await Future<void>.delayed(loadDelay);
    return [...packages];
  }

  @override
  Future<bool> loadRouteOptimized() async=>optimized;

  @override
  Future<void> save(List<DeliveryPackage> value,{bool? routeOptimized}) async {
    saves++;
    final gate=nextSaveGate;
    if(gate!=null){
      nextSaveGate=null;
      final started=saveStarted;
      if(started!=null&&!started.isCompleted)started.complete();
      await gate.future;
    }
    if(failNextEmptySave&&value.isEmpty){
      failNextEmptySave=false;
      throw StateError('simulated empty snapshot rollback failure');
    }
    if(failNextSave){
      failNextSave=false;
      throw StateError('simulated write failure');
    }
    if(corruptNextSave&&value.isNotEmpty){
      packages=[value.last];
    }else if(alterNextSave&&value.isNotEmpty){
      // Keep IDs and ordering intact while simulating a lossy migration of a
      // package field such as its custom compartment label.
      packages=[value.first.copyWith(clearPhysicalZone:true),...value.skip(1)];
    }else{
      packages=[...value];
    }
    corruptNextSave=false;
    alterNextSave=false;
    if(routeOptimized!=null)optimized=routeOptimized;
  }

  @override
  Future<void> clear() async {
    clears++;
    if(failClearBeforeMutation){
      failClearBeforeMutation=false;
      throw StateError('simulated clear failure before mutation');
    }
    packages=[];
    optimized=false;
    if(failClearAfterMutation){
      failClearAfterMutation=false;
      throw StateError('simulated clear failure after mutation');
    }
  }
}

DeliveryPackage pkg(String id,int scan)=>DeliveryPackage(
  id:id,
  scanNumber:scan,
  address:AddressData(
    raw:'Rua $scan',
    street:'Rua',
    number:'$scan',
    city:'São Paulo',
    state:'SP',
    confidence:1,
    validation:ValidationStatus.confirmed,
  ),
  scannedAt:DateTime.utc(2026,9,12,10,scan),
);

void main(){
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('copies legacy packages in exact order with route metadata',() async {
    final primary=FakeStore();
    final legacy=FakeStore(packages:[pkg('a',1),pkg('b',2),pkg('c',3)],optimized:true);
    final store=MigratingPackageStore(primary:primary,legacy:legacy);

    final loaded=await store.load();

    expect(loaded.map((p)=>p.id),['a','b','c']);
    expect(await store.loadRouteOptimized(),isTrue);
    expect(primary.saves,1);
    expect(legacy.packages,hasLength(3));
  });

  test('concurrent initial reads share a single legacy migration',() async {
    final primary=FakeStore(loadDelay:const Duration(milliseconds:10));
    final legacy=FakeStore(packages:[pkg('a',1),pkg('b',2)],optimized:true);
    final store=MigratingPackageStore(primary:primary,legacy:legacy);

    // App startup can request packages and route metadata at the same time.
    final firstLoad=store.load();
    final secondLoad=store.load();
    final optimizedLoad=store.loadRouteOptimized();

    final loaded=await Future.wait([firstLoad,secondLoad]);
    expect(
      loaded.map((packages)=>packages.map((p)=>p.id).toList()).toList(),
      [['a','b'],['a','b']],
    );
    expect(await optimizedLoad,isTrue);
    expect(primary.saves,1);
  });

  test('existing primary data wins over stale legacy data',() async {
    final primary=FakeStore(packages:[pkg('new',1)],optimized:false);
    final legacy=FakeStore(packages:[pkg('old',2)],optimized:true);
    final store=MigratingPackageStore(primary:primary,legacy:legacy);

    expect((await store.load()).single.id,'new');
    expect(primary.saves,0);
  });

  test('empty optimized primary state wins over stale legacy packages',() async {
    final primary=FakeStore(optimized:true);
    final legacy=FakeStore(packages:[pkg('stale-legacy',1)],optimized:false);
    final store=MigratingPackageStore(primary:primary,legacy:legacy);

    // An empty but optimized primary route is intentional state, not an
    // uninitialized database. Old legacy packages must not resurrect.
    expect(await store.load(),isEmpty);
    expect(await store.loadRouteOptimized(),isTrue);
    expect(primary.saves,0);
    expect(legacy.packages.single.id,'stale-legacy');
  });

  test('migrates route metadata even when legacy package list is empty',() async {
    final primary=FakeStore();
    final legacy=FakeStore(optimized:true);
    final store=MigratingPackageStore(primary:primary,legacy:legacy);

    expect(await store.load(),isEmpty);
    expect(await store.loadRouteOptimized(),isTrue);
    expect(primary.saves,1);
  });

  test('failed primary write keeps legacy intact and migration can retry',() async {
    final primary=FakeStore(failNextSave:true);
    final legacy=FakeStore(packages:[pkg('safe',1)],optimized:true);
    final store=MigratingPackageStore(primary:primary,legacy:legacy);

    await expectLater(store.load(),throwsStateError);
    expect(legacy.packages.single.id,'safe');

    expect((await store.load()).single.id,'safe');
    expect(primary.saves,2);
  });

  test('verification rejects corrupted primary migration',() async {
    final primary=FakeStore(corruptNextSave:true);
    final legacy=FakeStore(packages:[pkg('a',1),pkg('b',2)],optimized:true);
    final store=MigratingPackageStore(primary:primary,legacy:legacy);

    await expectLater(store.load(),throwsStateError);
    expect(legacy.packages.map((p)=>p.id),['a','b']);
  });

  test('verification rejects lossy package fields and resets the unverified primary snapshot',() async {
    final original=pkg('custom-label',1).copyWith(
      physicalZone:'Etiqueta: frágil',
      trackingCode:'TRACK-001',
      recipient:'Maria',
      status:DeliveryStatus.delivered,
      completedAt:DateTime.utc(2026,11,28,12),
    );
    final primary=FakeStore(alterNextSave:true);
    final legacy=FakeStore(packages:[original],optimized:true);
    final store=MigratingPackageStore(primary:primary,legacy:legacy);

    await expectLater(store.load(),throwsStateError);
    expect(primary.packages,isEmpty);
    expect(primary.optimized,isFalse);
    expect(legacy.packages.single.toJson(),original.toJson());

    // The legacy copy remains authoritative until the complete payload can
    // be copied and verified on a subsequent attempt.
    final recovered=await store.load();
    expect(recovered.single.toJson(),original.toJson());
    expect(await store.loadRouteOptimized(),isTrue);
    expect(primary.saves,2);
  });

  test('pending migration marker forces recovery after restart when rollback initially fails',() async {
    final original=pkg('restart-recovery',1).copyWith(
      physicalZone:'Etiqueta: frágil',
      trackingCode:'TRACK-RESTART',
      recipient:'João',
    );
    final primary=FakeStore(
      alterNextSave:true,
      failClearBeforeMutation:true,
      failNextEmptySave:true,
    );
    final legacy=FakeStore(packages:[original],optimized:true);
    final firstStore=MigratingPackageStore(primary:primary,legacy:legacy);

    await expectLater(firstStore.load(),throwsStateError);
    expect(primary.packages.single.physicalZone,isNull);
    expect(legacy.packages.single.toJson(),original.toJson());

    // Simulate a new application process. The persisted marker must cause
    // cleanup before a non-empty but unverified primary snapshot is accepted.
    final reopenedStore=MigratingPackageStore(primary:primary,legacy:legacy);
    final recovered=await reopenedStore.load();
    expect(recovered.single.toJson(),original.toJson());
    expect(await reopenedStore.loadRouteOptimized(),isTrue);
    expect(primary.saves,3);
  });

  test('interrupted clear finishes before stale legacy packages can be imported',() async {
    // Simulate process termination after the primary was cleared but before
    // the legacy store was touched. The durable marker must finish the clear.
    SharedPreferences.setMockInitialValues({
      'package_store_clear_pending_v1':true,
    });
    final primary=FakeStore();
    final legacy=FakeStore(
      packages:[pkg('stale-after-interrupted-clear',1)],
      optimized:true,
    );
    final store=MigratingPackageStore(primary:primary,legacy:legacy);

    expect(await store.load(),isEmpty);
    expect(await store.loadRouteOptimized(),isFalse);
    expect(primary.clears,1);
    expect(legacy.clears,1);
    expect(primary.saves,0);
    expect(legacy.packages,isEmpty);
    expect(legacy.optimized,isFalse);

    final preferences=await SharedPreferences.getInstance();
    expect(preferences.getBool('package_store_clear_pending_v1'),isNull);
  });

  test('concurrent save and clear are serialized in invocation order',() async {
    SharedPreferences.setMockInitialValues({});
    final primary=FakeStore();
    final legacy=FakeStore();
    final gate=Completer<void>();
    final started=Completer<void>();
    primary.nextSaveGate=gate;
    primary.saveStarted=started;
    final store=MigratingPackageStore(primary:primary,legacy:legacy);

    // Hold the first write after migration has completed, then request a clear.
    // The clear must wait; otherwise it can empty the stores before this delayed
    // save finishes and the newly saved package would reappear after clear.
    final saving=store.save([pkg('save-before-clear',1)],routeOptimized:true);
    await started.future;
    final clearing=store.clear();

    expect(primary.packages,isEmpty);
    gate.complete();
    await Future.wait([saving,clearing]);

    expect(await store.load(),isEmpty);
    expect(await store.loadRouteOptimized(),isFalse);
    expect(primary.packages,isEmpty);
    expect(primary.optimized,isFalse);
    expect(legacy.packages,isEmpty);
    expect(legacy.optimized,isFalse);
  });

  test('clear removes both stores and prevents legacy resurrection',() async {
    final primary=FakeStore(packages:[pkg('new',1)],optimized:true);
    final legacy=FakeStore(packages:[pkg('old',2)],optimized:true);
    final store=MigratingPackageStore(primary:primary,legacy:legacy);

    await store.clear();

    expect(primary.clears,1);
    expect(legacy.clears,1);
    expect(await store.load(),isEmpty);
    expect(await store.loadRouteOptimized(),isFalse);
  });

  test('clear migrates legacy data before snapshot so rollback cannot resurrect the route',() async {
    final primary=FakeStore();
    final legacy=FakeStore(
      packages:[pkg('legacy-only',1)],
      optimized:true,
      failClearAfterMutation:true,
    );
    final store=MigratingPackageStore(primary:primary,legacy:legacy);

    await expectLater(store.clear(),throwsStateError);

    // clear() must snapshot the same logical state that load() would expose,
    // even when the primary database had not been migrated yet.
    expect(primary.packages.map((p)=>p.id),['legacy-only']);
    expect(primary.optimized,isTrue);
    expect(legacy.packages.map((p)=>p.id),['legacy-only']);
    expect(legacy.optimized,isTrue);

    expect((await store.load()).map((p)=>p.id),['legacy-only']);
    expect(await store.loadRouteOptimized(),isTrue);
  });

  test('failed legacy clear before mutation restores primary and does not resurrect stale legacy data',() async {
    final primary=FakeStore(packages:[pkg('current',1)],optimized:true);
    final legacy=FakeStore(
      packages:[pkg('legacy',2)],
      optimized:true,
      failClearBeforeMutation:true,
    );
    final store=MigratingPackageStore(primary:primary,legacy:legacy);

    await expectLater(store.clear(),throwsStateError);

    expect(primary.packages.map((p)=>p.id),['current']);
    expect(primary.optimized,isTrue);
    expect(legacy.packages.map((p)=>p.id),['legacy']);
    expect(legacy.optimized,isTrue);

    // The failed clear must not leave an empty primary that causes stale
    // legacy data to be imported on the next app startup.
    expect((await store.load()).map((p)=>p.id),['current']);
    expect(await store.loadRouteOptimized(),isTrue);
  });

  test('AppState clear restores the visible route when legacy clear fails',() async {
    SharedPreferences.setMockInitialValues({});
    final primary=FakeStore(packages:[pkg('current',1)],optimized:true);
    final legacy=FakeStore(
      packages:[pkg('legacy',2)],
      optimized:true,
      failClearAfterMutation:true,
    );
    final store=MigratingPackageStore(primary:primary,legacy:legacy);
    final state=AppState(store:store);
    await state.init();

    await expectLater(state.clear(),throwsStateError);

    expect(state.packages.map((p)=>p.id),['current']);
    expect(state.routeOptimized,isTrue);
    expect(primary.packages.map((p)=>p.id),['current']);
    expect(legacy.packages.map((p)=>p.id),['legacy']);

    final reopened=AppState(store:store);
    await reopened.init();
    expect(reopened.packages.map((p)=>p.id),['current']);
    expect(reopened.routeOptimized,isTrue);
  });

  test('failed legacy clear after partial mutation restores both package snapshots',() async {
    final primary=FakeStore(packages:[pkg('current',1)],optimized:true);
    final legacy=FakeStore(
      packages:[pkg('legacy',2)],
      optimized:true,
      failClearAfterMutation:true,
    );
    final store=MigratingPackageStore(primary:primary,legacy:legacy);

    await expectLater(store.clear(),throwsStateError);

    expect(primary.packages.map((p)=>p.id),['current']);
    expect(primary.optimized,isTrue);
    expect(legacy.packages.map((p)=>p.id),['legacy']);
    expect(legacy.optimized,isTrue);
  });
}
