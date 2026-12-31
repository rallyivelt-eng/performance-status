//! Each source owns a single worker. Nothing that may block calls into the UI.
use crate::win;
use metrics_core::{FAST, Frame, Reading, load};
use std::{
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, AtomicU64, Ordering::Relaxed},
        mpsc::{self, SyncSender},
    },
    thread,
    time::{Duration, Instant},
};

#[derive(Clone, Copy)]
enum Kind {
    Cpu,
    Memory,
    Disk,
    Network,
    Capacity,
}
use Kind::*;
#[derive(Clone, Copy)]
struct Request {
    seq: u64,
    epoch: u64,
    at: Duration,
}
enum Data {
    Cpu(Reading),
    Memory(Option<metrics_core::Capacity>),
    Disk(Option<(u32, [Reading; 2])>),
    Network([Reading; 2]),
    Space(Option<(String, metrics_core::Capacity)>),
}
struct Answer {
    req: Request,
    at: Duration,
    data: Data,
}
struct Worker {
    sender: SyncSender<Request>,
    active: Arc<AtomicBool>,
}
impl Worker {
    fn submit(&self, req: Request) -> bool {
        if self.active.swap(true, Relaxed) {
            return false;
        }
        if self.sender.try_send(req).is_ok() {
            true
        } else {
            self.active.store(false, Relaxed);
            false
        }
    }
}
fn worker(kind: Kind, origin: Instant, tx: mpsc::Sender<Answer>) -> Worker {
    // A single slot accepts the initial request before the worker has started.
    let (submit, rx) = mpsc::sync_channel::<Request>(1);
    let active = Arc::new(AtomicBool::new(false));
    let busy = active.clone();
    thread::spawn(move || {
        let mut cpu = None;
        let mut net = metrics_core::Network::default();
        let mut disk = None;
        let mut last: Option<Request> = None;
        let mut retry = Duration::ZERO;
        while let Ok(req) = rx.recv() {
            if last.is_none_or(|prev| prev.epoch != req.epoch || prev.seq + 1 != req.seq) {
                cpu = None;
                net = metrics_core::Network::default();
                disk = None;
                retry = Duration::ZERO;
            }
            let data = match kind {
                Cpu => {
                    let now = win::cpu();
                    let value = match (cpu, now) {
                        (_, None) => Reading::Failed,
                        (None, Some(_)) => Reading::Warming,
                        (Some(a), Some(b)) => {
                            load(a, b).map(Reading::Value).unwrap_or(Reading::Warming)
                        }
                    };
                    cpu = now;
                    Data::Cpu(value)
                }
                Network => {
                    let raw = win::network();
                    Data::Network(net.next(origin.elapsed(), raw))
                }
                Memory => Data::Memory(win::memory()),
                Capacity => Data::Space(win::capacity()),
                Disk => {
                    let due = req.at >= retry;
                    if due {
                        retry = req.at + Duration::from_secs(5)
                    }
                    Data::Disk(if disk.is_some() || due {
                        win::Disk::sample(&mut disk, due)
                    } else {
                        None
                    })
                }
            };
            let at = origin.elapsed();
            last = if at.saturating_sub(req.at) > Duration::from_millis(700) {
                None
            } else {
                Some(req)
            };
            busy.store(false, Relaxed);
            if tx.send(Answer { req, at, data }).is_err() {
                break;
            }
        }
    });
    Worker {
        sender: submit,
        active,
    }
}
struct Shared {
    stop: AtomicBool,
    capacity: AtomicBool,
    epoch: AtomicU64,
    frame: Mutex<Frame>,
}
pub struct Monitor {
    state: Arc<Shared>,
    origin: Instant,
    task: Option<thread::JoinHandle<()>>,
}
impl Monitor {
    pub fn start() -> Self {
        let origin = Instant::now();
        let state = Arc::new(Shared {
            stop: AtomicBool::new(false),
            capacity: AtomicBool::new(true),
            epoch: AtomicU64::new(1),
            frame: Mutex::new(Frame::default()),
        });
        let s = state.clone();
        let task = thread::spawn(move || run(&s, origin));
        Self {
            state,
            origin,
            task: Some(task),
        }
    }
    pub fn latest(&self) -> Frame {
        let mut f = self.state.frame.lock().unwrap().clone();
        f.expire(self.origin.elapsed());
        f
    }
    pub fn set_capacity(&self, enabled: bool) {
        self.state.capacity.store(enabled, Relaxed);
    }
    pub fn reset(&self) {
        let mut f = self.state.frame.lock().unwrap();
        self.state.epoch.fetch_add(1, Relaxed);
        *f = Frame {
            seq: f.seq + 1,
            at: self.origin.elapsed(),
            ..Default::default()
        };
        if let Some(task) = &self.task {
            task.thread().unpark();
        }
    }
}
impl Drop for Monitor {
    fn drop(&mut self) {
        self.state.stop.store(true, Relaxed);
        if let Some(t) = self.task.take() {
            t.thread().unpark();
            let _ = t.join();
        }
    }
}
fn run(s: &Shared, origin: Instant) {
    let (send, rx) = mpsc::channel();
    let fast = [Cpu, Memory, Disk, Network].map(|k| worker(k, origin, send.clone()));
    let slow = worker(Capacity, origin, send);
    let mut slow_due = Duration::ZERO;
    let mut next = Instant::now();
    let mut epoch = 0;
    let mut frame = Frame::default();
    let mut seq = 0;
    let mut slow_id = 0;
    while !s.stop.load(Relaxed) {
        let at = origin.elapsed();
        if at.saturating_sub(frame.at) > FAST && epoch == s.epoch.load(Relaxed) {
            s.epoch.fetch_add(1, Relaxed);
        }
        if epoch != s.epoch.load(Relaxed) {
            epoch = s.epoch.load(Relaxed);
            frame = Frame {
                seq: s.frame.lock().unwrap().seq,
                ..Default::default()
            };
            slow_due = Duration::ZERO;
            slow_id = 0;
        }
        seq += 1;
        let req = Request { seq, epoch, at };
        frame.values = [Reading::Failed; 6];
        frame.memory = None;
        frame.drive = None;
        let mut pending = fast.iter().filter(|worker| worker.submit(req)).count();
        if !s.capacity.load(Relaxed) {
            slow_due = Duration::ZERO;
            slow_id = 0;
            frame.capacity = None;
        } else if at >= slow_due && slow.submit(req) {
            slow_due = at + Duration::from_secs(5);
            slow_id = seq;
        }
        let limit = at + Duration::from_millis(700);
        loop {
            let left = limit.saturating_sub(origin.elapsed());
            if left.is_zero() || s.stop.load(Relaxed) || epoch != s.epoch.load(Relaxed) {
                break;
            }
            let answer = if pending == 0 {
                rx.try_recv().ok()
            } else {
                rx.recv_timeout(left).ok()
            };
            let Some(Answer {
                req: sent,
                at: end,
                data,
            }) = answer
            else {
                break;
            };
            if sent.epoch != epoch {
                continue;
            }
            if let Data::Space(v) = data {
                if sent.seq == slow_id {
                    frame.capacity = None;
                    if end.saturating_sub(sent.at) <= Duration::from_secs(2)
                        && let Some((name, space)) = v
                    {
                        frame.volume = name;
                        frame.capacity = Some((end, space));
                    }
                }
                continue;
            }
            if sent.seq != seq || end > limit {
                continue;
            }
            pending = pending.saturating_sub(1);
            match data {
                Data::Cpu(v) => frame.values[0] = v,
                Data::Memory(Some(v)) => {
                    frame.memory = Some(v);
                    frame.values[1] = Reading::Value(v.percent());
                }
                Data::Disk(Some((id, v))) => {
                    frame.drive = Some(id);
                    frame.values[2..4].copy_from_slice(&v);
                }
                Data::Network(v) => frame.values[4..6].copy_from_slice(&v),
                _ => {}
            }
        }
        if slow_id > 0
            && seq >= slow_id + 2
            && frame
                .capacity
                .is_some_and(|(t, _)| t < slow_due.saturating_sub(Duration::from_secs(5)))
        {
            frame.capacity = None;
        }
        frame.append(at);
        let mut dest = s.frame.lock().unwrap();
        if epoch == s.epoch.load(Relaxed) {
            *dest = frame.clone();
        }
        drop(dest);
        next += Duration::from_secs(1);
        if next < Instant::now() {
            next = Instant::now() + Duration::from_secs(1);
        }
        if epoch == s.epoch.load(Relaxed) {
            thread::park_timeout(next.saturating_duration_since(Instant::now()));
        } else {
            next = Instant::now();
        }
    }
}
