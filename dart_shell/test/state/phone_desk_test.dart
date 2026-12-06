import 'package:denial_desktop/src/state/phone_desk.dart';
import 'package:denial_desktop/src/state/phone_desk_input.dart';
import 'package:denial_desktop/src/state/reference_shell_profile.dart';
import 'package:denial_flutter_sdk/input.dart';
import 'package:denial_flutter_sdk/models.dart';
import 'package:denial_flutter_sdk/platform.dart';
import 'package:denial_flutter_sdk/state.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the phone sees its panel alone, from its own origin', () {
    final split = PhoneDeskLayout(phone: _phone(), desks: [_desk()]);
    final layout = _layout();

    final phone = split.phoneLayout(layout);
    expect(phone.outputs.single.logicalRect, Offset.zero & phoneRect.size);
    expect(phone.logicalSize, phoneRect.size);
    expect(phone.systemBarMonitorId, -1);

    final desk = split.deskLayout(layout);
    expect(desk.outputs.map((output) => output.monitorId), [2]);
    expect(desk.tickerMonitorId, 2);
    expect(split.isDeskMonitor(1), isFalse);
    expect(split.isDeskMonitor(2), isTrue);
  });

  test('composer moves the phone into the scene and ranks it first', () {
    final bridge = _RecordingBridge();
    final composer = PhoneDeskInputComposer(bridge);
    final phoneWindow = _window(objectId: 3);
    final deskWindow = _window(objectId: 7);

    composer.publishPhone(
      InputLayoutSnapshot(
        epoch: 1,
        shellRegions: const [Rect.fromLTWH(0, 0, 400, 48)],
        windows: [
          InputWindowRegion(
            window: phoneWindow,
            rect: const Rect.fromLTWH(0, 48, 400, 852),
            sourceRect: const Rect.fromLTWH(0, 0, 400, 852),
            z: 0,
          ),
        ],
        edgeSwipeRegions: const [
          InputEdgeSwipeRegion(
            rect: Rect.fromLTWH(0, 48, 20, 852),
            edge: InputEdge.left,
          ),
        ],
        visibleSurfaceIds: const [3],
        mobilePresentation: true,
      ),
      phoneRect.topLeft,
    );
    expect(bridge.published, isEmpty, reason: 'waits for the desk');

    composer.publishDesk(
      InputLayoutSnapshot(
        epoch: 1,
        shellRegions: const [Rect.fromLTWH(0, 0, 1920, 1080)],
        windows: [
          InputWindowRegion(
            window: deskWindow,
            rect: const Rect.fromLTWH(100, 100, 800, 600),
            sourceRect: const Rect.fromLTWH(0, 0, 800, 600),
            z: 2000000000,
          ),
        ],
        visibleSurfaceIds: const [7],
        keyboardCapture: true,
        mobilePresentation: false,
      ),
    );

    final snapshot = bridge.published.single;
    expect(snapshot.shellRegions, const [
      Rect.fromLTWH(1920, 0, 400, 48),
      Rect.fromLTWH(0, 0, 1920, 1080),
    ]);
    expect(snapshot.windows.map((region) => region.window.objectId), [3, 7]);
    expect(snapshot.windows.map((region) => region.z), [1, 0]);
    expect(
      snapshot.windows.first.rect,
      const Rect.fromLTWH(1920, 48, 400, 852),
    );
    expect(
      snapshot.windows.first.sourceRect,
      const Rect.fromLTWH(0, 0, 400, 852),
    );
    expect(snapshot.windows.last.rect, const Rect.fromLTWH(100, 100, 800, 600));
    expect(
      snapshot.edgeSwipeRegions.single.rect,
      const Rect.fromLTWH(1920, 48, 20, 852),
    );
    expect(snapshot.visibleSurfaceIds.toSet(), {3, 7});
    expect(snapshot.keyboardCapture, isTrue);
    expect(snapshot.mobilePresentation, isTrue);

    composer.publishDesk(
      InputLayoutSnapshot(
        epoch: 2,
        shellRegions: const [Rect.fromLTWH(0, 0, 1920, 1080)],
        windows: [
          InputWindowRegion(
            window: deskWindow,
            rect: const Rect.fromLTWH(100, 100, 800, 600),
            sourceRect: const Rect.fromLTWH(0, 0, 800, 600),
            z: 2000000000,
          ),
        ],
        visibleSurfaceIds: const [7],
        keyboardCapture: true,
        mobilePresentation: false,
      ),
    );
    expect(bridge.published, hasLength(1), reason: 'same routing');
  });

  test('monitors alone show the desktop only beside a built-in panel', () {
    // The phone's panel is connected and dark beside the monitor: the phone
    // screen setting, the closed lid or `disabled=`.
    expect(layoutForcesDesktop([_desk()], builtInPanelConnected: true), isTrue);
    // A machine without a built-in panel keeps the selected presentation.
    expect(
      layoutForcesDesktop([_desk()], builtInPanelConnected: false),
      isFalse,
    );
    expect(
      layoutForcesDesktop([_phone()], builtInPanelConnected: true),
      isFalse,
    );
    // Several outputs force the desktop, as before.
    for (final connected in [true, false]) {
      expect(
        layoutForcesDesktop([
          _phone(),
          _desk(),
        ], builtInPanelConnected: connected),
        isTrue,
      );
    }
    // Nothing shown yet, or only an input deck, forces nothing.
    expect(layoutForcesDesktop(const [], builtInPanelConnected: true), isFalse);
    expect(
      layoutForcesDesktop([_deck()], builtInPanelConnected: true),
      isFalse,
    );
  });

  test('only a connected built-in panel in the snapshot counts', () {
    expect(connectsBuiltInPanel(_snapshot([_control('DP-1')])), isFalse);
    expect(
      connectsBuiltInPanel(_snapshot([_control('DSI-1', connected: false)])),
      isFalse,
    );
    // Lit or not: the display layout says whether the panel is lit.
    expect(
      connectsBuiltInPanel(_snapshot([_control('DSI-1', enabled: true)])),
      isTrue,
    );
  });

  test('a virtual machine with one virtual output keeps the phone', () async {
    final container = _session(
      [_monitor('Virtual-1')],
      reads: [
        _snapshot([_control('Virtual-1', enabled: true)]),
      ],
    );
    await _settle();
    expect(container.read(desktopForcedProvider), isFalse);
    expect(
      container.read(effectiveShellPresentationProvider),
      ReferenceShellProfile.mobile,
    );
  });

  test('a monitor beside a connected dark panel runs the desktop', () async {
    final container = _session([_desk()], reads: [_docked]);
    // Until the snapshot arrives a lone monitor keeps the phone.
    expect(container.read(desktopForcedProvider), isFalse);
    await _settle();
    expect(container.read(desktopForcedProvider), isTrue);
    expect(
      container.read(effectiveShellPresentationProvider),
      ReferenceShellProfile.desktop,
    );
  });

  test('a failed snapshot read is retried', () async {
    final container = _session([_desk()], reads: [null, _docked]);
    await _settle();
    expect(container.read(desktopForcedProvider), isFalse);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(container.read(desktopForcedProvider), isTrue);
  });

  test('a new display topology reads the snapshot again', () async {
    final container = _session(
      [_desk()],
      reads: [
        _snapshot([_control('DP-1', enabled: true)]),
        _docked,
      ],
    );
    await _settle();
    expect(container.read(desktopForcedProvider), isFalse);

    final layout =
        container.read(displayLayoutProvider.notifier) as _FixedLayout;
    layout.show(_layoutOf([_desk()], epoch: 2));
    await _settle();
    expect(container.read(desktopForcedProvider), isTrue);
  });

  test('the last answer stays across undocking and docking again', () async {
    final container = _session([_desk()], reads: [_docked, null]);
    await _settle();
    expect(container.read(desktopForcedProvider), isTrue);

    final layout =
        container.read(displayLayoutProvider.notifier) as _FixedLayout;
    layout.show(_layoutOf([_phone()], epoch: 2));
    await _settle();
    expect(container.read(desktopForcedProvider), isFalse);

    // Docked again: the desktop shows at once, and a failed read keeps it.
    layout.show(_layoutOf([_desk()], epoch: 3));
    expect(container.read(desktopForcedProvider), isTrue);
    await _settle();
    expect(container.read(desktopForcedProvider), isTrue);
  });

  test('failed reads stop after the last retry until the topology changes', () {
    fakeAsync((async) {
      final container = _session([_desk()], reads: [null]);
      final bridge = container.read(denialBridgeProvider) as _SnapshotBridge;
      async.flushMicrotasks();
      async.elapse(const Duration(seconds: 30));
      // The first read and one retry per backoff step.
      expect(bridge.count, 6);
      async.elapse(const Duration(minutes: 5));
      expect(bridge.count, 6);
      expect(container.read(desktopForcedProvider), isFalse);

      final layout =
          container.read(displayLayoutProvider.notifier) as _FixedLayout;
      layout.show(_layoutOf([_desk()], epoch: 2));
      async.flushMicrotasks();
      expect(bridge.count, 7);
    });
  });

  test('the panel coming back brings the selected presentation back', () async {
    final container = _session([_desk()], reads: [_docked]);
    await _settle();
    expect(
      container.read(effectiveShellPresentationProvider),
      ReferenceShellProfile.desktop,
    );

    final layout =
        container.read(displayLayoutProvider.notifier) as _FixedLayout;
    layout.show(_layoutOf([_phone()]));
    expect(container.read(desktopForcedProvider), isFalse);
    expect(
      container.read(effectiveShellPresentationProvider),
      ReferenceShellProfile.mobile,
    );

    // Beside a desk the phone keeps the mobile shell.
    layout.show(_layout());
    expect(container.read(phoneDeskProvider), isNotNull);
    expect(container.read(desktopForcedProvider), isFalse);
    expect(
      container.read(effectiveShellPresentationProvider),
      ReferenceShellProfile.mobile,
    );
  });

  test('the presentation switch hides while the layout forces the desktop', () {
    final single = _layoutOf([_desk()]);
    expect(
      offersPresentationSwitch(desktopForced: true, layout: single),
      isFalse,
    );
    expect(
      offersPresentationSwitch(desktopForced: false, layout: single),
      isTrue,
    );
    expect(
      offersPresentationSwitch(desktopForced: false, layout: _layout()),
      isFalse,
    );
  });
}

/// A mobile session showing [outputs]. Its output-control snapshot reads
/// return [reads] in turn, the last one again; null fails a read.
ProviderContainer _session(
  List<DisplayOutput> outputs, {
  required List<DenialOutputConfiguration?> reads,
}) {
  TestWidgetsFlutterBinding.ensureInitialized();
  final bridge = _SnapshotBridge(reads);
  addTearDown(bridge.dispose);
  final container = ProviderContainer.test(
    overrides: [
      denialBridgeProvider.overrideWithValue(bridge),
      referenceShellProfileProvider.overrideWithValue(
        ReferenceShellProfile.mobile,
      ),
      displayLayoutProvider.overrideWith(
        () => _FixedLayout(_layoutOf(outputs)),
      ),
    ],
  );
  container.listen(desktopForcedProvider, (_, _) {});
  return container;
}

/// Lets pending snapshot reads finish.
Future<void> _settle() => Future<void>.delayed(Duration.zero);

class _SnapshotBridge extends DenialBridge {
  _SnapshotBridge(this.reads);

  final List<DenialOutputConfiguration?> reads;
  var count = 0;

  @override
  Future<DenialOutputConfiguration> readOutputConfiguration() async {
    final read = reads[count.clamp(0, reads.length - 1)];
    count += 1;
    if (read == null) {
      throw const DenialOutputControlException('unavailable', 'no socket');
    }
    return read;
  }
}

/// DP-1 lit beside a connected, dark DSI-1.
final _docked = _snapshot([_control('DP-1', enabled: true), _control('DSI-1')]);

DenialOutputConfiguration _snapshot(List<DenialOutput> outputs) =>
    DenialOutputConfiguration(
      serial: 1,
      capabilities: const DenialOutputCapabilities(
        apply: true,
        enable: true,
        position: true,
        mode: true,
        scale: true,
        transform: true,
        scrollingLayoutAxis: true,
        adaptiveSync: true,
        persistent: true,
      ),
      outputs: outputs,
    );

/// A connector in the output-control snapshot; a dark one by default.
DenialOutput _control(
  String name, {
  bool connected = true,
  bool enabled = false,
}) => DenialOutput(
  name: name,
  description: name,
  connected: connected,
  enabled: enabled,
  powered: enabled,
  x: 0,
  y: 0,
  logicalWidth: 1,
  logicalHeight: 1,
  scale: 1,
  transform: DenialOutputTransform.normal,
  scrollingLayoutAxis: DenialScrollingLayoutAxis.auto,
  adaptiveSyncSupported: false,
  adaptiveSync: false,
  currentMode: null,
  modes: const [],
);

class _FixedLayout extends DisplayLayoutController {
  _FixedLayout(this.initial);

  final DisplayLayout initial;

  @override
  DisplayLayout? build() => initial;

  void show(DisplayLayout layout) => state = layout;
}

DisplayLayout _layoutOf(List<DisplayOutput> outputs, {int epoch = 1}) =>
    DisplayLayout(
      epoch: epoch,
      globalOrigin: Offset.zero,
      logicalSize: const Size(1920, 1080),
      pixelSize: const Size(1920, 1080),
      engineScale: 1,
      tickerMonitorId: outputs.isEmpty ? -1 : outputs.first.monitorId,
      systemBarMonitorId: -1,
      systemBarSide: SystemBarSide.hidden,
      outputs: outputs,
    );

DisplayOutput _monitor(String name) => DisplayOutput(
  monitorId: 4,
  name: name,
  logicalRect: const Rect.fromLTWH(0, 0, 1280, 800),
  pixelSize: const Size(1280, 800),
  scale: 1,
  refreshRate: 60,
);

DisplayOutput _deck() => const DisplayOutput(
  monitorId: 3,
  name: 'DP-2',
  logicalRect: Rect.fromLTWH(0, 1080, 1920, 600),
  pixelSize: Size(1920, 600),
  scale: 1,
  refreshRate: 60,
  inputOnly: true,
);

DisplayOutput _phone() => const DisplayOutput(
  monitorId: 1,
  name: 'DSI-1',
  logicalRect: phoneRect,
  pixelSize: Size(1200, 2700),
  scale: 3,
  refreshRate: 120,
);

const phoneRect = Rect.fromLTWH(1920, 0, 400, 900);

DisplayOutput _desk() => const DisplayOutput(
  monitorId: 2,
  name: 'DP-1',
  logicalRect: Rect.fromLTWH(0, 0, 1920, 1080),
  pixelSize: Size(1920, 1080),
  scale: 1,
  refreshRate: 60,
);

DisplayLayout _layout() => DisplayLayout(
  epoch: 1,
  globalOrigin: Offset.zero,
  logicalSize: const Size(2320, 1080),
  pixelSize: const Size(3120, 2700),
  engineScale: 1,
  tickerMonitorId: 1,
  systemBarMonitorId: -1,
  systemBarSide: SystemBarSide.hidden,
  outputs: [_phone(), _desk()],
);

DenialWindow _window({required int objectId}) => DenialWindow(
  objectId: objectId,
  objectKind: 'xdg',
  surfaceId: objectId,
  windowId: objectId,
  textureId: objectId,
  title: 'app',
  appId: 'app',
  width: 100,
  height: 100,
  surfaceX: 0,
  surfaceY: 0,
  surfaceWidth: 100,
  surfaceHeight: 100,
  textureSourceX: 0,
  textureSourceY: 0,
  textureSourceWidth: 100,
  textureSourceHeight: 100,
  geometryX: 0,
  geometryY: 0,
  geometryWidth: 100,
  geometryHeight: 100,
  monitorId: 1,
  transform: 0,
  scale120: 120,
  contentX: 0,
  contentY: 0,
  contentWidth: 100,
  contentHeight: 100,
  contentKind: DenialWindowContentKind.surfaceTree,
);

class _RecordingBridge extends DenialBridge {
  final published = <InputLayoutSnapshot>[];

  @override
  bool publishInputLayout(InputLayoutSnapshot snapshot) {
    published.add(snapshot);
    return true;
  }
}
