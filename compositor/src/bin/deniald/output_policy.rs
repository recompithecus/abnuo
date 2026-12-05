//! Runtime display policy layered over the saved output preferences.
//!
//! `outputs.conf` records which outputs the user wants lit. This policy
//! decides which connected outputs are lit right now. A closed lid covers the
//! built-in panels, and so does a connected external output when the user
//! keeps the phone's screen off beside a monitor. Unplugging every preferred
//! output must not leave the desktop dark while another connected output
//! could show it. These decisions are never saved: once a preferred output
//! returns, the lid opens or the monitor leaves, the saved preferences apply
//! again unchanged.

use std::collections::BTreeSet;

use tracing::{info, warn};

/// Built-in panels share the lid with the keyboard deck.
pub(super) fn is_internal_panel(name: &str) -> bool {
    name.starts_with("DSI-") || name.starts_with("eDP-") || name.starts_with("LVDS-")
}

/// Whether connecting `name` turns the built-in panels off when the user
/// keeps the phone's screen off beside a monitor. This is the single
/// predicate for it, and today every connector that is not a built-in panel
/// counts as a monitor the user can work at. `select_outputs` only ever sees
/// connected KMS connectors, so an output that reaches the topology another
/// way never covers the panels. A connector that shows nothing to the user
/// and must not darken the phone has to be left out here.
pub(super) fn covers_internal_panels(name: &str) -> bool {
    !is_internal_panel(name)
}

/// Whether the built-in panel `name`, unlit until now, waits before it lights
/// in a topology that no longer shows a monitor. With the phone's screen kept
/// off beside a monitor, the panel lights only because the monitor's
/// connector went away, and a monitor the user turned off may drop its
/// connector while it sleeps. The panel then waits, as the monitor does,
/// until the monitor wakes or its removal is final.
#[cfg(feature = "flutter")]
pub(super) fn panel_waits_for_monitor_removal(
    name: &str,
    phone_screen_with_monitor: bool,
    lit: bool,
) -> bool {
    !phone_screen_with_monitor && is_internal_panel(name) && !lit
}

/// Whether a session that started with the mobile shell has built-in panels
/// connected and none of them among the `lit` outputs. Its built-in panels
/// are then dark by this policy, though the machine is still a phone.
#[cfg(feature = "flutter")]
pub(super) fn phone_panel_unlit<'a>(
    mobile_profile: bool,
    connected_panels: &[String],
    lit: impl IntoIterator<Item = &'a str>,
) -> bool {
    mobile_profile && !connected_panels.is_empty() && !lit.into_iter().any(is_internal_panel)
}

/// The transient state that can turn the built-in panels off.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(super) struct PanelCover {
    pub(super) lid_closed: bool,
    /// `power.phoneScreenWithMonitor`: whether the panels stay lit beside
    /// an external output.
    pub(super) phone_screen_with_monitor: bool,
}

impl PanelCover {
    /// What covers the panels among the `connected` outputs, if anything.
    /// The lid comes first: a closed lid covers them with or without a
    /// monitor.
    fn reason(self, connected: &[&str]) -> Option<CoverReason> {
        if self.lid_closed {
            Some(CoverReason::Lid)
        } else if !self.phone_screen_with_monitor
            && connected.iter().any(|name| covers_internal_panels(name))
        {
            Some(CoverReason::Monitor)
        } else {
            None
        }
    }
}

/// Why the built-in panels are off.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(super) enum CoverReason {
    /// The lid is closed.
    Lid,
    /// A monitor is connected and the user keeps the phone's screen off
    /// beside it.
    Monitor,
}

/// How the lit outputs relate to the saved preferences.
#[derive(Clone, Debug, Eq, PartialEq)]
pub(super) enum OutputPolicy {
    /// The saved preferences decide every lit output.
    Preferred,
    /// The lid or a monitor covers these built-in panels while another
    /// preferred output stays lit.
    Clamshell {
        covered: Vec<String>,
        reason: CoverReason,
    },
    /// The saved preferences disable every connected output, so this one
    /// stays lit until a preferred output returns.
    Fallback { output: String },
    /// The saved preferences disable every connected output, and the closed
    /// lid covers each remaining candidate.
    Covered,
}

#[cfg(feature = "flutter")]
impl OutputPolicy {
    /// Whether this policy, rather than the connector and the saved
    /// preferences, decides if `output` is lit.
    pub(super) fn overrides(&self, output: &str) -> bool {
        match self {
            Self::Clamshell { covered, .. } => covered.iter().any(|name| name == output),
            Self::Fallback { output: fallback } => fallback == output,
            Self::Preferred | Self::Covered => false,
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub(super) struct OutputSelection {
    pub(super) lit: BTreeSet<String>,
    /// Connected outputs left off, in connector order.
    pub(super) unlit: Vec<String>,
    pub(super) policy: OutputPolicy,
}

impl OutputSelection {
    /// The connected built-in panels, lit or not, in name order.
    #[cfg(feature = "flutter")]
    pub(super) fn connected_panels(&self) -> Vec<String> {
        let mut panels = self
            .lit
            .iter()
            .chain(&self.unlit)
            .filter(|name| is_internal_panel(name))
            .cloned()
            .collect::<Vec<_>>();
        panels.sort();
        panels
    }
}

/// Chooses which `connected` outputs are lit.
///
/// Preferred outputs are lit, except built-in panels that the lid or a
/// monitor covers while another preferred output stays lit. When the
/// preferences disable every connected output, one output is lit anyway. A
/// built-in panel the user can see comes first, because a disabled external
/// output may be a switched-off TV, a projector, or a capture device. Any
/// external output comes next, and always first when the panels are covered.
/// A panel under a closed lid is never chosen; nothing is lit until the lid
/// opens or another output appears.
pub(super) fn select_outputs<'a>(
    connected: impl IntoIterator<Item = &'a str>,
    disabled: &BTreeSet<String>,
    cover: PanelCover,
) -> OutputSelection {
    let connected = connected.into_iter().collect::<Vec<_>>();
    let reason = cover.reason(&connected);
    let preferred = connected
        .iter()
        .copied()
        .filter(|name| !disabled.contains(*name))
        .collect::<Vec<_>>();

    let (lit, policy) = if preferred.is_empty() {
        let visible_panel = connected
            .iter()
            .find(|name| is_internal_panel(name) && reason.is_none());
        let external = connected.iter().find(|name| !is_internal_panel(name));
        match visible_panel.or(external) {
            Some(output) => (
                vec![*output],
                OutputPolicy::Fallback {
                    output: (*output).to_owned(),
                },
            ),
            None if connected.is_empty() => (Vec::new(), OutputPolicy::Preferred),
            None => (Vec::new(), OutputPolicy::Covered),
        }
    } else {
        let covered = preferred
            .iter()
            .copied()
            .filter(|name| reason.is_some() && is_internal_panel(name))
            .collect::<Vec<_>>();
        match reason {
            Some(reason) if !covered.is_empty() && covered.len() < preferred.len() => {
                let lit = preferred
                    .into_iter()
                    .filter(|name| !covered.contains(name))
                    .collect();
                let covered = covered.into_iter().map(str::to_owned).collect();
                (lit, OutputPolicy::Clamshell { covered, reason })
            }
            _ => (preferred, OutputPolicy::Preferred),
        }
    };

    let lit = lit.into_iter().map(str::to_owned).collect::<BTreeSet<_>>();
    let unlit = connected
        .into_iter()
        .filter(|name| !lit.contains(*name))
        .map(str::to_owned)
        .collect();
    OutputSelection { lit, unlit, policy }
}

/// Updates the saved preferences so that they light the `requested` outputs.
///
/// Settings submits the outputs it shows as lit. That list includes a
/// fallback output and leaves out panels under the closed lid, so copying it
/// would save those transient states as preferences. A preference changes
/// only where the current preferences would not light the submitted layout.
/// The comparison repeats because one change can end a fallback or a
/// clamshell. A panel that the closed lid or a monitor covers stays unlit
/// whatever its preference.
#[cfg(feature = "flutter")]
pub(super) fn reconcile_disabled_outputs(
    connected: &[&str],
    disabled: &BTreeSet<String>,
    cover: PanelCover,
    requested: impl Fn(&str) -> bool,
) -> BTreeSet<String> {
    let mut disabled = disabled.clone();
    // Each pass only moves preferences to their requested value, so every
    // preference changes at most once and the loop ends.
    loop {
        let lit = select_outputs(connected.iter().copied(), &disabled, cover).lit;
        let mut changed = false;
        for &name in connected {
            let wanted = requested(name);
            if wanted == lit.contains(name) {
                continue;
            }
            changed |= if wanted {
                disabled.remove(name)
            } else {
                disabled.insert(name.to_owned())
            };
        }
        if !changed {
            return disabled;
        }
    }
}

/// Reports each change of the display policy once, instead of on every
/// connector rescan.
#[derive(Debug, Default)]
pub(super) struct OutputPolicyJournal {
    reported: Option<OutputSelection>,
}

impl OutputPolicyJournal {
    pub(super) fn record(&mut self, selection: &OutputSelection) {
        let previous = self.reported.replace(selection.clone());
        let previous = previous.as_ref();
        if previous.is_some_and(|previous| {
            previous.policy == selection.policy && previous.unlit == selection.unlit
        }) {
            return;
        }
        match &selection.policy {
            OutputPolicy::Preferred => {
                if previous.is_some_and(|previous| previous.policy != OutputPolicy::Preferred) {
                    info!("the saved display preferences apply again");
                }
                if !selection.unlit.is_empty() {
                    info!(
                        off = ?selection.unlit,
                        "leaving connected displays off as the saved preferences ask"
                    );
                }
            }
            OutputPolicy::Clamshell {
                covered,
                reason: CoverReason::Lid,
            } => info!(
                ?covered,
                "the lid is closed; turning off the built-in panel while another display stays on"
            ),
            OutputPolicy::Clamshell {
                covered,
                reason: CoverReason::Monitor,
            } => info!(
                ?covered,
                "a monitor is connected and the phone screen is set to stay off beside it; \
                 turning off the built-in panel"
            ),
            OutputPolicy::Fallback { output } => warn!(
                output,
                "the saved preferences turn off every connected display; \
                 keeping this one on until a preferred display returns"
            ),
            OutputPolicy::Covered => warn!(
                off = ?selection.unlit,
                "the saved preferences turn off every connected display and the lid \
                 covers the built-in panel; waiting for the lid to open or another display"
            ),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const LID_OPEN: PanelCover = PanelCover {
        lid_closed: false,
        phone_screen_with_monitor: true,
    };
    const LID_CLOSED: PanelCover = PanelCover {
        lid_closed: true,
        phone_screen_with_monitor: true,
    };
    const MONITOR_ONLY: PanelCover = PanelCover {
        lid_closed: false,
        phone_screen_with_monitor: false,
    };
    const MONITOR_ONLY_LID_CLOSED: PanelCover = PanelCover {
        lid_closed: true,
        phone_screen_with_monitor: false,
    };

    fn names(names: &[&str]) -> BTreeSet<String> {
        names.iter().map(|name| (*name).to_owned()).collect()
    }

    #[test]
    fn unplugging_the_preferred_display_lights_the_disabled_panel() {
        let selection = select_outputs(["DSI-1"], &names(&["DSI-1"]), LID_OPEN);
        assert_eq!(selection.lit, names(&["DSI-1"]));
        assert_eq!(
            selection.policy,
            OutputPolicy::Fallback {
                output: "DSI-1".to_owned()
            }
        );
    }

    #[test]
    fn a_connected_preferred_display_leaves_disabled_outputs_off() {
        let selection = select_outputs(["DP-1", "DSI-1"], &names(&["DSI-1"]), LID_OPEN);
        assert_eq!(selection.lit, names(&["DP-1"]));
        assert_eq!(selection.unlit, ["DSI-1"]);
        assert_eq!(selection.policy, OutputPolicy::Preferred);
    }

    #[test]
    fn fallback_prefers_a_visible_panel_over_an_external_display() {
        let selection = select_outputs(
            ["HDMI-A-1", "eDP-1"],
            &names(&["HDMI-A-1", "eDP-1"]),
            LID_OPEN,
        );
        assert_eq!(selection.lit, names(&["eDP-1"]));
    }

    #[test]
    fn fallback_uses_an_external_display_when_the_lid_covers_the_panel() {
        let selection = select_outputs(
            ["HDMI-A-1", "eDP-1"],
            &names(&["HDMI-A-1", "eDP-1"]),
            LID_CLOSED,
        );
        assert_eq!(selection.lit, names(&["HDMI-A-1"]));
    }

    #[test]
    fn a_covered_panel_is_never_lit_as_a_fallback() {
        let selection = select_outputs(["eDP-1"], &names(&["eDP-1"]), LID_CLOSED);
        assert!(selection.lit.is_empty());
        assert_eq!(selection.policy, OutputPolicy::Covered);
    }

    #[test]
    fn no_connected_output_is_not_a_policy_override() {
        let selection = select_outputs(std::iter::empty(), &names(&["DSI-1"]), LID_OPEN);
        assert!(selection.lit.is_empty());
        assert_eq!(selection.policy, OutputPolicy::Preferred);
    }

    #[test]
    fn closing_the_lid_turns_off_the_panel_only_while_another_display_stays_on() {
        let docked = select_outputs(["DP-1", "eDP-1"], &names(&[]), LID_CLOSED);
        assert_eq!(docked.lit, names(&["DP-1"]));
        assert_eq!(
            docked.policy,
            OutputPolicy::Clamshell {
                covered: vec!["eDP-1".to_owned()],
                reason: CoverReason::Lid,
            }
        );

        let undocked = select_outputs(["eDP-1"], &names(&[]), LID_CLOSED);
        assert_eq!(undocked.lit, names(&["eDP-1"]));
        assert_eq!(undocked.policy, OutputPolicy::Preferred);

        let external_disabled = select_outputs(["DP-1", "eDP-1"], &names(&["DP-1"]), LID_CLOSED);
        assert_eq!(external_disabled.lit, names(&["eDP-1"]));
    }

    #[cfg(feature = "flutter")]
    #[test]
    fn only_the_fallback_and_covered_panels_are_decided_by_policy() {
        let docked = select_outputs(["DP-1", "eDP-1"], &names(&[]), LID_CLOSED);
        assert!(docked.policy.overrides("eDP-1"));
        assert!(!docked.policy.overrides("DP-1"));

        let fallback = select_outputs(["DSI-1"], &names(&["DSI-1"]), LID_OPEN);
        assert!(fallback.policy.overrides("DSI-1"));

        let preferred = select_outputs(["DP-1", "DSI-1"], &names(&["DSI-1"]), LID_OPEN);
        assert!(!preferred.policy.overrides("DSI-1"));
    }

    #[cfg(feature = "flutter")]
    #[test]
    fn settings_changes_during_a_fallback_keep_the_saved_preference() {
        let saved = names(&["DSI-1"]);
        let reconciled = reconcile_disabled_outputs(&["DSI-1"], &saved, LID_OPEN, |_| true);
        assert_eq!(reconciled, saved);
    }

    #[cfg(feature = "flutter")]
    #[test]
    fn settings_changes_in_clamshell_mode_keep_the_panel_enabled() {
        let reconciled =
            reconcile_disabled_outputs(&["DP-1", "eDP-1"], &names(&[]), LID_CLOSED, |name| {
                name == "DP-1"
            });
        assert!(reconciled.is_empty());
    }

    #[cfg(feature = "flutter")]
    #[test]
    fn enabling_another_display_during_a_fallback_keeps_the_fallback_lit() {
        let reconciled = reconcile_disabled_outputs(
            &["DSI-1", "HDMI-A-1"],
            &names(&["DSI-1", "HDMI-A-1"]),
            LID_OPEN,
            |_| true,
        );
        assert!(reconciled.is_empty());
    }

    #[cfg(feature = "flutter")]
    #[test]
    fn explicit_toggles_become_saved_preferences() {
        let reconciled =
            reconcile_disabled_outputs(&["DP-1", "DSI-1"], &names(&[]), LID_OPEN, |name| {
                name == "DP-1"
            });
        assert_eq!(reconciled, names(&["DSI-1"]));

        let reconciled =
            reconcile_disabled_outputs(&["DP-1", "DSI-1"], &names(&["DSI-1"]), LID_OPEN, |_| true);
        assert!(reconciled.is_empty());
    }

    #[test]
    fn with_the_phone_screen_kept_on_a_monitor_never_covers_the_panel() {
        let docked = select_outputs(["DP-1", "DSI-1"], &names(&[]), LID_OPEN);
        assert_eq!(docked.lit, names(&["DP-1", "DSI-1"]));
        assert_eq!(docked.policy, OutputPolicy::Preferred);
    }

    #[test]
    fn a_connected_monitor_covers_the_panel_when_the_phone_screen_stays_off() {
        let docked = select_outputs(["DP-1", "DSI-1"], &names(&[]), MONITOR_ONLY);
        assert_eq!(docked.lit, names(&["DP-1"]));
        assert_eq!(docked.unlit, ["DSI-1"]);
        assert_eq!(
            docked.policy,
            OutputPolicy::Clamshell {
                covered: vec!["DSI-1".to_owned()],
                reason: CoverReason::Monitor,
            }
        );

        // Without a monitor the panel is the phone again.
        let undocked = select_outputs(["DSI-1"], &names(&[]), MONITOR_ONLY);
        assert_eq!(undocked.lit, names(&["DSI-1"]));
        assert_eq!(undocked.policy, OutputPolicy::Preferred);
    }

    #[test]
    fn the_closed_lid_is_the_reason_whatever_the_phone_screen_setting() {
        let docked = select_outputs(["DP-1", "eDP-1"], &names(&[]), MONITOR_ONLY_LID_CLOSED);
        assert_eq!(docked.lit, names(&["DP-1"]));
        assert_eq!(
            docked.policy,
            OutputPolicy::Clamshell {
                covered: vec!["eDP-1".to_owned()],
                reason: CoverReason::Lid,
            }
        );

        let undocked = select_outputs(["eDP-1"], &names(&[]), MONITOR_ONLY_LID_CLOSED);
        assert_eq!(undocked.lit, names(&["eDP-1"]));
        assert_eq!(undocked.policy, OutputPolicy::Preferred);
    }

    #[test]
    fn a_monitor_the_preferences_turn_off_leaves_the_panel_lit() {
        for cover in [MONITOR_ONLY, LID_OPEN] {
            let selection = select_outputs(["DP-1", "DSI-1"], &names(&["DP-1"]), cover);
            assert_eq!(selection.lit, names(&["DSI-1"]));
            assert_eq!(selection.unlit, ["DP-1"]);
            assert_eq!(selection.policy, OutputPolicy::Preferred);
        }
    }

    #[test]
    fn a_monitor_covers_the_panel_beside_another_monitor_the_preferences_turn_off() {
        let selection = select_outputs(
            ["DP-1", "DSI-1", "HDMI-A-1"],
            &names(&["HDMI-A-1"]),
            MONITOR_ONLY,
        );
        assert_eq!(selection.lit, names(&["DP-1"]));
        assert_eq!(selection.unlit, ["DSI-1", "HDMI-A-1"]);
    }

    #[test]
    fn the_saved_panel_preference_still_applies_beside_a_monitor() {
        for cover in [MONITOR_ONLY, LID_OPEN] {
            let selection = select_outputs(["DP-1", "DSI-1"], &names(&["DSI-1"]), cover);
            assert_eq!(selection.lit, names(&["DP-1"]));
            assert_eq!(selection.policy, OutputPolicy::Preferred);
        }
    }

    #[test]
    fn fallback_lights_the_monitor_rather_than_a_panel_it_covers() {
        let both = names(&["DP-1", "DSI-1"]);
        let selection = select_outputs(["DP-1", "DSI-1"], &both, MONITOR_ONLY);
        assert_eq!(selection.lit, names(&["DP-1"]));
        assert_eq!(
            selection.policy,
            OutputPolicy::Fallback {
                output: "DP-1".to_owned()
            }
        );

        // The panel is the fallback once the monitor leaves, and beside a
        // monitor while the phone screen stays on.
        let undocked = select_outputs(["DSI-1"], &names(&["DSI-1"]), MONITOR_ONLY);
        assert_eq!(undocked.lit, names(&["DSI-1"]));
        let kept_on = select_outputs(["DP-1", "DSI-1"], &both, LID_OPEN);
        assert_eq!(kept_on.lit, names(&["DSI-1"]));
    }

    #[test]
    fn a_panel_alone_is_never_covered_by_the_phone_screen_setting() {
        let selection = select_outputs(["DSI-1", "eDP-1"], &names(&[]), MONITOR_ONLY);
        assert_eq!(selection.lit, names(&["DSI-1", "eDP-1"]));
        assert_eq!(selection.policy, OutputPolicy::Preferred);
    }

    #[cfg(feature = "flutter")]
    #[test]
    fn panels_a_monitor_covers_are_decided_by_policy() {
        let docked = select_outputs(["DP-1", "DSI-1"], &names(&[]), MONITOR_ONLY);
        assert!(docked.policy.overrides("DSI-1"));
        assert!(!docked.policy.overrides("DP-1"));
    }

    #[cfg(feature = "flutter")]
    #[test]
    fn settings_changes_while_a_monitor_covers_the_panel_keep_the_panel_enabled() {
        // Settings shows the covered panel as off; saving that must not
        // become `disabled=DSI-1`.
        let reconciled =
            reconcile_disabled_outputs(&["DP-1", "DSI-1"], &names(&[]), MONITOR_ONLY, |name| {
                name == "DP-1"
            });
        assert!(reconciled.is_empty());

        // Turning the monitor off in Settings is saved, and lights the panel.
        let reconciled =
            reconcile_disabled_outputs(&["DP-1", "DSI-1"], &names(&[]), MONITOR_ONLY, |name| {
                name == "DSI-1"
            });
        assert_eq!(reconciled, names(&["DP-1"]));
    }

    #[cfg(feature = "flutter")]
    #[test]
    fn a_saved_disabled_panel_survives_settings_changes_while_a_monitor_covers_it() {
        let saved = names(&["DSI-1"]);
        let reconciled =
            reconcile_disabled_outputs(&["DP-1", "DSI-1"], &saved, MONITOR_ONLY, |name| {
                name == "DP-1"
            });
        assert_eq!(reconciled, saved);
    }

    #[test]
    fn every_connector_but_a_built_in_panel_covers_the_panels() {
        for name in ["DP-1", "HDMI-A-1", "DVI-D-1", "VGA-1", "USB-1"] {
            assert!(covers_internal_panels(name), "{name}");
        }
        for name in ["DSI-1", "eDP-1", "LVDS-1"] {
            assert!(!covers_internal_panels(name), "{name}");
        }
    }

    #[cfg(feature = "flutter")]
    #[test]
    fn only_a_dark_panel_beside_a_monitor_waits_for_the_monitor_to_leave() {
        assert!(panel_waits_for_monitor_removal("DSI-1", false, false));
        assert!(!panel_waits_for_monitor_removal("DSI-1", false, true));
        assert!(!panel_waits_for_monitor_removal("DSI-1", true, false));
        assert!(!panel_waits_for_monitor_removal("DP-1", false, false));
    }
}
