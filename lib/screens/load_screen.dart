import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import '../app_state.dart';
import '../domain/models.dart';
import 'delivery_screen.dart';

class LoadScreen extends StatefulWidget {
  final AppState state;
  const LoadScreen({super.key,required this.state});
  @override State<LoadScreen> createState()=>_LoadScreenState();
}

class _LoadScreenState extends State<LoadScreen>{
  String? selectedId;
  final Set<String> selectedIds=<String>{};
  // Only rows currently mounted by the lazy list are registered here.
  // This keeps pointer hit-testing proportional to the visible rows, not the full load.
  final Map<String, RenderBox> _mountedTileBoxes = <String, RenderBox>{};
  final Map<String, int> _dragSelectionIndexById = <String, int>{};
  static const int _initialZonePackageCount = 8;
  static const int _zonePackagePageSize = 24;
  final Map<String, int> _visibleZonePackageCount = <String, int>{};
  // Cache bounded by package ID so repeated keystrokes do not normalize every
  // recipient/address again. Entries validate their source fields on access.
  static const int _maxSearchIndexEntries = 4096;
  final Map<String, _LoadPackageSearchIndex> _searchIndexByPackageId =
      <String, _LoadPackageSearchIndex>{};
  ScrollController _scrollController=ScrollController(keepScrollOffset:false);
  GlobalKey _scrollViewportKey=GlobalKey();
  Timer? _autoScrollTimer;
  // Coalesce hit-tests per drag generation. A canceled drag must not block
  // the next pointer session while its stale post-frame callback is pending.
  int? _selectionHitTestScheduledGeneration;
  int _dragSelectionGeneration = 0;
  Offset? _lastSelectionPointer;
  List<DeliveryPackage> _dragSelectionPackages = const [];
  int? _lastSelectionIndex;
  String? _selectionStartPackageId;
  double _autoScrollDirection=0;
  double _autoScrollSpeed=0;
  bool multiSelect=false;
  bool _dragSelecting=false;
  int? _selectionPointerId;
  String? _selectionPointerPackageId;
  bool _suppressNextTap=false;
  bool _vehicleSwitching=false;
  bool _loadMutationInProgress=false;
  String search='';
  final TextEditingController _searchController=TextEditingController();
  bool get _isMoto=>widget.state.vehicleType==VehicleType.motorcycle;

  @override
  void dispose(){
    _autoScrollTimer?.cancel();
    _scrollController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  bool _active(DeliveryPackage p)=>p.status==DeliveryStatus.pending||p.status==DeliveryStatus.current||p.status==DeliveryStatus.absent||p.status==DeliveryStatus.addressProblem;
  List<DeliveryPackage> get _route=>widget.state.packages.where(_active).toList();

  String? _normalizedPhysicalZone(DeliveryPackage package) {
    final zone = package.physicalZone?.trim();
    return zone == null || zone.isEmpty ? null : zone;
  }

  bool _isPackageInZone(DeliveryPackage package, String zone) =>
      _normalizedPhysicalZone(package) == zone;

  bool _hasActiveZone(DeliveryPackage package) {
    final zone = _normalizedPhysicalZone(package);
    return zone != null && widget.state.activePhysicalZones.contains(zone);
  }

  String _normalizeSearchText(String value) => value.toLowerCase()
      .replaceAll(RegExp(r'[áàâãäå]'), 'a')
      .replaceAll(RegExp(r'[éèêë]'), 'e')
      .replaceAll(RegExp(r'[íìîï]'), 'i')
      .replaceAll(RegExp(r'[óòôõöø]'), 'o')
      .replaceAll(RegExp(r'[úùûü]'), 'u')
      .replaceAll('ç', 'c')
      .replaceAll('ñ', 'n')
      .replaceAll(RegExp(r'[ýÿ]'), 'y')
      // Some Android keyboards emit decomposed accents (base letter +
      // combining mark). Strip those marks as well so visually identical
      // names match regardless of the Unicode representation.
      .replaceAll(RegExp(r'[\u0300-\u036f]'), '');

  String _compactNormalizedSearchText(String value) =>
      value.replaceAll(RegExp(r'[^a-z0-9]'), '');

  _LoadSearchQuery _createSearchQuery(String value) {
    final normalized = _normalizeSearchText(value.trim());
    return _LoadSearchQuery(
      normalized: normalized,
      compact: _compactNormalizedSearchText(normalized),
    );
  }

  _LoadPackageSearchIndex _searchIndexFor(DeliveryPackage package) {
    final cached = _searchIndexByPackageId[package.id];
    if (cached != null && cached.matchesPackage(package)) return cached;

    // Keep memory bounded for long sessions where packages are repeatedly
    // imported and removed. The route normally stays far below this limit.
    if (cached == null &&
        _searchIndexByPackageId.length >= _maxSearchIndexEntries) {
      _searchIndexByPackageId.remove(_searchIndexByPackageId.keys.first);
    }

    final index = _LoadPackageSearchIndex.create(
      package,
      _normalizeSearchText,
      _compactNormalizedSearchText,
    );
    _searchIndexByPackageId[package.id] = index;
    return index;
  }

  bool _matchesIndexedText(
    String normalizedValue,
    String compactValue,
    _LoadSearchQuery query,
  ) {
    return normalizedValue.contains(query.normalized) ||
        (query.compact.isNotEmpty && compactValue.contains(query.compact));
  }

  bool _matchesSearch(DeliveryPackage p, _LoadSearchQuery query) {
    final normalizedQuery = query.normalized;
    if (normalizedQuery.isEmpty) return true;

    // Searchable package fields are stable across keystrokes. Reuse their
    // normalized forms for both unassigned rows and compartment search groups.
    // The cache validates source values so edits to a recipient, tracking code,
    // or address are reflected on the very next search.
    final index = _searchIndexFor(p);
    final compactQuery = query.compact;
    final number = p.scanNumber.toString();
    final paddedNumber = number.padLeft(2, '0');
    final codeNumber = compactQuery.startsWith('p')
        ? compactQuery.substring(1)
        : '';
    // Drivers may type more leading zeroes than the visual P01 label. Parse
    // the numeric suffix so P1, P01, and P0001 all identify the same package.
    final parsedCodeNumber = int.tryParse(codeNumber);
    final matchesCode = codeNumber.isNotEmpty &&
        parsedCodeNumber == p.scanNumber;
    final matchesTrackingCode = compactQuery.isNotEmpty &&
        index.compactTrackingCode.contains(compactQuery);

    return _matchesIndexedText(
          index.normalizedLabel,
          index.compactLabel,
          query,
        ) ||
        matchesCode ||
        matchesTrackingCode ||
        _matchesIndexedText(
          index.normalizedRecipient,
          index.compactRecipient,
          query,
        ) ||
        number.contains(normalizedQuery) ||
        paddedNumber.contains(normalizedQuery) ||
        _matchesIndexedText(
          index.normalizedFormattedAddress,
          index.compactFormattedAddress,
          query,
        ) ||
        _matchesIndexedText(
          index.normalizedRawAddress,
          index.compactRawAddress,
          query,
        );
  }

  List<DeliveryPackage> _visibleRouteForQuery(_LoadSearchQuery query) =>
      _route
          .where((p) => !_hasActiveZone(p) && _matchesSearch(p, query))
          .toList(growable: false);

  List<DeliveryPackage> get _visibleRoute =>
      _visibleRouteForQuery(_createSearchQuery(search));
  DeliveryPackage? _selected(List<DeliveryPackage> route){
    final id=selectedId;
    if(id==null)return null;
    for(final package in route){if(package.id==id)return package;}
    return null;
  }

  Future<void> _assign(String zone) async {
    if (_vehicleSwitching || _loadMutationInProgress) return;
    final route = _route;
    final selectedPackage = _selected(route);
    final ids = selectedIds.isNotEmpty
        ? selectedIds.toSet()
        : selectedPackage == null
            ? <String>{}
            : <String>{selectedPackage.id};
    if (ids.isEmpty) return;
    final targetZoneWasEmpty =
        !route.any((package) => _isPackageInZone(package, zone));

    // Stop any active drag/autoscroll before locking the screen. The timer
    // runs independently of pointer hit-testing, so AbsorbPointer alone
    // would not stop it from scrolling the old load while persistence waits.
    _cancelDragSelection();
    _suppressNextTap = false;

    // Do not queue a second UI mutation while the first save is pending. The
    // state layer serializes writes, but without this screen-level lock two
    // rapid compartment taps could move the same packages twice.
    setState(() => _loadMutationInProgress = true);
    try {
      await widget.state.setPhysicalZones(ids, zone);
      if (!mounted) return;
      setState(() {
        // A compartment that was empty may still have a stale expansion count
        // from an earlier load. Start its next load with the compact preview.
        if (targetZoneWasEmpty) _visibleZonePackageCount.remove(zone);
        _pruneEmptyZonePreviews();
        selectedId = null;
        selectedIds.clear();
        _loadMutationInProgress = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _loadMutationInProgress = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('$error')),
      );
    }
  }

  Future<void> _switchVehicle(VehicleType value) async {
    if (value == widget.state.vehicleType ||
        _vehicleSwitching ||
        _loadMutationInProgress) {
      return;
    }

    // Keep the current package selection so a failed vehicle change does
    // not force the driver to select the same packages again.
    final selectionBeforeSwitch = selectedId;
    final selectedIdsBeforeSwitch = Set<String>.of(selectedIds);

    // End the drag session and lock the organizer before asynchronous
    // persistence. Otherwise a second gesture could start against the old
    // vehicle layout while the first vehicle change is still being saved.
    _cancelDragSelection();
    _suppressNextTap = false;

    setState(() {
      _vehicleSwitching = true;
      selectedId = null;
      selectedIds.clear();
    });

    try {
      await widget.state.setVehicleType(value);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _vehicleSwitching = false;
        selectedId = selectionBeforeSwitch;
        selectedIds
          ..clear()
          ..addAll(selectedIdsBeforeSwitch);
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Não foi possível trocar o veículo: $error')),
      );
      return;
    }
    if (!mounted) return;

    _mountedTileBoxes.clear();

    // A vehicle change replaces the diagram and changes the sliver extents.
    // Recreate the scrollable with a fresh controller so Flutter cannot
    // restore the previous vehicle's offset during the next layout pass.
    final previousController = _scrollController;
    final nextController = ScrollController(keepScrollOffset: false);
    _searchController.clear();
    setState(() {
      _scrollController = nextController;
      _scrollViewportKey = GlobalKey();
      search = '';
      selectedId = null;
      selectedIds.clear();
      _visibleZonePackageCount.clear();
      _vehicleSwitching = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      previousController.dispose();
    });
  }
  void _togglePackage(String id){if(_loadMutationInProgress||_vehicleSwitching)return;if(_suppressNextTap){_suppressNextTap=false;return;}setState((){if(!multiSelect){selectedId=selectedId==id?null:id;return;}if(selectedIds.contains(id)){selectedIds.remove(id);}else{selectedIds.add(id);}});}
  void _signalSelectionModeEnabled() {
    // A seleção múltipla deve dar uma confirmação tátil sem vibrar a cada
    // pacote incluído durante o arraste.
    unawaited(
      HapticFeedback.selectionClick().catchError((Object _) {
        // Haptics are best-effort on platforms or emulators without support.
      }),
    );
  }

  void _toggleMulti(){
    if (_loadMutationInProgress || _vehicleSwitching) return;
    final enabling = !multiSelect;
    // A second pointer can toggle multi-select while another finger is still
    // dragging. Stop its timer before changing modes so it cannot keep
    // scrolling or adding selections after multi-select has been disabled.
    _cancelDragSelection();
    setState(() {
      multiSelect = !multiSelect;
      selectedId = null;
      selectedIds.clear();
    });
    if (enabling) _signalSelectionModeEnabled();
  }
  void _updateSearch(String value) {
    if (value == search) return;
    if (_dragSelecting || _selectionPointerId != null) {
      _cancelDragSelection();
    }
    setState(() => search = value);
  }

  bool _allVisiblePackagesSelected(List<DeliveryPackage> visible) =>
      visible.isNotEmpty && visible.every((package) => selectedIds.contains(package.id));

  void _toggleSelectAll(List<DeliveryPackage> visible) {
    if (visible.isEmpty || _loadMutationInProgress || _vehicleSwitching) return;
    setState(() {
      final ids = visible.map((package) => package.id).toSet();
      if (ids.every(selectedIds.contains)) {
        selectedIds.removeAll(ids);
      } else {
        selectedIds.addAll(ids);
      }
    });
  }

  // Lets the driver move an entire compartment in one operation, even when
  // its package chips are paginated and only the first few are mounted.
  void _toggleZoneSelection(List<DeliveryPackage> packages) {
    if (!multiSelect ||
        packages.isEmpty ||
        _loadMutationInProgress ||
        _vehicleSwitching) {
      return;
    }
    final ids = packages.map((package) => package.id).toSet();
    setState(() {
      if (ids.every(selectedIds.contains)) {
        selectedIds.removeAll(ids);
      } else {
        selectedIds.addAll(ids);
      }
    });
  }

  void _registerTileBox(String id, RenderBox box, bool attached) {
    if (attached) {
      _mountedTileBoxes[id] = box;
    } else if (identical(_mountedTileBoxes[id], box)) {
      _mountedTileBoxes.remove(id);
    }
  }

  void _selectionPointerDown(Offset pos, String packageId) {
    // LongPressStartDetails does not expose its pointer id. The ancestor
    // Listener reserves the first pointer's package, so a second finger's
    // long press cannot replace the active selection anchor.
    if (_selectionPointerId == null ||
        _selectionPointerPackageId != packageId ||
        _dragSelecting ||
        _loadMutationInProgress ||
        _vehicleSwitching) {
      return;
    }

    _dragSelectionGeneration++;
    _dragSelectionPackages = _visibleRoute;
    _dragSelectionIndexById.clear();
    for (var index = 0; index < _dragSelectionPackages.length; index++) {
      _dragSelectionIndexById[_dragSelectionPackages[index].id] = index;
    }

    _selectionStartPackageId =
        _dragSelectionIndexById.containsKey(packageId) ? packageId : null;
    if (_selectionStartPackageId == null) return;

    _lastSelectionPointer = pos;
    _lastSelectionIndex = _dragSelectionIndexById[packageId];
    _dragSelecting = true;

    if (!multiSelect) {
      // Keep a package that was already selected with a normal tap. Holding
      // another package upgrades that single selection instead of discarding it.
      final previousSingleSelection = selectedId;
      setState(() {
        multiSelect = true;
        if (previousSingleSelection != null &&
            _dragSelectionIndexById.containsKey(previousSingleSelection)) {
          selectedIds.add(previousSingleSelection);
        }
        selectedId = null;
        selectedIds.add(packageId);
      });
      _signalSelectionModeEnabled();
    } else if (!selectedIds.contains(packageId)) {
      setState(() => selectedIds.add(packageId));
    }
  }

  void _selectionPointerMove(Offset pos) {
    if (!multiSelect || !_dragSelecting) return;
    _lastSelectionPointer = pos;
    _selectAt(pos);
    _updateSelectionAutoScroll();
  }

  void _updateSelectionAutoScroll(){
    if(!_dragSelecting||_lastSelectionPointer==null||!_scrollController.hasClients){
      _stopSelectionAutoScroll();
      return;
    }
    final viewportContext=_scrollViewportKey.currentContext;
    final viewportObject=viewportContext?.findRenderObject();
    if(viewportObject is! RenderBox||!viewportObject.hasSize){
      _stopSelectionAutoScroll();
      return;
    }
    final viewport=viewportObject.localToGlobal(Offset.zero)&viewportObject.size;
    final pointerY=_lastSelectionPointer!.dy;
    // On a short viewport (for example, landscape or split-screen), two fixed
    // 64 px edge bands can overlap. The upper branch would then win in the
    // overlap, making the center unexpectedly scroll upward. Scale each edge
    // band to one third of the viewport until the normal 64 px target fits.
    final edgeSize = viewport.height < 192 ? viewport.height / 3 : 64.0;
    if (edgeSize <= 0) {
      _stopSelectionAutoScroll();
      return;
    }
    if(pointerY<viewport.top+edgeSize){
      _autoScrollDirection=-1;
      _autoScrollSpeed=(6+((viewport.top+edgeSize-pointerY)/edgeSize).clamp(0.0,1.0)*22).toDouble();
    }else if(pointerY>viewport.bottom-edgeSize){
      _autoScrollDirection=1;
      _autoScrollSpeed=(6+((pointerY-(viewport.bottom-edgeSize))/edgeSize).clamp(0.0,1.0)*22).toDouble();
    }else{
      _stopSelectionAutoScroll();
      return;
    }
    _autoScrollTimer??=Timer.periodic(const Duration(milliseconds:16),_autoScrollTick);
  }

  void _autoScrollTick(Timer timer){
    if(!mounted||!_dragSelecting||!_scrollController.hasClients){
      _stopSelectionAutoScroll();
      return;
    }
    final position=_scrollController.position;
    final next=(position.pixels+_autoScrollDirection*_autoScrollSpeed).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    ).toDouble();
    if((next-position.pixels).abs()<0.5){
      _stopSelectionAutoScroll();
      return;
    }
    _scrollController.jumpTo(next);

    // jumpTo changes the scroll offset immediately, but lazy-list RenderBoxes
    // are only repositioned during the next layout. Hit-test the pointer after
    // that frame so selection never relies on stale tile coordinates.
    _scheduleSelectionHitTestAfterLayout();
  }

  void _scheduleSelectionHitTestAfterLayout() {
    final generation = _dragSelectionGeneration;
    if (_selectionHitTestScheduledGeneration == generation) return;
    _selectionHitTestScheduledGeneration = generation;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // An older callback must never clear the pending marker for a newer
      // drag session. Otherwise a rapid cancel/restart can lose its first
      // post-layout hit-test and leave the selection one frame behind.
      if (_selectionHitTestScheduledGeneration == generation) {
        _selectionHitTestScheduledGeneration = null;
      }
      if (!mounted ||
          !_dragSelecting ||
          generation != _dragSelectionGeneration) {
        return;
      }
      final pointer = _lastSelectionPointer;
      if (pointer != null) _selectAt(pointer);
    });
  }

  void _stopSelectionAutoScroll(){
    _autoScrollTimer?.cancel();
    _autoScrollTimer=null;
    _autoScrollDirection=0;
    _autoScrollSpeed=0;
  }

  void _cancelDragSelection() {
    // Invalidate callbacks queued by the previous pointer session.
    _dragSelectionGeneration++;
    _stopSelectionAutoScroll();
    _selectionStartPackageId = null;
    _lastSelectionPointer = null;
    _dragSelectionPackages = const [];
    _dragSelectionIndexById.clear();
    _lastSelectionIndex = null;
    _dragSelecting = false;
    _selectionPointerId = null;
    _selectionPointerPackageId = null;
  }

  void _selectionPointerUp(int pointer) {
    _finishSelectionPointer(pointer, suppressTap: true);
  }

  void _selectionPointerCancel(int pointer) {
    // A canceled pointer cannot produce the tap that follows a completed
    // long-press drag. Do not suppress the driver's next, separate tap.
    _finishSelectionPointer(pointer, suppressTap: false);
  }

  void _finishSelectionPointer(
    int pointer, {
    required bool suppressTap,
  }) {
    // The list can receive multiple simultaneous pointers. Only the pointer
    // that started the long-press selection may finish that drag session.
    if (_selectionPointerId != pointer) return;
    _selectionPointerId = null;
    if (suppressTap && _dragSelecting) {
      _suppressNextTap = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _suppressNextTap = false;
      });
    }
    _cancelDragSelection();
  }
  String? _mountedPackageIdAt(Offset pos) {
    for (final entry in _mountedTileBoxes.entries) {
      final box = entry.value;
      if (!box.attached || !box.hasSize) continue;
      final rect = box.localToGlobal(Offset.zero) & box.size;
      if (rect.contains(pos)) return entry.key;
    }
    return null;
  }

  String? _packageIdAt(Offset pos) {
    for (final entry in _mountedTileBoxes.entries) {
      final box = entry.value;
      if (!box.attached || !box.hasSize ||
          !_dragSelectionIndexById.containsKey(entry.key)) {
        continue;
      }
      final rect = box.localToGlobal(Offset.zero) & box.size;
      if (rect.contains(pos)) return entry.key;
    }
    return null;
  }

  void _selectAt(Offset pos) {
    final visible = _dragSelectionPackages;
    if (visible.isEmpty) return;

    final currentId = _packageIdAt(pos);
    if (currentId == null) return;

    final currentIndex = _dragSelectionIndexById[currentId];
    if (currentIndex == null) return;

    final previousIndex = _lastSelectionIndex ?? currentIndex;
    if (currentIndex == previousIndex) return;

    final first = previousIndex < currentIndex ? previousIndex : currentIndex;
    final last = previousIndex > currentIndex ? previousIndex : currentIndex;
    final matches = <String>{};
    for (var index = first; index <= last; index++) {
      final id = visible[index].id;
      if (!selectedIds.contains(id)) matches.add(id);
    }
    _lastSelectionIndex = currentIndex;
    if (matches.isNotEmpty) setState(() => selectedIds.addAll(matches));
  }

  Set<String> _selectedAssignedPackageIds(List<DeliveryPackage> route) {
    final selected = selectedIds.isNotEmpty
        ? selectedIds
        : selectedId == null
            ? const <String>{}
            : <String>{selectedId!};
    return route
        .where((package) =>
            selected.contains(package.id) && _hasActiveZone(package))
        .map((package) => package.id)
        .toSet();
  }

  void _pruneEmptyZonePreviews() {
    final occupiedZones = <String>{};
    for (final package in _route) {
      final zone = package.physicalZone?.trim();
      if (zone != null && zone.isNotEmpty) occupiedZones.add(zone);
    }
    _visibleZonePackageCount.removeWhere(
      (zone, _) => !occupiedZones.contains(zone),
    );
  }

  Widget _selectionCountWidget({
    required EdgeInsets padding,
    required TextStyle? style,
  }) {
    final count = selectedIds.length;
    final spokenLabel = count == 1
        ? '1 pacote selecionado'
        : '$count pacotes selecionados';

    return Padding(
      padding: padding,
      child: Semantics(
        key: const ValueKey('load-selection-count'),
        container: true,
        liveRegion: true,
        label: spokenLabel,
        child: ExcludeSemantics(
          child: Text(
            '$count pacote(s) selecionado(s)',
            style: style,
          ),
        ),
      ),
    );
  }

  Future<void> _clearSelected() async {
    if (_vehicleSwitching || _loadMutationInProgress) return;
    final ids = _selectedAssignedPackageIds(_route);
    if (ids.isEmpty) return;

    // Cancel drag selection and its periodic auto-scroll before persistence.
    _cancelDragSelection();
    _suppressNextTap = false;

    setState(() => _loadMutationInProgress = true);
    try {
      await widget.state.clearPhysicalZones(ids);
      if (!mounted) return;
      setState(() {
        // Do not carry a large preview count into a compartment after its
        // final assigned package has been removed.
        _pruneEmptyZonePreviews();
        if (multiSelect) {
          // Keep any selected packages that were already unassigned. Only
          // consume the selection that this removal operation actually changed.
          selectedIds.removeAll(ids);
        } else {
          selectedId = null;
        }
        _loadMutationInProgress = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _loadMutationInProgress = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('$error')),
      );
    }
  }

  void _startDeliveries(){
    _cancelDragSelection();
    setState((){
      selectedId=null;
      selectedIds.clear();
      multiSelect=false;
      _dragSelecting=false;
    });
    Navigator.push(
      context,
      MaterialPageRoute(builder:(_)=>DeliveryScreen(state:widget.state)),
    );
  }

  @override Widget build(BuildContext context){
    // Derive every large-load view from one pass over the active packages.
    // Search, compartment grouping, selection removal, and summary counts
    // share the same zone classification so car/motorcycle layouts do not
    // repeatedly trim and scan the same 1,000+ package collection.
    final snapshot = _buildSnapshot(_createSearchQuery(search));
    final route = snapshot.route;
    final visibleRoute = snapshot.visibleRoute;
    final zonePackageGroups = snapshot.zonePackageGroups;
    final hasMatchingAssignedPackage = snapshot.hasMatchingAssignedPackage;
    final selected = snapshot.selectedPackage;
    final removableIds = snapshot.removableIds;
    final assigned = snapshot.assignedCount;
    final organized = snapshot.organized;
    final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final viewportSize = MediaQuery.sizeOf(context);
    final veryShortViewport = viewportSize.height < 320;
    final compactViewport = viewportSize.width < 360 ||
        viewportSize.height < 600 ||
        textScale >= 1.2;
    return Scaffold(
      appBar:AppBar(title:Text(_isMoto?'Organizar a moto':'Organizar o carro'),actions:[
        if(_vehicleSwitching || _loadMutationInProgress)
          const Padding(
            padding:EdgeInsets.symmetric(horizontal:12),
            child:SizedBox(width:18,height:18,child:CircularProgressIndicator(strokeWidth:2)),
          ),
        IconButton(tooltip:'Configurar compartimentos',onPressed:_vehicleSwitching||_loadMutationInProgress?null:_configureZones,icon:const Icon(Icons.tune)),
        IconButton(tooltip:multiSelect?'Cancelar seleção múltipla':'Selecionar vários',onPressed:_vehicleSwitching||_loadMutationInProgress?null:_toggleMulti,icon:Icon(multiSelect?Icons.close:Icons.library_add_check)),
        PopupMenuButton<VehicleType>(tooltip:'Veículo',enabled:!_vehicleSwitching&&!_loadMutationInProgress,onSelected:_switchVehicle,itemBuilder:(_)=>const [PopupMenuItem(value:VehicleType.car,child:Text('🚗 Carro')),PopupMenuItem(value:VehicleType.motorcycle,child:Text('🏍️ Moto'))]),
      ]),
      body:AbsorbPointer(absorbing:_vehicleSwitching||_loadMutationInProgress,child:route.isEmpty?const Center(child:Text('Nenhum pacote ativo na rota.')):Column(children:[
        Padding(
          padding: EdgeInsets.fromLTRB(
            16,
            veryShortViewport ? 2 : compactViewport ? 6 : 12,
            16,
            veryShortViewport ? 2 : compactViewport ? 4 : 8,
          ),
          child: Card(
            child: Padding(
              padding: EdgeInsets.all(
                veryShortViewport ? 6 : compactViewport ? 10 : 16,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: veryShortViewport
                    ? [
                        Text(
                          '$assigned de ${route.length} posicionados',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.labelLarge,
                        ),
                        if (multiSelect)
                          _selectionCountWidget(
                            padding: const EdgeInsets.only(top: 2),
                            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                                  fontWeight: FontWeight.w700,
                                  color: Theme.of(context).colorScheme.primary,
                                ),
                          ),
                        const SizedBox(height: 4),
                        LinearProgressIndicator(
                          minHeight: 4,
                          value: route.isEmpty ? 0 : assigned / route.length,
                        ),
                      ]
                    : [
                        Text(
                          '$assigned de ${route.length} pacotes posicionados',
                          style: compactViewport
                              ? Theme.of(context).textTheme.titleMedium
                              : Theme.of(context).textTheme.titleLarge,
                        ),
                        if (multiSelect)
                          _selectionCountWidget(
                            padding: const EdgeInsets.only(top: 4),
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              color: Theme.of(context).colorScheme.primary,
                            ),
                          ),
                        SizedBox(height: compactViewport ? 4 : 6),
                        Text(
                          compactViewport
                              ? (multiSelect
                                  ? 'Selecione pacotes e toque no compartimento.'
                                  : selected == null
                                      ? 'Escolha um pacote e depois o compartimento. Segure por 1 s para selecionar vários.'
                                      : 'Toque no compartimento para guardar o pacote. Segure outro por 1 s para adicionar.')
                              : (multiSelect
                                  ? 'Toque para marcar; mantenha pressionado e arraste para selecionar vários. Depois toque no compartimento para guardar todos.'
                                  : (selected == null
                                      ? (_isMoto
                                          ? 'Toque em um pacote e depois no baú, bolsa ou mochila. Mantenha pressionado por 1 segundo para selecionar vários.'
                                          : 'Toque em um pacote e depois na área do carro onde ele ficará. Mantenha pressionado por 1 segundo para selecionar vários.')
                                      : 'Pacote ${selected.scanNumber.toString().padLeft(2, '0')} selecionado. Agora toque no compartimento do veículo. Mantenha outro pacote pressionado por 1 segundo para selecionar vários.')),
                          maxLines: compactViewport ? 2 : null,
                          overflow: compactViewport
                              ? TextOverflow.ellipsis
                              : TextOverflow.visible,
                        ),
                        SizedBox(height: compactViewport ? 6 : 10),
                        LinearProgressIndicator(
                          value: route.isEmpty ? 0 : assigned / route.length,
                        ),
                      ],
              ),
            ),
          ),
        ),
        Expanded(
          child: Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: (event) {
              // A completed long-press can leave tap suppression armed until
              // the next frame. A new pointer is a distinct interaction, so
              // it must not inherit the previous pointer's suppression.
              if (_suppressNextTap) _suppressNextTap = false;

              final packageId = _mountedPackageIdAt(event.position);
              // Reserve the package even before multi-select is active. A
              // one-second hold promotes the current single selection to
              // multi-select; ordinary taps and scroll gestures remain unchanged.
              if (!_dragSelecting &&
                  _selectionPointerId == null &&
                  packageId != null) {
                _selectionPointerId = event.pointer;
                _selectionPointerPackageId = packageId;
              }
            },
            onPointerMove: (event) {
              if (_selectionPointerId == event.pointer) {
                _selectionPointerMove(event.position);
              }
            },
            onPointerUp: (event) => _selectionPointerUp(event.pointer),
            onPointerCancel: (event) => _selectionPointerCancel(event.pointer),
            child: CustomScrollView(
              key: _scrollViewportKey,
              controller: _scrollController,
              slivers: [
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  sliver: SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        TextField(
                          controller: _searchController,
                          decoration: InputDecoration(
                            prefixIcon: const Icon(Icons.search),
                            suffixIcon: search.isEmpty
                                ? null
                                : IconButton(
                                    tooltip: 'Limpar busca',
                                    onPressed: () {
                                      _searchController.clear();
                                      _updateSearch('');
                                    },
                                    icon: const Icon(Icons.close),
                                  ),
                            hintText: 'Buscar pacote, destinatário ou endereço',
                            border: const OutlineInputBorder(),
                            isDense: true,
                          ),
                          onChanged: _updateSearch,
                        ),
                        const SizedBox(height: 10),
                        if (search.trim().isNotEmpty && visibleRoute.isEmpty)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: Column(
                              children: [
                                const Icon(Icons.search_off, size: 36),
                                const SizedBox(height: 8),
                                Text(
                                  hasMatchingAssignedPackage
                                      ? 'O pacote encontrado já está posicionado em um compartimento.'
                                      : 'Nenhum pacote encontrado para essa busca.',
                                  textAlign: TextAlign.center,
                                ),
                                TextButton.icon(
                                  onPressed: () {
                                    _searchController.clear();
                                    _updateSearch('');
                                  },
                                  icon: const Icon(Icons.clear),
                                  label: const Text('Limpar busca'),
                                ),
                              ],
                            ),
                          ),
                        if (_isMoto)
                          _motoCard(context, route, selected, zonePackageGroups)
                        else
                          _carDiagram(context, selected, zonePackageGroups),
                        const SizedBox(height: 14),
                        SizedBox(
                          height: 48,
                          width: double.infinity,
                          child: removableIds.isNotEmpty
                              ? OutlinedButton.icon(
                                  onPressed: _clearSelected,
                                  icon: const Icon(Icons.remove_circle_outline),
                                  label: Text(
                                    removableIds.length > 1
                                        ? 'RETIRAR ${removableIds.length} PACOTES'
                                        : 'RETIRAR PACOTE SELECIONADO',
                                  ),
                                )
                              : const SizedBox.shrink(),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                'Pacotes sem posição',
                                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                                      fontWeight: FontWeight.bold,
                                    ),
                              ),
                            ),
                            if (multiSelect && visibleRoute.isNotEmpty)
                              TextButton(
                                onPressed: () => _toggleSelectAll(visibleRoute),
                                child: Text(
                                  _allVisiblePackagesSelected(visibleRoute)
                                      ? (search.trim().isEmpty
                                          ? 'Desmarcar lista'
                                          : 'Desmarcar resultados')
                                      : (search.trim().isEmpty
                                          ? 'Selecionar lista'
                                          : 'Selecionar resultados'),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 8),
                      ],
                    ),
                  ),
                ),
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  sliver: SliverList(
                    delegate: SliverChildBuilderDelegate(
                      (context, index) {
                        final package = visibleRoute[index];
                        return _packageTile(
                          context,
                          package,
                          multiSelect
                              ? selectedIds.contains(package.id)
                              : selected?.id == package.id,
                        );
                      },
                      childCount: visibleRoute.length,
                    ),
                  ),
                ),
                if (assigned == route.length)
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                    sliver: SliverToBoxAdapter(
                      child: Text(
                        'Todos os pacotes estão posicionados. Confira a carga antes de sair.',
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        SafeArea(top:false,child:Padding(padding:const EdgeInsets.fromLTRB(16,8,16,16),child:SizedBox(width:double.infinity,child:FilledButton.icon(onPressed:organized?_startDeliveries:null,icon:const Icon(Icons.play_arrow),label:const Padding(padding:EdgeInsets.all(15),child:Text('INICIAR ENTREGAS')))))),
      ])),
    );
  }

  _LoadScreenSnapshot _buildSnapshot(_LoadSearchQuery searchQuery) {
    final activeZones = widget.state.activePhysicalZones.toSet();
    final groups = <String, _ZonePackageGroup>{
      for (final zone in activeZones) zone: _ZonePackageGroup(),
    };
    final route = <DeliveryPackage>[];
    final visibleRoute = <DeliveryPackage>[];
    final selectedForRemoval = selectedIds.isNotEmpty
        ? selectedIds
        : selectedId == null
            ? const <String>{}
            : <String>{selectedId!};
    final removableIds = <String>{};
    DeliveryPackage? selectedPackage;
    var assignedCount = 0;
    var hasMatchingAssignedPackage = false;
    var everyActivePackageAssigned = true;

    for (final package in widget.state.packages) {
      if (!_active(package)) continue;
      route.add(package);
      if (package.id == selectedId) selectedPackage = package;

      final rawZone = package.physicalZone?.trim();
      final zone = rawZone == null || rawZone.isEmpty ? null : rawZone;
      final isAssigned = zone != null && activeZones.contains(zone);

      if (!isAssigned) {
        everyActivePackageAssigned = false;
        if (_matchesSearch(package, searchQuery)) {
          visibleRoute.add(package);
        }
        continue;
      }

      assignedCount++;
      final group = groups[zone];
      if (group != null) {
        group.allPackages.add(package);
        if (_matchesSearch(package, searchQuery)) {
          group.matchingPackages.add(package);
          hasMatchingAssignedPackage = true;
        }
      }
      if (selectedForRemoval.contains(package.id)) {
        removableIds.add(package.id);
      }
    }

    return _LoadScreenSnapshot(
      route: route,
      visibleRoute: visibleRoute,
      zonePackageGroups: groups,
      hasMatchingAssignedPackage: hasMatchingAssignedPackage,
      selectedPackage: selectedPackage,
      removableIds: removableIds,
      assignedCount: assignedCount,
      organized: route.isNotEmpty && everyActivePackageAssigned,
    );
  }

  Future<void> _configureZones() async {
    if (_vehicleSwitching || _loadMutationInProgress) return;

    final defaults = _isMoto
        ? AppState.motorcyclePhysicalZones
        : AppState.carPhysicalZones;
    final selected = widget.state.activePhysicalZones.toSet();
    var saving = false;

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => PopScope<void>(
          canPop: !saving,
          child: AlertDialog(
            insetPadding: const EdgeInsets.symmetric(
              horizontal: 16,
              vertical: 16,
            ),
            scrollable: true,
            title: Text(
              _isMoto ? 'Compartimentos da moto' : 'Compartimentos do carro',
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('Ative apenas os espaços que existem no seu veículo.'),
                const SizedBox(height: 8),
                for (final zone in defaults)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: Text(zone),
                    value: selected.contains(zone),
                    onChanged: saving
                        ? null
                        : (value) => setDialogState(
                              () => value == true
                                  ? selected.add(zone)
                                  : selected.remove(zone),
                            ),
                  ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: saving ? null : () => Navigator.pop(dialogContext),
                child: const Text('Cancelar'),
              ),
              FilledButton(
                onPressed: selected.isEmpty || saving
                    ? null
                    : () async {
                        try {
                          final knownZones = <String>{
                            ...AppState.carPhysicalZones,
                            ...AppState.motorcyclePhysicalZones,
                          };
                          final affectedCount = widget.state.packages.where(
                            (package) {
                              if (package.status == DeliveryStatus.delivered) {
                                return false;
                              }
                              final zone = package.physicalZone?.trim();
                              return zone != null &&
                                  knownZones.contains(zone) &&
                                  !selected.contains(zone);
                            },
                          ).length;

                          if (affectedCount > 0) {
                            final packageMessage = affectedCount == 1
                                ? '1 pacote não entregue perderá sua posição atual.'
                                : '$affectedCount pacotes não entregues perderão suas posições atuais.';
                            final confirmed = await showDialog<bool>(
                              context: dialogContext,
                              builder: (confirmationContext) => AlertDialog(
                                title: const Text(
                                  'Confirmar alteração dos compartimentos',
                                ),
                                content: Text(
                                  '$packageMessage Os pacotes não serão excluídos; '
                                  'ficarão sem compartimento e poderão ser '
                                  'organizados novamente.',
                                ),
                                actions: [
                                  TextButton(
                                    onPressed: () => Navigator.pop(
                                      confirmationContext,
                                      false,
                                    ),
                                    child: const Text('Voltar'),
                                  ),
                                  FilledButton(
                                    onPressed: () => Navigator.pop(
                                      confirmationContext,
                                      true,
                                    ),
                                    child: const Text('Desativar e continuar'),
                                  ),
                                ],
                              ),
                            );
                            if (confirmed != true || !dialogContext.mounted) {
                              return;
                            }
                          }

                          if (!dialogContext.mounted) return;
                          // Do not show an indeterminate spinner while the
                          // confirmation dialog is on top; it would keep the
                          // parent route's widget tests from settling.
                          setDialogState(() => saving = true);
                          await widget.state.setActivePhysicalZones(
                            selected.toList(),
                          );
                          if (dialogContext.mounted) {
                            // Re-enable route popping before closing the dialog.
                            // PopScope must observe canPop=true for the programmatic
                            // close after the persistence operation succeeds.
                            setDialogState(() => saving = false);
                            await WidgetsBinding.instance.endOfFrame;
                            if (dialogContext.mounted) {
                              Navigator.pop(dialogContext);
                            }
                          }
                          if (mounted) {
                            setState(
                              () => _visibleZonePackageCount.removeWhere(
                                (zone, _) => !selected.contains(zone),
                              ),
                            );
                          }
                        } catch (error) {
                          if (dialogContext.mounted) {
                            setDialogState(() => saving = false);
                            ScaffoldMessenger.of(dialogContext).showSnackBar(
                              SnackBar(content: Text('$error')),
                            );
                          }
                        }
                      },
                child: saving
                    ? const Tooltip(
                        message: 'Salvando...',
                        child: SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      )
                    : const Text('Salvar'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _motoCard(
    BuildContext context,
    List<DeliveryPackage> route,
    DeliveryPackage? selected,
    Map<String, _ZonePackageGroup> zonePackageGroups,
  ){
    final zones=widget.state.activePhysicalZones;
    final leftSideZone=zones.contains('Bolsa lateral esquerda')?'Bolsa lateral esquerda':null;
    final rightSideZone=zones.contains('Bolsa lateral direita')?'Bolsa lateral direita':null;
    final rearZones=zones.where((z)=>z=='Baú traseiro'||z=='Mochila de entrega').toList();
    String label(String zone)=>switch(zone){
      'Bolsa lateral esquerda'=>'BOLSA ESQUERDA',
      'Bolsa lateral direita'=>'BOLSA DIREITA',
      'Baú traseiro'=>'BAÚ TRASEIRO',
      'Mochila de entrega'=>'MOCHILA DE ENTREGA',
      _=>zone.toUpperCase(),
    };
    Widget sideZone(String zone)=>Padding(
      padding:const EdgeInsets.symmetric(horizontal:3),
      child:_zone(
        context,
        zone,
        label(zone),
        zonePackageGroups[zone]!,
        selected,
        wide:true,
      ),
    );
    Widget rearZone(String zone)=>_zone(
      context,
      zone,
      label(zone),
      zonePackageGroups[zone]!,
      selected,
      wide:true,
    );

    return LayoutBuilder(
      builder:(context,constraints){
        // Side bags become narrow on 320–390 px Android phones when they flank
        // the motorcycle icon. Stack the icon above a two-column bag row on
        // compact screens (and whenever the user enlarges system text).
        final compact=constraints.maxWidth<380||
            MediaQuery.textScalerOf(context).scale(14)/14>=1.2;
        final colors = Theme.of(context).colorScheme;
        final motorcycleGraphic = Semantics(
          key: const ValueKey('motorcycle-load-diagram'),
          image: true,
          label:
              'Moto vista de cima. A frente fica na parte superior e a traseira na parte inferior.',
          child: ExcludeSemantics(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 92,
                  height: 136,
                  child: CustomPaint(
                    painter: _MotorcycleSilhouettePainter(
                      fill: colors.surfaceContainerLow,
                      outline: colors.outline,
                      glass: colors.surfaceContainerHighest,
                      tire: colors.onSurface.withValues(alpha: .72),
                    ),
                  ),
                ),
                Text(
                  'MOTO',
                  style: Theme.of(context)
                      .textTheme
                      .labelSmall
                      ?.copyWith(fontWeight: FontWeight.bold),
                ),
              ],
            ),
          ),
        );

        return Card(
          child:Padding(
            padding:const EdgeInsets.all(14),
            child:Column(children:[
              const Text('MODO MOTO',style:TextStyle(fontSize:20,fontWeight:FontWeight.bold)),
              const SizedBox(height:4),
              const Text('Toque no espaço da moto onde cada pacote será transportado.',textAlign:TextAlign.center),
              const SizedBox(height:12),
              const Text('FRENTE DA MOTO',style:TextStyle(fontWeight:FontWeight.w800,letterSpacing:1)),
              const SizedBox(height:8),
              if(compact)...[
                motorcycleGraphic,
                if(leftSideZone!=null||rightSideZone!=null)...[
                  const SizedBox(height:8),
                  Row(
                    crossAxisAlignment:CrossAxisAlignment.start,
                    children:[
                      // Keep both physical halves reserved even when one bag is
                      // disabled. Otherwise the remaining bag expands to the
                      // full row and appears centered instead of on its real side.
                      Expanded(
                        child:leftSideZone==null
                            ?const SizedBox.shrink()
                            :sideZone(leftSideZone),
                      ),
                      const SizedBox(width:8),
                      Expanded(
                        child:rightSideZone==null
                            ?const SizedBox.shrink()
                            :sideZone(rightSideZone),
                      ),
                    ],
                  ),
                ],
              ]else
                Row(
                  crossAxisAlignment:CrossAxisAlignment.center,
                  children:[
                    Expanded(
                      child:leftSideZone==null
                          ?const SizedBox.shrink()
                          :sideZone(leftSideZone),
                    ),
                    Expanded(flex:2,child:motorcycleGraphic),
                    Expanded(
                      child:rightSideZone==null
                          ?const SizedBox.shrink()
                          :sideZone(rightSideZone),
                    ),
                  ],
                ),
              if(rearZones.isNotEmpty)...[
                const SizedBox(height:10),
                const Text('TRASEIRA E BAGAGEM',style:TextStyle(fontWeight:FontWeight.w800,letterSpacing:1)),
                const SizedBox(height:8),
                if(rearZones.length==1)
                  rearZone(rearZones.first)
                else if(compact)
                  Row(
                    crossAxisAlignment:CrossAxisAlignment.start,
                    children:[
                      Expanded(child:rearZone(rearZones[0])),
                      const SizedBox(width:8),
                      Expanded(child:rearZone(rearZones[1])),
                    ],
                  )
                else
                  Wrap(
                    spacing:8,
                    runSpacing:8,
                    alignment:WrapAlignment.center,
                    children:[
                      for(final zone in rearZones)
                        SizedBox(width:145,child:rearZone(zone)),
                    ],
                  ),
              ],
              if(route.any(_hasActiveZone))
                Padding(
                  padding:const EdgeInsets.only(top:8),
                  child:Text(
                    'Cada pacote está identificado no compartimento correspondente.',
                    textAlign:TextAlign.center,
                    style:Theme.of(context).textTheme.bodySmall,
                  ),
                ),
            ]),
          ),
        );
      },
    );
  }

  Widget _carDiagram(
    BuildContext context,
    DeliveryPackage? selected,
    Map<String, _ZonePackageGroup> zonePackageGroups,
  ){
    final zones=widget.state.activePhysicalZones;
    final hasFrontZones=zones.contains('Frente esquerda')||zones.contains('Frente direita');
    final hasRearZones=zones.contains('Traseira esquerda')||zones.contains('Traseira direita');
    final hasTrunk=zones.contains('Porta-malas');
    final colors=Theme.of(context).colorScheme;

    // Keep fixed left/right slots even when only one seat is enabled.
    // Otherwise the remaining compartment shifts to the left in the diagram.
    Widget zoneRow(String leftZone,String rightZone)=>Row(
      children:[
        Expanded(
          child:zones.contains(leftZone)
              ?_zone(
                  context,
                  leftZone,
                  _carZoneLabel(leftZone),
                  zonePackageGroups[leftZone]!,
                  selected,
                )
              :const SizedBox.shrink(),
        ),
        const SizedBox(width:8),
        Expanded(
          child:zones.contains(rightZone)
              ?_zone(
                  context,
                  rightZone,
                  _carZoneLabel(rightZone),
                  zonePackageGroups[rightZone]!,
                  selected,
                )
              :const SizedBox.shrink(),
        ),
      ],
    );

    return Semantics(
      key: const ValueKey('car-load-diagram'),
      container: true,
      explicitChildNodes: true,
      image: true,
      label:
          'Carro visto de cima. A frente fica na parte superior, o para-brisa indica a dianteira e o porta-malas fica na traseira.',
      child: SizedBox(
        width:double.infinity,
        child:CustomPaint(
          painter:_CarSilhouettePainter(
            fill:colors.surfaceContainerLow,
            outline:colors.outline,
            glass:colors.surfaceContainerHighest,
            tire:colors.onSurface.withValues(alpha:.72),
          ),
          child:Padding(
          padding:const EdgeInsets.fromLTRB(28,20,28,22),
          child:Column(children:[
            const SizedBox(height:8),
            const Text('FRENTE',style:TextStyle(fontWeight:FontWeight.w800,letterSpacing:1.1)),
            const SizedBox(height:12),
            Container(
              height:34,
              margin:const EdgeInsets.symmetric(horizontal:30),
              decoration:BoxDecoration(
                color:colors.surfaceContainerHighest,
                borderRadius:BorderRadius.circular(18),
                border:Border.all(color:colors.outlineVariant),
              ),
              child:Center(child:Text('PARA-BRISA',style:Theme.of(context).textTheme.labelSmall)),
            ),
            if(hasFrontZones)...[
              const SizedBox(height:12),
              zoneRow('Frente esquerda','Frente direita'),
            ],
            if(hasRearZones)...[
              const SizedBox(height:8),
              zoneRow('Traseira esquerda','Traseira direita'),
            ],
            if(hasTrunk)...[
              const SizedBox(height:8),
              _zone(
                context,
                'Porta-malas',
                'PORTA-MALAS',
                zonePackageGroups['Porta-malas']!,
                selected,
                wide:true,
              ),
            ],
            const SizedBox(height:12),
            Container(
              height:24,
              margin:const EdgeInsets.symmetric(horizontal:42),
              decoration:BoxDecoration(
                color:colors.surfaceContainerHighest,
                borderRadius:BorderRadius.circular(12),
                border:Border.all(color:colors.outlineVariant),
              ),
              child:Center(child:Text('TRASEIRA',style:Theme.of(context).textTheme.labelSmall)),
            ),
            const SizedBox(height:8),
            const Text('Toque em um compartimento para guardar os pacotes selecionados.',textAlign:TextAlign.center),
          ]),
          ),
        ),
      ),
    );
  }

  String _carZoneLabel(String zone)=>switch(zone){
    'Frente esquerda'=>'FRENTE E',
    'Frente direita'=>'FRENTE D',
    'Traseira esquerda'=>'TRASEIRA E',
    'Traseira direita'=>'TRASEIRA D',
    'Porta-malas'=>'PORTA-MALAS',
    _=>zone.toUpperCase(),
  };

  // Keep the physical meaning visible in each compartment, not only in the
  // configuration dialog. In Brazil the left-front seat is the driver's seat.
  String _zonePositionHint(String zone) {
    if (zone == 'Frente esquerda') return 'MOTORISTA';
    if (zone == 'Frente direita') return 'PASSAGEIRO';
    if (zone == 'Traseira esquerda' || zone == 'Traseira direita') {
      return 'BANCO TRASEIRO';
    }
    if (zone == 'Porta-malas' || zone == 'Baú traseiro') return 'BAGAGEM';
    if (zone == 'Bolsa lateral esquerda') return 'LADO ESQUERDO';
    if (zone == 'Bolsa lateral direita') return 'LADO DIREITO';
    if (zone == 'Mochila de entrega') return 'MOCHILA';
    return '';
  }

  IconData _zoneIcon(String zone) =>
      zone.startsWith('Frente') || zone.startsWith('Traseira')
          ? Icons.event_seat
          : Icons.work_outline;

  String _packageSemanticsLabel(DeliveryPackage package) {
    final parts = <String>[package.label];
    final recipient = package.recipient?.trim();
    if (recipient != null && recipient.isNotEmpty) {
      parts.add('Destinatário $recipient');
    }
    final trackingCode = package.shortTracking;
    if (trackingCode != null) {
      parts.add('Código de rastreio $trackingCode');
    }
    final formattedAddress = package.address.formatted.trim();
    final address = formattedAddress.isNotEmpty
        ? formattedAddress
        : package.address.raw.trim();
    if (address.isNotEmpty) {
      parts.add('Endereço $address');
    }
    return parts.join('. ');
  }

  Widget _zone(
    BuildContext context,
    String zone,
    String shortName,
    _ZonePackageGroup group,
    DeliveryPackage? selected, {
    bool wide = false,
  }) {
    final allPackages = group.allPackages;
    final packages = group.matchingPackages;
    final zonePackageIds = packages.map((package) => package.id).toSet();
    final zoneAllSelected = zonePackageIds.isNotEmpty &&
        zonePackageIds.every(selectedIds.contains);
    final activeZone=multiSelect
        ?allPackages.any((package)=>selectedIds.contains(package.id))
        :selected!=null&&_isPackageInZone(selected, zone);
    final highlighted=selected!=null||selectedIds.isNotEmpty;
    final selectedCount = multiSelect ? selectedIds.length : selected == null ? 0 : 1;
    final positionHint = _zonePositionHint(zone);
    final packageCountLabel = allPackages.length == 1
        ? '1 pacote posicionado'
        : '${allPackages.length} pacotes posicionados';
    final assignmentActionLabel = selectedCount == 0
        ? 'Selecione pacotes e toque aqui para posicioná-los.'
        : selectedCount == 1
            ? 'Toque para guardar 1 pacote neste compartimento.'
            : 'Toque para guardar $selectedCount pacotes neste compartimento.';
    final hasSearch = search.trim().isNotEmpty;
    final searchStatusLabel = hasSearch
        ? 'Filtro: ${packages.length} de ${allPackages.length} pacotes encontrados.'
        : null;
    final visibleCount = (_visibleZonePackageCount[zone] ?? _initialZonePackageCount)
        .clamp(0, packages.length)
        .toInt();
    final visiblePackages = packages.take(visibleCount).toList(growable: false);
    final remainingPackages = packages.length - visiblePackages.length;
    final nextBatch = remainingPackages < _zonePackagePageSize
        ? remainingPackages
        : _zonePackagePageSize;
    void showFewerPackages() {
      setState(() => _visibleZonePackageCount.remove(zone));
    }

    void showMorePackages() {
      setState(() {
        _visibleZonePackageCount[zone] =
            (visiblePackages.length + _zonePackagePageSize)
                .clamp(_initialZonePackageCount, packages.length)
                .toInt();
      });
    }

    final showMoreSemanticLabel = nextBatch == 1
        ? 'Mostrar o próximo pacote em $shortName'
        : 'Mostrar os próximos $nextBatch pacotes em $shortName';
    final paginationStatusLabel = remainingPackages > 0
        ? 'Exibindo ${visiblePackages.length} de ${packages.length} pacotes em $shortName. $remainingPackages restantes.'
        : 'Exibindo ${visiblePackages.length} de ${packages.length} pacotes em $shortName. Todos os pacotes deste compartimento estão visíveis.';
    final paginationStatusText =
        remainingPackages > 0 ? '$remainingPackages restantes' : 'Todos exibidos';
    return AnimatedContainer(
      duration: const Duration(milliseconds: 160),
      constraints: BoxConstraints(minHeight: wide ? 78 : 126),
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 9),
      decoration: BoxDecoration(
        color: activeZone
            ? Theme.of(context).colorScheme.primaryContainer
            : Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: activeZone
              ? Theme.of(context).colorScheme.primary
              : highlighted
                  ? Theme.of(context).colorScheme.outline
                  : Theme.of(context).colorScheme.outlineVariant,
          width: activeZone ? 2 : 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Keep the assignment tap target separate from package chips.
          // A chip tap must only select that package; it must never bubble
          // into the compartment action and move the current selection.
          Semantics(
            key: ValueKey('load-zone-assignment-$zone'),
            container: true,
            label: [
              'Compartimento $shortName',
              if (positionHint.isNotEmpty) 'Posição $positionHint',
              packageCountLabel,
              if (searchStatusLabel != null) searchStatusLabel,
              assignmentActionLabel,
            ].join('. '),
            button: true,
            onTap: () => _assign(zone),
            child: ExcludeSemantics(
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: SizedBox(
                  width: double.infinity,
                  child: InkWell(
                    onTap: () => _assign(zone),
                    borderRadius: BorderRadius.circular(10),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              Icon(
                                _zoneIcon(zone),
                                size: 17,
                                color: activeZone
                                    ? Theme.of(context).colorScheme.primary
                                    : Theme.of(context).colorScheme.onSurfaceVariant,
                              ),
                              const SizedBox(width: 5),
                              Expanded(
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      shortName,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w800,
                                        fontSize: 12,
                                      ),
                                    ),
                                    if (positionHint.isNotEmpty)
                                      Text(
                                        positionHint,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 9,
                                          letterSpacing: .45,
                                          fontWeight: FontWeight.w700,
                                          color: Theme.of(context)
                                              .colorScheme
                                              .onSurfaceVariant,
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                              if (allPackages.isNotEmpty)
                                Flexible(
                                  flex: 0,
                                  child: ConstrainedBox(
                                    constraints:
                                        const BoxConstraints(maxWidth: 36),
                                    child: FittedBox(
                                      fit: BoxFit.scaleDown,
                                      alignment: Alignment.centerRight,
                                      child: Text(
                                        hasSearch
                                            ? '${packages.length}/${allPackages.length}'
                                            : '${allPackages.length}',
                                        style: const TextStyle(
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          if (packages.isEmpty) ...[
                            const SizedBox(height: 6),
                            SizedBox(
                              height: allPackages.isEmpty ? 72 : 40,
                              child: Center(
                                child: Text(
                                  allPackages.isEmpty
                                      ? 'Vazio'
                                      : 'Sem resultados',
                                  style: const TextStyle(fontSize: 12),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (multiSelect && packages.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Semantics(
                  key: ValueKey('load-zone-select-all-$zone'),
                  container: true,
                  label: zoneAllSelected
                      ? 'Desmarcar ${packages.length} pacotes em $shortName'
                      : 'Selecionar ${packages.length} pacotes em $shortName',
                  button: true,
                  onTap: () => _toggleZoneSelection(packages),
                  child: ExcludeSemantics(
                    child: TextButton.icon(
                      onPressed: () => _toggleZoneSelection(packages),
                      icon: Icon(
                        zoneAllSelected ? Icons.deselect : Icons.select_all,
                      ),
                      label: Text(
                        zoneAllSelected
                            ? 'Desmarcar'
                            : hasSearch
                                ? 'Selecionar resultados'
                                : 'Selecionar todos',
                      ),
                    ),
                  ),
                ),
              ),
            ),
          if (packages.isNotEmpty) ...[
            const SizedBox(height: 6),
            Wrap(
              spacing: 3,
              runSpacing: 3,
              children: [
                for (final p in visiblePackages)
                  Semantics(
                    key: ValueKey('load-zone-package-${p.id}'),
                    container: true,
                    label: _packageSemanticsLabel(p),
                    hint: 'Toque para selecionar ou desmarcar este pacote.',
                    button: true,
                    selected: multiSelect
                        ? selectedIds.contains(p.id)
                        : selected?.id == p.id,
                    onTap: () => _togglePackage(p.id),
                    child: ExcludeSemantics(
                      child: InputChip(
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        selected: multiSelect
                            ? selectedIds.contains(p.id)
                            : selected?.id == p.id,
                        onSelected: (_) => _togglePackage(p.id),
                        label: Text('P${p.scanNumber.toString().padLeft(2, '0')}'),
                      ),
                    ),
                  ),
              ],
            ),
            if (packages.length > _initialZonePackageCount)
              Wrap(
                spacing: 4,
                runSpacing: 0,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (visiblePackages.length > _initialZonePackageCount)
                    Semantics(
                      key: ValueKey('load-zone-show-less-$zone'),
                      container: true,
                      label: 'Mostrar menos pacotes em $shortName',
                      button: true,
                      onTap: showFewerPackages,
                      child: ExcludeSemantics(
                        child: TextButton(
                          style: TextButton.styleFrom(
                            minimumSize: const Size(48, 48),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 8,
                            ),
                            tapTargetSize: MaterialTapTargetSize.padded,
                            visualDensity: VisualDensity.standard,
                          ),
                          onPressed: showFewerPackages,
                          child: const Text('Mostrar menos'),
                        ),
                      ),
                    ),
                  if (remainingPackages > 0)
                    Semantics(
                      key: ValueKey('load-zone-show-more-$zone'),
                      container: true,
                      label: showMoreSemanticLabel,
                      button: true,
                      onTap: showMorePackages,
                      child: ExcludeSemantics(
                        child: TextButton(
                          style: TextButton.styleFrom(
                            minimumSize: const Size(48, 48),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 8,
                            ),
                            tapTargetSize: MaterialTapTargetSize.padded,
                            visualDensity: VisualDensity.standard,
                          ),
                          onPressed: showMorePackages,
                          child: Text('Ver mais $nextBatch'),
                        ),
                      ),
                    ),
                  Semantics(
                    key: ValueKey('load-zone-pagination-status-$zone'),
                    container: true,
                    label: paginationStatusLabel,
                    liveRegion: true,
                    child: ExcludeSemantics(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Text(
                          paginationStatusText,
                          style: Theme.of(context).textTheme.labelSmall,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
          ],
        ],
      ),
    );
  }

  Widget _packageTile(BuildContext context, DeliveryPackage p, bool selected) {
    final zone = p.physicalZone?.trim();
    final address = p.address.formatted.isEmpty ? p.address.raw : p.address.formatted;
    final cs = Theme.of(context).colorScheme;

    return Semantics(
      key: ValueKey('load-unassigned-package-${p.id}'),
      container: true,
      label: _packageSemanticsLabel(p),
      hint: multiSelect
          ? 'Toque para marcar ou desmarcar este pacote. Mantenha pressionado e arraste para selecionar vários.'
          : 'Toque para selecionar este pacote. Mantenha pressionado por 1 segundo para selecionar vários.',
      button: true,
      selected: selected,
      onTap: () => _togglePackage(p.id),
      child: ExcludeSemantics(
        child: RawGestureDetector(
          behavior: HitTestBehavior.translucent,
          gestures: <Type, GestureRecognizerFactory>{
            LongPressGestureRecognizer:
                GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
              () => LongPressGestureRecognizer(
                duration: const Duration(seconds: 1),
              ),
              (recognizer) {
                recognizer.onLongPressStart = (details) =>
                    _selectionPointerDown(details.globalPosition, p.id);
              },
            ),
          },
          // Pointer movement is handled once by the ancestor Listener so long
          // drags do not run the same hit-test twice for every movement event.
          child: _TrackedPackageTile(
            packageId: p.id,
            onChanged: _registerTileBox,
            child: Card(
              margin: const EdgeInsets.only(bottom: 6),
              color: selected ? cs.inverseSurface : null,
              child: ListTile(
                selected: selected,
                selectedColor: selected ? cs.onInverseSurface : null,
                leading: CircleAvatar(
                  radius: 24,
                  backgroundColor:
                      selected ? cs.onInverseSurface : cs.primaryContainer,
                  foregroundColor: selected ? cs.inverseSurface : null,
                  child: Text(
                    p.scanNumber.toString().padLeft(2, '0'),
                    style: const TextStyle(fontWeight: FontWeight.w900),
                  ),
                ),
                title: Text(
                  p.label,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                subtitle: Text(
                  _isMoto
                      ? (_hasActiveZone(p)
                          ? '$zone\n$address'
                          : 'Sem posição na moto\n$address')
                      : (_hasActiveZone(p)
                          ? '$zone\n$address'
                          : 'Sem posição no carro\n$address'),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: _isMoto
                    ? null
                    : (_hasActiveZone(p)
                        ? const Chip(label: Text('OK'))
                        : const Chip(label: Text('Falta'))),
                onTap: () => _togglePackage(p.id),
              ),
            ),
          ),
        ),
      ),
    );
  }
}



class _LoadPackageSearchIndex {
  _LoadPackageSearchIndex({
    required this.scanNumber,
    required this.trackingCode,
    required this.recipient,
    required this.address,
    required this.normalizedLabel,
    required this.compactLabel,
    required this.compactTrackingCode,
    required this.normalizedRecipient,
    required this.compactRecipient,
    required this.normalizedFormattedAddress,
    required this.compactFormattedAddress,
    required this.normalizedRawAddress,
    required this.compactRawAddress,
  });

  factory _LoadPackageSearchIndex.create(
    DeliveryPackage package,
    String Function(String) normalize,
    String Function(String) compact,
  ) {
    final scanNumber = package.scanNumber;
    final label = package.label;
    final trackingCode = package.trackingCode ?? '';
    final recipient = package.recipient ?? '';
    final address = package.address;
    final formattedAddress = address.formatted;
    final rawAddress = address.raw;

    String compacted(String value) => compact(normalize(value));

    return _LoadPackageSearchIndex(
      scanNumber: scanNumber,
      trackingCode: trackingCode,
      recipient: recipient,
      address: address,
      normalizedLabel: normalize(label),
      compactLabel: compacted(label),
      compactTrackingCode: compacted(trackingCode),
      normalizedRecipient: normalize(recipient),
      compactRecipient: compacted(recipient),
      normalizedFormattedAddress: normalize(formattedAddress),
      compactFormattedAddress: compacted(formattedAddress),
      normalizedRawAddress: normalize(rawAddress),
      compactRawAddress: compacted(rawAddress),
    );
  }

  // AddressData is immutable. Retaining its identity lets cache validation
  // avoid rebuilding AddressData.formatted for every package on every key.
  // Replacing an address creates a new instance and invalidates this entry.
  final int scanNumber;
  final String trackingCode;
  final String recipient;
  final AddressData address;
  final String normalizedLabel;
  final String compactLabel;
  final String compactTrackingCode;
  final String normalizedRecipient;
  final String compactRecipient;
  final String normalizedFormattedAddress;
  final String compactFormattedAddress;
  final String normalizedRawAddress;
  final String compactRawAddress;

  bool matchesPackage(DeliveryPackage package) =>
      scanNumber == package.scanNumber &&
      trackingCode == (package.trackingCode ?? '') &&
      recipient == (package.recipient ?? '') &&
      identical(address, package.address);
}

class _LoadSearchQuery {
  const _LoadSearchQuery({
    required this.normalized,
    required this.compact,
  });

  final String normalized;
  final String compact;
}

class _ZonePackageGroup {
  final List<DeliveryPackage> allPackages = <DeliveryPackage>[];
  final List<DeliveryPackage> matchingPackages = <DeliveryPackage>[];
}

class _LoadScreenSnapshot {
  const _LoadScreenSnapshot({
    required this.route,
    required this.visibleRoute,
    required this.zonePackageGroups,
    required this.hasMatchingAssignedPackage,
    required this.selectedPackage,
    required this.removableIds,
    required this.assignedCount,
    required this.organized,
  });

  final List<DeliveryPackage> route;
  final List<DeliveryPackage> visibleRoute;
  final Map<String, _ZonePackageGroup> zonePackageGroups;
  final bool hasMatchingAssignedPackage;
  final DeliveryPackage? selectedPackage;
  final Set<String> removableIds;
  final int assignedCount;
  final bool organized;
}

class _CarSilhouettePainter extends CustomPainter {
  final Color fill, outline, glass, tire;

  const _CarSilhouettePainter({
    required this.fill,
    required this.outline,
    required this.glass,
    required this.tire,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;

    final sx = size.width / 360;
    final sy = size.height / 560;
    double x(double value) => size.width * value;
    double y(double value) => size.height * value;

    // Top-down body with a rounded hood, cabin and rear bumper. The organizer
    // cards are painted above this silhouette, so the physical side details
    // remain visible around the selectable compartments without intercepting
    // any package taps.
    final body = Path()
      ..moveTo(x(.36), y(.025))
      ..quadraticBezierTo(x(.50), y(-.005), x(.64), y(.025))
      ..lineTo(x(.80), y(.065))
      ..quadraticBezierTo(x(.92), y(.095), x(.925), y(.18))
      ..lineTo(x(.925), y(.84))
      ..quadraticBezierTo(x(.91), y(.955), x(.72), y(.985))
      ..quadraticBezierTo(x(.50), y(1.005), x(.28), y(.985))
      ..quadraticBezierTo(x(.09), y(.955), x(.075), y(.84))
      ..lineTo(x(.075), y(.18))
      ..quadraticBezierTo(x(.08), y(.095), x(.20), y(.065))
      ..close();

    canvas.drawShadow(
      body,
      outline.withValues(alpha: .18),
      8 * sx,
      true,
    );
    canvas.drawPath(body, Paint()..color = fill);
    canvas.drawPath(
      body,
      Paint()
        ..color = outline
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2 * sx,
    );

    final tirePaint = Paint()..color = tire;
    final wheelInsetPaint = Paint()
      ..color = fill.withValues(alpha: .78);
    for (final top in [.205, .705]) {
      for (final left in [.025, .925]) {
        final wheel = RRect.fromRectAndRadius(
          Rect.fromLTWH(x(left), y(top), 18 * sx, 54 * sy),
          Radius.circular(7 * sx),
        );
        canvas.drawRRect(wheel, tirePaint);
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(
              x(left) + 4 * sx,
              y(top) + 7 * sy,
              10 * sx,
              40 * sy,
            ),
            Radius.circular(4 * sx),
          ),
          wheelInsetPaint,
        );
      }
    }

    // Side mirrors and door seams make the left/right orientation obvious.
    final detailPaint = Paint()
      ..color = outline.withValues(alpha: .72)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.35 * sx
      ..strokeCap = StrokeCap.round;
    for (final left in [.035, .915]) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x(left), y(.115), 18 * sx, 30 * sy),
          Radius.circular(7 * sx),
        ),
        Paint()..color = outline,
      );
    }
    canvas.drawLine(Offset(x(.105), y(.31)), Offset(x(.105), y(.68)), detailPaint);
    canvas.drawLine(Offset(x(.895), y(.31)), Offset(x(.895), y(.68)), detailPaint);
    canvas.drawLine(Offset(x(.20), y(.515)), Offset(x(.80), y(.515)), detailPaint);

    // Front windshield and rear glass use the same theme surface treatment.
    final windshield = Path()
      ..moveTo(x(.29), y(.095))
      ..quadraticBezierTo(x(.50), y(.075), x(.71), y(.095))
      ..quadraticBezierTo(x(.77), y(.105), x(.79), y(.205))
      ..quadraticBezierTo(x(.50), y(.235), x(.21), y(.205))
      ..quadraticBezierTo(x(.23), y(.12), x(.29), y(.095))
      ..close();
    final rearWindow = Path()
      ..moveTo(x(.21), y(.785))
      ..quadraticBezierTo(x(.50), y(.755), x(.79), y(.785))
      ..lineTo(x(.73), y(.91))
      ..quadraticBezierTo(x(.50), y(.935), x(.27), y(.91))
      ..close();

    final glassPaint = Paint()..color = glass;
    final glassOutline = Paint()
      ..color = outline.withValues(alpha: .78)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.35 * sx;
    for (final window in [windshield, rearWindow]) {
      canvas.drawPath(window, glassPaint);
      canvas.drawPath(window, glassOutline);
    }

    // Headlights, tail lights and bumpers distinguish the front from the rear.
    final lightPaint = Paint()..color = glass.withValues(alpha: .95);
    for (final left in [.205, .705]) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x(left), y(.045), 22 * sx, 7 * sy),
          Radius.circular(3.5 * sy),
        ),
        lightPaint,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x(left), y(.948), 22 * sx, 7 * sy),
          Radius.circular(3.5 * sy),
        ),
        Paint()..color = tire.withValues(alpha: .8),
      );
    }
    final bumperPaint = Paint()
      ..color = outline.withValues(alpha: .65)
      ..strokeWidth = 2 * sx
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(
      Offset(x(.37), y(.018)),
      Offset(x(.63), y(.018)),
      bumperPaint,
    );
    canvas.drawLine(
      Offset(x(.37), y(.982)),
      Offset(x(.63), y(.982)),
      bumperPaint,
    );
  }

  @override
  bool shouldRepaint(covariant _CarSilhouettePainter oldDelegate) =>
      fill != oldDelegate.fill ||
      outline != oldDelegate.outline ||
      glass != oldDelegate.glass ||
      tire != oldDelegate.tire;
}


class _TrackedPackageTile extends SingleChildRenderObjectWidget {
  const _TrackedPackageTile({
    required this.packageId,
    required this.onChanged,
    required super.child,
  });

  final String packageId;
  final void Function(String id, RenderBox box, bool attached) onChanged;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _TrackedPackageTileRenderBox(packageId, onChanged);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _TrackedPackageTileRenderBox renderObject,
  ) {
    renderObject.updateRegistration(packageId, onChanged);
  }
}

class _TrackedPackageTileRenderBox extends RenderProxyBox {
  _TrackedPackageTileRenderBox(this.packageId, this.onChanged);

  String packageId;
  void Function(String id, RenderBox box, bool attached) onChanged;

  void updateRegistration(
    String nextPackageId,
    void Function(String id, RenderBox box, bool attached) nextOnChanged,
  ) {
    if (packageId != nextPackageId) {
      onChanged(packageId, this, false);
      packageId = nextPackageId;
    }
    onChanged = nextOnChanged;
    if (attached) onChanged(packageId, this, true);
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    onChanged(packageId, this, true);
  }

  @override
  void detach() {
    onChanged(packageId, this, false);
    super.detach();
  }
}

class _MotorcycleSilhouettePainter extends CustomPainter {
  final Color fill, outline, glass, tire;

  const _MotorcycleSilhouettePainter({
    required this.fill,
    required this.outline,
    required this.glass,
    required this.tire,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;

    final sx = size.width / 92;
    final sy = size.height / 136;
    Offset point(double x, double y) =>
        Offset(size.width * x, size.height * y);
    RRect rounded(
      double left,
      double top,
      double right,
      double bottom,
      double radius,
    ) =>
        RRect.fromRectAndRadius(
          Rect.fromLTRB(
            size.width * left,
            size.height * top,
            size.width * right,
            size.height * bottom,
          ),
          Radius.circular(radius * sx),
        );

    final tirePaint = Paint()..color = tire;
    final tireInsetPaint = Paint()..color = fill.withValues(alpha: .78);
    for (final wheel in [
      rounded(.405, .015, .595, .215, 9),
      rounded(.415, .795, .585, .985, 9),
    ]) {
      canvas.drawRRect(wheel, tirePaint);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          wheel.outerRect.deflate(3.2 * sx),
          Radius.circular(6 * sx),
        ),
        tireInsetPaint,
      );
    }

    final framePaint = Paint()
      ..color = outline.withValues(alpha: .9)
      ..strokeWidth = 3 * sx
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    final fineFramePaint = Paint()
      ..color = outline.withValues(alpha: .65)
      ..strokeWidth = 1.4 * sx
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;

    // Handlebar, mirrors and fork establish the front of the motorcycle.
    canvas.drawLine(point(.20, .175), point(.80, .175), framePaint);
    canvas.drawLine(point(.40, .17), point(.445, .315), framePaint);
    canvas.drawLine(point(.60, .17), point(.555, .315), framePaint);
    for (final x in [.20, .80]) {
      canvas.drawOval(
        Rect.fromCenter(
          center: point(x, .105),
          width: 10 * sx,
          height: 8 * sy,
        ),
        Paint()..color = glass,
      );
      canvas.drawOval(
        Rect.fromCenter(
          center: point(x, .105),
          width: 10 * sx,
          height: 8 * sy,
        ),
        fineFramePaint,
      );
    }
    canvas.drawRRect(
      rounded(.435, .105, .565, .155, 4),
      Paint()..color = glass,
    );

    // Fuel tank and seat are separate shapes so the top-down silhouette reads
    // clearly even when the side-bag compartments are displayed beside it.
    final tank = Path()
      ..moveTo(point(.5, .275).dx, point(.5, .275).dy)
      ..cubicTo(
        size.width * .30,
        size.height * .30,
        size.width * .30,
        size.height * .42,
        size.width * .355,
        size.height * .505,
      )
      ..quadraticBezierTo(
        size.width * .40,
        size.height * .585,
        size.width * .50,
        size.height * .615,
      )
      ..quadraticBezierTo(
        size.width * .60,
        size.height * .585,
        size.width * .645,
        size.height * .505,
      )
      ..cubicTo(
        size.width * .70,
        size.height * .42,
        size.width * .70,
        size.height * .30,
        size.width * .50,
        size.height * .275,
      )
      ..close();
    canvas.drawShadow(tank, outline.withValues(alpha: .16), 3 * sx, true);
    canvas.drawPath(tank, Paint()..color = fill);
    canvas.drawPath(tank, fineFramePaint);

    canvas.drawRRect(
      rounded(.385, .605, .615, .785, 8),
      Paint()..color = outline.withValues(alpha: .24),
    );
    canvas.drawRRect(
      rounded(.385, .605, .615, .785, 8),
      fineFramePaint,
    );

    // Engine, foot pegs and rear carrier add physical detail without competing
    // with the selectable package compartments.
    canvas.drawRRect(
      rounded(.385, .475, .615, .645, 7),
      Paint()..color = glass,
    );
    canvas.drawRRect(
      rounded(.385, .475, .615, .645, 7),
      fineFramePaint,
    );
    canvas.drawLine(point(.385, .64), point(.235, .69), framePaint);
    canvas.drawLine(point(.615, .64), point(.765, .69), framePaint);
    canvas.drawLine(point(.235, .69), point(.17, .69), fineFramePaint);
    canvas.drawLine(point(.765, .69), point(.83, .69), fineFramePaint);
    canvas.drawLine(point(.43, .79), point(.57, .79), fineFramePaint);
    canvas.drawLine(point(.43, .81), point(.57, .81), fineFramePaint);

    final rearLight = Paint()..color = glass;
    canvas.drawRRect(rounded(.445, .86, .555, .905, 3), rearLight);
    canvas.drawRRect(
      rounded(.445, .86, .555, .905, 3),
      fineFramePaint,
    );

    // A subtle center line keeps the front-to-rear direction legible.
    canvas.drawLine(
      point(.5, .215),
      point(.5, .265),
      fineFramePaint,
    );
    canvas.drawLine(
      point(.5, .785),
      point(.5, .86),
      fineFramePaint,
    );
  }

  @override
  bool shouldRepaint(covariant _MotorcycleSilhouettePainter oldDelegate) =>
      fill != oldDelegate.fill ||
      outline != oldDelegate.outline ||
      glass != oldDelegate.glass ||
      tire != oldDelegate.tire;
}

