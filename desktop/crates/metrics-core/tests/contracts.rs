use metrics_core::*;
use std::time::Duration as D;

#[test]
fn kernel_includes_idle() {
    #[derive(serde::Deserialize)]
    struct Case {
        kernel: u64,
        user: u64,
        idle: u64,
        expected: Option<f64>,
    }
    let cases: Vec<Case> =
        serde_json::from_str(include_str!("../../../fixtures/cpu.json")).unwrap();
    let base = Ticks {
        kernel: 100,
        user: 100,
        idle: 100,
    };
    for c in cases {
        assert_eq!(
            load(
                base,
                Ticks {
                    kernel: 100 + c.kernel,
                    user: 100 + c.user,
                    idle: 100 + c.idle
                }
            ),
            c.expected
        )
    }
    assert_eq!(load(base, Ticks { kernel: 99, ..base }), None);
}
#[test]
fn intervals_are_actual_and_directional() {
    use Reading::*;
    let mut n = Network::default();
    let mut tick =
        |ms, id, r, s| n.next(D::from_millis(ms), Some(Interfaces::from([(id, [r, s])])));
    assert_eq!(tick(0, 1, 1, 9), [Warming; 2]);
    assert_eq!(tick(1250, 1, 2500001, 9), [Value(2_000_000.), Value(0.)]);
    assert_eq!(tick(2250, 1, 2, 12), [Warming, Value(3.)]);
    assert_eq!(tick(3250, 2, 3, 20), [Warming; 2]);
    assert_eq!(tick(4250, 2, 5, 22), [Value(2.); 2]);
    assert_eq!(tick(8000, 2, 7, 24), [Warming; 2]);
    assert_eq!(
        n.next(D::from_secs(9), Some(Interfaces::new())),
        [Offline; 2]
    );
    assert_eq!(n.next(D::from_secs(10), None), [Failed; 2]);
}
#[test]
fn late_interface_restarts_both_directions() {
    let mut n = Network::default();
    n.next(D::ZERO, Some(Interfaces::from([(1, [0; 2])])));
    assert_eq!(
        n.next(
            D::from_secs(1),
            Some(Interfaces::from([(1, [1; 2]), (2, [100; 2])]))
        ),
        [Reading::Warming; 2]
    );
    assert_eq!(
        n.next(
            D::from_secs(2),
            Some(Interfaces::from([(1, [2; 2]), (2, [104; 2])]))
        ),
        [Reading::Value(5.); 2]
    );
}
#[test]
fn independent_deadlines_and_bounded_history() {
    let mut f = Frame::default();
    f.values[0] = Reading::Value(0.);
    for sec in 0..=480 {
        f.append(D::from_secs(sec));
    }
    assert_eq!(f.history.len(), 61);
    f.capacity = Some((f.at, Capacity { total: 7, free: 2 }));
    f.expire(f.at + FAST);
    assert_eq!(f.values[0].number(), Some(0.));
    f.expire(f.at + FAST + D::from_nanos(1));
    assert_eq!(f.values[0], Reading::Stale);
    assert_eq!(f.capacity.unwrap().1.used(), 5);
    f.expire(f.at + SLOW);
    assert_eq!(f.capacity, None);
}
#[test]
fn no_skipping_failures_or_two_frames() {
    let mut f = Frame {
        values: [Reading::Value(0.); 6],
        ..Default::default()
    };
    f.append(D::from_secs(1));
    let mut b = f.clone();
    b.append(D::from_secs(2));
    assert!(!b.needs_refresh(&f, true, &ALL));
    assert!(b.needs_refresh(&f, false, &ALL));
    b.values[2] = Reading::Failed;
    assert!(b.needs_refresh(&f, true, &ALL));
    b.append(D::from_secs(3));
    assert!(b.needs_refresh(&f, true, &[Cpu]));
}
#[test]
fn scale_and_tiny_values() {
    assert_eq!(rate(0.), "0 B/s");
    assert_eq!(rate(0.01), "<1 B/s");
    assert_eq!(rate(999_995.), "1.00 MB/s");
    assert_eq!(rate(2_000_000.), "2.00 MB/s");
    assert!(!Capacity { total: 1, free: 2 }.valid());
}
#[test]
fn all_grid_shapes_and_roundtrip() {
    let mut s = Settings::default();
    for count in 1..=6 {
        for columns in 1..=count {
            s.items = ALL[..count].to_vec();
            s.columns = columns;
            s.validate();
            assert_eq!(s.columns, columns);
            let json = serde_json::to_vec(&s).unwrap();
            assert_eq!(s, serde_json::from_slice(&json).unwrap());
        }
    }
    s.swap(0, 5);
    assert_eq!(s.items[0], Send);
    s.items = vec![Memory, Memory];
    s.validate();
    s.toggle(Memory);
    assert_eq!(s.items, [Memory]);
}
