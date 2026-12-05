import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:denial_flutter_sdk/models.dart';
import 'package:denial_flutter_sdk/platform.dart';
import 'package:denial_flutter_sdk/state.dart';

import 'reference_shell_presentation.dart';
import 'reference_shell_profile.dart';

/// Built-in panels, as the compositor names them.
bool isInternalPanel(String name) =>
    name.startsWith('DSI-') ||
    name.startsWith('eDP-') ||
    name.startsWith('LVDS-');

/// A phone with a monitor plugged in. The built-in panel keeps the mobile
/// shell; every other output is a desk that runs the desktop shell. The
/// compositor applies the same split to windows: a window on the phone fills
/// it, a window on a desk keeps desktop placement.
@immutable
class PhoneDeskLayout {
  const PhoneDeskLayout({required this.phone, required this.desks});

  final DisplayOutput phone;
  final List<DisplayOutput> desks;

  /// The phone's panel in scene coordinates.
  Rect get phoneRect => phone.logicalRect;

  bool isDeskMonitor(int monitorId) =>
      desks.any((desk) => desk.monitorId == monitorId);

  bool onDesk(DenialWindow window) => isDeskMonitor(window.monitorId);

  DisplayOutput? deskAt(Offset point) {
    for (final desk in desks) {
      if (desk.logicalRect.contains(point)) return desk;
    }
    return null;
  }

  /// [layout] as the desktop shell sees it: the desks alone, in scene
  /// coordinates.
  DisplayLayout deskLayout(DisplayLayout layout) {
    final barIds = layout.effectiveSystemBarMonitorIds
        .where(isDeskMonitor)
        .toList(growable: false);
    final ticker = isDeskMonitor(layout.tickerMonitorId)
        ? layout.tickerMonitorId
        : desks.first.monitorId;
    return DisplayLayout(
      epoch: layout.epoch,
      globalOrigin: layout.globalOrigin,
      logicalSize: layout.logicalSize,
      pixelSize: layout.pixelSize,
      engineScale: layout.engineScale,
      tickerMonitorId: ticker,
      systemBarMonitorId: barIds.contains(layout.systemBarMonitorId)
          ? layout.systemBarMonitorId
          : barIds.isEmpty
          ? -1
          : barIds.first,
      systemBarMonitorIds: barIds,
      systemBarSide: layout.systemBarSide,
      systemBarThickness: layout.systemBarThickness,
      maximizePadding: layout.maximizePadding,
      outputs: desks,
      shellMetrics: layout.shellMetrics,
      // Every reservation stays, so per-output thicknesses keep their order;
      // each keeps the desks among its outputs.
      edgeReservations: [
        for (final reservation in layout.edgeReservations)
          EdgeReservation(
            side: reservation.side,
            thickness: reservation.thickness,
            monitorIds: reservation.monitorIds
                .where(isDeskMonitor)
                .toList(growable: false),
          ),
      ],
    );
  }

  /// [layout] as the mobile shell sees it: the phone alone, at the origin of
  /// its own part of the scene.
  DisplayLayout phoneLayout(DisplayLayout layout) {
    final size = phone.logicalRect.size;
    return DisplayLayout(
      epoch: layout.epoch,
      globalOrigin: layout.globalOrigin + phone.logicalRect.topLeft,
      logicalSize: size,
      pixelSize: phone.pixelSize,
      engineScale: phone.scale,
      tickerMonitorId: phone.monitorId,
      systemBarMonitorId: -1,
      systemBarSide: SystemBarSide.hidden,
      outputs: <DisplayOutput>[
        DisplayOutput(
          monitorId: phone.monitorId,
          name: phone.name,
          logicalRect: Offset.zero & size,
          pixelSize: phone.pixelSize,
          scale: phone.scale,
          refreshRate: phone.refreshRate,
          activeWorkspace: phone.activeWorkspace,
        ),
      ],
    );
  }

  @override
  bool operator ==(Object other) =>
      other is PhoneDeskLayout &&
      other.phone.monitorId == phone.monitorId &&
      other.phoneRect == phoneRect &&
      other.desks.length == desks.length &&
      Iterable<int>.generate(desks.length).every(
        (index) =>
            other.desks[index].monitorId == desks[index].monitorId &&
            other.desks[index].logicalRect == desks[index].logicalRect,
      );

  @override
  int get hashCode => Object.hash(
    phone.monitorId,
    phoneRect,
    Object.hashAll(desks.map((desk) => desk.monitorId)),
  );
}

/// The split while the mobile shell shares the session with a desk, else
/// null: the whole session is the phone, or the desktop.
final phoneDeskProvider = Provider<PhoneDeskLayout?>((ref) {
  if (ref.watch(referenceShellPresentationProvider) !=
      ReferenceShellProfile.mobile) {
    return null;
  }
  final outputs =
      ref.watch(displayLayoutProvider)?.outputs ?? const <DisplayOutput>[];
  DisplayOutput? phone;
  final desks = <DisplayOutput>[];
  for (final output in outputs) {
    if (isInternalPanel(output.name)) {
      phone ??= output;
    } else if (!output.inputOnly) {
      desks.add(output);
    }
  }
  if (phone == null || desks.isEmpty) return null;
  return PhoneDeskLayout(
    phone: phone,
    desks: List<DisplayOutput>.unmodifiable(desks),
  );
});

/// Whether a display layout of [outputs] shows the desktop whatever
/// presentation the user selected, when no phone shares the session with a
/// desk. Several outputs run the desktop shell on all of them.
///
/// A layout that shows monitors alone does too, but only on a machine with a
/// built-in panel ([builtInPanelConnected]): the panel is connected and the
/// layout leaves it out, so it is dark, whatever keeps it dark (the phone
/// screen setting beside a monitor, the closed lid or the saved display
/// preferences). A machine without a built-in panel, such as a virtual
/// machine or a tablet whose panel is not a `DSI-`, `eDP-` or `LVDS-`
/// connector, keeps the presentation the user selected.
bool layoutForcesDesktop(
  List<DisplayOutput> outputs, {
  required bool builtInPanelConnected,
}) =>
    outputs.length > 1 ||
    (builtInPanelConnected && _showsMonitorsAlone(outputs));

/// Whether [outputs] show something, and none of it on a built-in panel.
bool _showsMonitorsAlone(List<DisplayOutput> outputs) {
  final shown = outputs.where((output) => !output.inputOnly);
  return shown.isNotEmpty &&
      !shown.any((output) => isInternalPanel(output.name));
}

/// Whether the output-control snapshot lists a connected built-in panel.
///
/// Only `connected` counts here: whether the panel is lit comes from the
/// display layout, which is current, while a snapshot read just after a
/// topology change can still show the panel enabled. A connector stays
/// connected across those changes.
bool connectsBuiltInPanel(DenialOutputConfiguration configuration) =>
    configuration.outputs.any(
      (output) => output.connected && isInternalPanel(output.name),
    );

/// Whether a built-in panel is connected, from the output-control snapshot
/// (`outputs.get`, [connectsBuiltInPanel]). False until a read succeeds, as
/// while it loads or while the control socket is unavailable.
///
/// [desktopForcedProvider] first watches it when the layout shows a single
/// monitor. From then on it keeps its last answer for the session, since a
/// built-in panel does not come and go, and reads the snapshot again
/// whenever the display topology changes. A failed read is retried a few
/// times with growing delays; after the last one the failure is logged once
/// and the next topology change reads again.
final builtInPanelConnectedProvider =
    NotifierProvider<BuiltInPanelConnection, bool>(BuiltInPanelConnection.new);

class BuiltInPanelConnection extends Notifier<bool> {
  static const List<Duration> _retryDelays = <Duration>[
    Duration(milliseconds: 250),
    Duration(milliseconds: 500),
    Duration(seconds: 1),
    Duration(seconds: 2),
    Duration(seconds: 4),
  ];

  int _generation = 0;
  int _failures = 0;
  bool _failureLogged = false;
  Timer? _retry;

  @override
  bool build() {
    final bridge = ref.watch(denialBridgeProvider);
    final generation = ++_generation;
    ref.onDispose(() {
      _generation += 1;
      _retry?.cancel();
      _retry = null;
    });
    ref.listen(
      displayLayoutProvider.select((layout) => layout?.epoch),
      (_, _) => unawaited(_read(bridge, generation, retried: false)),
    );
    scheduleMicrotask(
      () => unawaited(_read(bridge, generation, retried: false)),
    );
    return false;
  }

  Future<void> _read(
    DenialBridge bridge,
    int generation, {
    required bool retried,
  }) async {
    if (generation != _generation) return;
    _retry?.cancel();
    _retry = null;
    if (!retried) _failures = 0;
    try {
      final configuration = await bridge.readOutputConfiguration();
      if (generation != _generation) return;
      _failures = 0;
      state = connectsBuiltInPanel(configuration);
    } on Object catch (error) {
      if (generation != _generation) return;
      if (_failures >= _retryDelays.length) {
        if (!_failureLogged) {
          _failureLogged = true;
          debugPrint(
            'Denial could not read the outputs to find a built-in panel: '
            '$error',
          );
        }
        return;
      }
      final delay = _retryDelays[_failures];
      _failures += 1;
      _retry = Timer(delay, () {
        _retry = null;
        unawaited(_read(bridge, generation, retried: true));
      });
    }
  }
}

/// Whether the session shows the desktop whatever presentation the user
/// selected ([layoutForcesDesktop]). It reads the output-control snapshot
/// only for a layout that shows a single monitor, so every other session
/// decides from its layout alone.
final desktopForcedProvider = Provider<bool>((ref) {
  if (ref.watch(phoneDeskProvider) != null) return false;
  final outputs =
      ref.watch(displayLayoutProvider)?.outputs ?? const <DisplayOutput>[];
  if (outputs.length > 1) return true;
  if (!_showsMonitorsAlone(outputs)) return false;
  return layoutForcesDesktop(
    outputs,
    builtInPanelConnected: ref.watch(builtInPanelConnectedProvider),
  );
});

/// The presentation the shell shows: the selected one, unless the display
/// layout forces the desktop. Code that acts on the presentation on screen
/// reads this; the presentation switch reads and sets the selection.
final effectiveShellPresentationProvider = Provider<ReferenceShellProfile>((
  ref,
) {
  if (ref.watch(desktopForcedProvider)) return ReferenceShellProfile.desktop;
  return ref.watch(referenceShellPresentationProvider);
});

/// Whether the mobile and desktop presentation switch shows for a part of
/// the shell laid out in [layout]. It shows on a single output, unless the
/// layout forces the desktop, where the switch would change nothing.
bool offersPresentationSwitch({
  required bool desktopForced,
  required DisplayLayout? layout,
}) => !desktopForced && (layout?.outputs.length ?? 0) <= 1;

/// Which part of the shell a widget belongs to.
enum ShellPart {
  /// The whole session: no desk beside the phone.
  whole,

  /// The phone's panel, beside a desk.
  phone,

  /// The desks beside the phone.
  desk;

  static ShellPart of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ShellPartScope>()?.part ??
      ShellPart.whole;
}

class ShellPartScope extends InheritedWidget {
  const ShellPartScope({super.key, required this.part, required super.child});

  final ShellPart part;

  @override
  bool updateShouldNotify(ShellPartScope oldWidget) => part != oldWidget.part;
}

/// The display layout a part of the shell lays itself out in.
final sceneDisplayLayoutProvider = Provider.family<DisplayLayout?, ShellPart>((
  ref,
  part,
) {
  final layout = ref.watch(displayLayoutProvider);
  if (part == ShellPart.whole || layout == null) return layout;
  final split = ref.watch(phoneDeskProvider);
  if (split == null) return layout;
  return part == ShellPart.phone
      ? split.phoneLayout(layout)
      : split.deskLayout(layout);
});

/// The layout the desktop shell's own state works in: the desks while they
/// share the session with the phone.
final deskDisplayLayoutProvider = Provider<DisplayLayout?>(
  (ref) => ref.watch(sceneDisplayLayoutProvider(ShellPart.desk)),
);

/// The part the user last touched or clicked: notifications and level HUDs
/// show there.
final activeShellPartProvider = NotifierProvider<ActiveShellPart, ShellPart>(
  ActiveShellPart.new,
);

class ActiveShellPart extends Notifier<ShellPart> {
  @override
  ShellPart build() => ShellPart.phone;

  void note(ShellPart part) {
    if (part != ShellPart.whole && state != part) state = part;
  }
}

/// Whether a part's own copy of a transient overlay shows: always without a
/// desk, else only in the part the user last used.
bool showsTransientOverlay(BuildContext context, WidgetRef ref) {
  final part = ShellPart.of(context);
  return part == ShellPart.whole || ref.watch(activeShellPartProvider) == part;
}
