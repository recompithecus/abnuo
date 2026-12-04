use super::*;

fn output(id: u64) -> OutputId {
    OutputId(id)
}

#[test]
fn powered_off_output_removal_is_deferred_until_wake() {
    let now = Instant::now();
    let mut guard = DpmsTopologyGuard::default();
    guard.note_powered_off(output(2));

    assert_eq!(
        guard.defer_missing_outputs(now, [output(1), output(2)], [output(1)],),
        Some(DeferredDpmsTopology {
            missing_outputs: 1,
            grace_until: None,
            first_observation: true,
        })
    );
    assert!(!guard.service_deadline(now + Duration::from_secs(60)));
}

#[test]
fn waking_output_removal_is_bounded_by_the_grace_deadline() {
    let now = Instant::now();
    let deadline = now + DPMS_WAKE_TOPOLOGY_GRACE;
    let mut guard = DpmsTopologyGuard::default();
    guard.note_powered_off(output(2));
    guard.note_wake(output(2), now);

    assert_eq!(
        guard.defer_missing_outputs(now, [output(1), output(2)], [output(1)],),
        Some(DeferredDpmsTopology {
            missing_outputs: 1,
            grace_until: Some(deadline),
            first_observation: true,
        })
    );
    assert_eq!(
        guard.limit_dispatch_timeout(now, Duration::from_secs(30)),
        DPMS_WAKE_TOPOLOGY_GRACE,
    );
    assert!(guard.service_deadline(deadline));
    assert_eq!(
        guard.defer_missing_outputs(deadline, [output(1), output(2)], [output(1)],),
        None,
    );
}

#[test]
fn recovered_connector_cancels_the_pending_removal() {
    let now = Instant::now();
    let mut guard = DpmsTopologyGuard::default();
    guard.note_powered_off(output(2));
    guard.note_wake(output(2), now);
    assert!(
        guard
            .defer_missing_outputs(now, [output(1), output(2)], [output(1)])
            .is_some()
    );

    assert_eq!(
        guard.defer_missing_outputs(
            now + Duration::from_millis(500),
            [output(1), output(2)],
            [output(1), output(2)],
        ),
        None,
    );
    assert!(!guard.service_deadline(now + DPMS_WAKE_TOPOLOGY_GRACE));
}

#[test]
fn genuine_non_dpms_removal_is_never_deferred() {
    let now = Instant::now();
    let mut guard = DpmsTopologyGuard::default();
    guard.note_powered_off(output(2));
    guard.note_wake(output(2), now);

    assert_eq!(
        guard.defer_missing_outputs(now, [output(1), output(2)], [output(2)],),
        None,
    );
}

#[test]
fn recovery_cancellation_removes_all_dpms_exceptions() {
    let now = Instant::now();
    let mut guard = DpmsTopologyGuard::default();
    guard.note_powered_off(output(2));
    guard.note_wake(output(2), now);
    guard.cancel();

    assert_eq!(
        guard.defer_missing_outputs(now, [output(1), output(2)], [output(1)],),
        None,
    );
}

#[cfg(feature = "flutter")]
#[test]
fn a_phone_with_its_panel_dark_keeps_the_phone_power_button() {
    use idle_policy::PowerButtonAction::{Dpms, PowerOff};
    let panels = ["DSI-1".to_owned()];
    // The shell shows the desktop in every case below.
    let action = |mobile_profile: bool, lit: &[&str]| {
        power_button_action(
            PowerOff,
            output_policy::phone_panel_unlit(mobile_profile, &panels, lit.iter().copied()),
        )
    };
    // The mobile shell's phone, whatever the idle policy said last.
    assert_eq!(power_button_action(PowerOff, true), Dpms);
    // Beside a monitor with the phone's screen off, or with `disabled=`.
    assert_eq!(action(true, &["DP-1"]), Dpms);
    // A phone in the desktop view with its panel lit keeps the user's choice.
    assert_eq!(action(true, &["DSI-1"]), PowerOff);
    assert_eq!(action(true, &["DP-1", "DSI-1"]), PowerOff);
    // A laptop with its lid closed keeps the user's choice.
    let laptop = ["eDP-1".to_owned()];
    assert_eq!(
        power_button_action(
            PowerOff,
            output_policy::phone_panel_unlit(false, &laptop, ["DP-1"])
        ),
        PowerOff
    );
    // A machine without a built-in panel has no phone screen to keep.
    assert_eq!(
        power_button_action(
            PowerOff,
            output_policy::phone_panel_unlit(true, &[], ["DP-1"])
        ),
        PowerOff
    );
}
