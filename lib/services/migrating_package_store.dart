import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../domain/models.dart';
import 'package_store.dart';

/// Uses [primary] for all new data while importing an existing legacy store
/// once when the primary database is still empty.
///
/// Legacy data is deliberately kept after migration. That makes the first
/// rollout recoverable: an older app build can still read the previous data
/// until we explicitly retire the legacy store in a later version.
class MigratingPackageStore implements PackageStore {
  final PackageStore primary;
  final PackageStore legacy;
  bool _migrationChecked=false;
  Future<void>? _migrationInProgress;

  static const _pendingMigrationKey='package_store_migration_pending_v1';

  MigratingPackageStore({required this.primary,required this.legacy});

  /// Clears a primary snapshot that was written by an unverified migration.
  /// The legacy store remains untouched and is still the recovery source.
  Future<void> _resetUnverifiedPrimary() async {
    Object? clearError;
    try {
      await primary.clear();
    } catch(error) {
      // Some stores can report an error after partially or fully clearing.
      // Verify the actual state before deciding whether a fallback is needed.
      clearError=error;
    }

    try {
      var packages=await primary.load();
      var optimized=await primary.loadRouteOptimized();
      if(packages.isNotEmpty||optimized){
        // Fallback for stores whose clear failed before changing anything.
        await primary.save(const [],routeOptimized:false);
        packages=await primary.load();
        optimized=await primary.loadRouteOptimized();
      }
      if(packages.isNotEmpty||optimized){
        throw StateError('Primary store still contains unverified migration data.');
      }
    }catch(error){
      throw StateError(
        'Could not reset unverified primary package data. '
        'Clear error: $clearError. Verification error: $error',
      );
    }
  }

  Future<void> _ensureMigrated() {
    if(_migrationChecked)return Future<void>.value();
    final inProgress=_migrationInProgress;
    if(inProgress!=null)return inProgress;

    // load(), loadRouteOptimized(), save(), and clear() may be called together
    // during startup. Share one migration attempt so two readers cannot race
    // to write, verify, or roll back the same primary snapshot.
    late final Future<void> attempt;
    attempt=_performMigration().whenComplete(() {
      if(identical(_migrationInProgress,attempt)){
        _migrationInProgress=null;
      }
    });
    _migrationInProgress=attempt;
    return attempt;
  }

  Future<void> _performMigration() async {

    final preferences=await SharedPreferences.getInstance();
    // A previous process may have stopped while a migration was only partly
    // verified. Never treat that non-empty primary snapshot as valid.
    if(preferences.getBool(_pendingMigrationKey)==true){
      await _resetUnverifiedPrimary();
    }

    final current=await primary.load();
    final currentOptimized=await primary.loadRouteOptimized();
    // An empty package list can still be a meaningful primary snapshot.
    // Preserve its route metadata instead of importing stale legacy packages.
    if(current.isNotEmpty||currentOptimized){
      _migrationChecked=true;
      return;
    }

    final old=await legacy.load();
    final optimized=await legacy.loadRouteOptimized();

    // Metadata also matters. A route can legitimately have no packages while
    // still carrying state that must survive an application upgrade.
    if(old.isEmpty&&!optimized){
      await preferences.remove(_pendingMigrationKey);
      _migrationChecked=true;
      return;
    }

    // Persist the recovery marker before touching the primary store. If the
    // process is killed, the next startup knows this snapshot is unverified.
    final markerSaved=await preferences.setBool(_pendingMigrationKey,true);
    if(!markerSaved){
      throw StateError('Could not record the package migration recovery marker.');
    }

    try{
      await primary.save(old,routeOptimized:optimized);

      // Do not silently abandon the rollback copy if the primary store did not
      // persist exactly what was requested. A failed verification can be retried
      // on the next call because the recovery marker remains set.
      final migrated=await primary.load();
      final migratedOptimized=await primary.loadRouteOptimized();
      // Matching IDs and order is not enough: migration must preserve every
      // field, including custom compartment labels, tracking data, address
      // details, delivery status, and completion history.
      final samePackages=migrated.length==old.length&&
          jsonEncode(migrated.map((package)=>package.toJson()).toList())==
          jsonEncode(old.map((package)=>package.toJson()).toList());
      if(!samePackages||migratedOptimized!=optimized){
        throw StateError('Legacy package migration could not be verified.');
      }

      final markerRemoved=await preferences.remove(_pendingMigrationKey);
      if(!markerRemoved){
        throw StateError('Could not finalize the package migration recovery marker.');
      }
      _migrationChecked=true;
    }catch(error,stackTrace){
      // The primary was empty before this migration. Remove any partial or
      // lossy snapshot so a later read cannot mistake it for valid new data.
      // If rollback itself fails, the persistent marker forces the next
      // process to retry cleanup before inspecting the primary store.
      try{
        await _resetUnverifiedPrimary();
      }catch(rollbackError){
        Error.throwWithStackTrace(
          StateError(
            'Legacy package migration failed: $error. '
            'The recovery marker remains set, but primary rollback could not '
            'be confirmed: $rollbackError',
          ),
          stackTrace,
        );
      }
      Error.throwWithStackTrace(error,stackTrace);
    }
  }

  @override
  Future<List<DeliveryPackage>> load() async {
    await _ensureMigrated();
    return primary.load();
  }

  @override
  Future<bool> loadRouteOptimized() async {
    await _ensureMigrated();
    return primary.loadRouteOptimized();
  }

  @override
  Future<void> save(List<DeliveryPackage> packages,{bool? routeOptimized}) async {
    await _ensureMigrated();
    await primary.save(packages,routeOptimized:routeOptimized);
  }

  @override
  Future<void> clear() async {
    // Clear must observe the same migrated snapshot that load() would expose.
    // Otherwise a failed legacy clear could restore data into an empty primary
    // store and have that stale route imported again on the next startup.
    await _ensureMigrated();
    // Clearing two independent stores is not a single atomic transaction.
    // Keep a snapshot of both before deleting either one: if the second clear
    // fails after the primary has already been emptied, the next startup must
    // not migrate the old route back from the legacy copy.
    final primaryPackages=await primary.load();
    final primaryOptimized=await primary.loadRouteOptimized();
    final legacyPackages=await legacy.load();
    final legacyOptimized=await legacy.loadRouteOptimized();

    try{
      await primary.clear();
      await legacy.clear();
      _migrationChecked=true;
    }catch(error,stackTrace){
      Object? primaryRollbackError;
      Object? legacyRollbackError;

      try{
        await primary.save(primaryPackages,routeOptimized:primaryOptimized);
      }catch(rollbackError){
        primaryRollbackError=rollbackError;
      }

      try{
        await legacy.save(legacyPackages,routeOptimized:legacyOptimized);
      }catch(rollbackError){
        legacyRollbackError=rollbackError;
      }

      // Re-check migration on the next read. If restoring the primary failed
      // but the legacy rollback succeeded, migration can still recover the data.
      _migrationChecked=false;

      if(primaryRollbackError!=null||legacyRollbackError!=null){
        final failures=<String>[
          if(primaryRollbackError!=null)
            'primary rollback failed: $primaryRollbackError',
          if(legacyRollbackError!=null)
            'legacy rollback failed: $legacyRollbackError',
        ];
        Error.throwWithStackTrace(
          StateError(
            'Package store clear failed: $error. '
            'Rollback was incomplete: ${failures.join('; ')}',
          ),
          stackTrace,
        );
      }

      Error.throwWithStackTrace(error,stackTrace);
    }
  }
}
