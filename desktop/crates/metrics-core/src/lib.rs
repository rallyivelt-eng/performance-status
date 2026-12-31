//! Pure calculations and layout policy. No OS handles or UI types.
use serde::{Deserialize, Serialize};
use std::{
    collections::{BTreeMap, VecDeque},
    time::Duration,
};

pub const FAST: Duration = Duration::from_secs(3);
pub const SLOW: Duration = Duration::from_secs(10);

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[repr(usize)]
pub enum Metric {
    Cpu,
    Memory,
    Read,
    Write,
    Receive,
    Send,
}
pub use Metric::*;
pub const ALL: [Metric; 6] = [Cpu, Memory, Read, Write, Receive, Send];
impl Metric {
    pub fn name(self) -> &'static str {
        [
            "CPU",
            "内存",
            "磁盘读取",
            "磁盘写入",
            "网络接收",
            "网络发送",
        ][self as usize]
    }
    pub fn percent(self) -> bool {
        matches!(self, Cpu | Memory)
    }
}
#[derive(Debug, Clone, Copy, Default, PartialEq)]
pub enum Reading {
    Value(f64),
    #[default]
    Warming,
    Failed,
    Offline,
    Stale,
}
impl Reading {
    pub fn number(self) -> Option<f64> {
        if let Self::Value(n) = self {
            Some(n)
        } else {
            None
        }
    }
    pub fn text(self, metric: Metric) -> String {
        match self {
            Self::Value(x) if metric.percent() => format!("{x:.1}%"),
            Self::Value(x) => rate(x),
            Self::Warming => "采样中".into(),
            Self::Failed => "不可用".into(),
            Self::Offline => "无活动链路".into(),
            Self::Stale => "更新中断".into(),
        }
    }
}
pub fn rate(x: f64) -> String {
    if !x.is_finite() || x < 0.0 {
        return "不可用".into();
    }
    if x > 0.0 && x < 1.0 {
        return "<1 B/s".into();
    }
    if x.round() < 1000.0 {
        return format!("{:.0} B/s", x.round());
    }
    for (div, unit) in [(1e3, "kB/s"), (1e6, "MB/s"), (1e9, "GB/s"), (1e12, "TB/s")] {
        let n = (x * 100.0 / div).round() / 100.0;
        if n < 1000.0 || div == 1e12 {
            return format!("{n:.2} {unit}");
        }
    }
    unreachable!()
}
pub fn space(n: u64) -> String {
    if n >= 999_995_000_000 {
        format!("{:.2} TB", n as f64 / 1e12)
    } else {
        format!("{:.2} GB", n as f64 / 1e9)
    }
}
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Capacity {
    pub total: u64,
    pub free: u64,
}
impl Capacity {
    pub fn valid(self) -> bool {
        self.total > 0 && self.free <= self.total
    }
    pub fn used(self) -> u64 {
        self.total.saturating_sub(self.free)
    }
    pub fn percent(self) -> f64 {
        100.0 * self.used() as f64 / self.total.max(1) as f64
    }
}
#[derive(Debug, Clone, Copy)]
pub struct Ticks {
    pub kernel: u64,
    pub user: u64,
    pub idle: u64,
}
pub fn load(a: Ticks, b: Ticks) -> Option<f64> {
    let kernel = b.kernel.checked_sub(a.kernel)?;
    let total = kernel.checked_add(b.user.checked_sub(a.user)?)?;
    let idle = b.idle.checked_sub(a.idle)?;
    (total > 0 && idle <= kernel).then(|| 100.0 * (total - idle) as f64 / total as f64)
}

pub type Interfaces = BTreeMap<u64, [u64; 2]>;
#[derive(Default)]
pub struct Network {
    last: Option<(Duration, Interfaces)>,
}
impl Network {
    pub fn next(&mut self, at: Duration, rows: Option<Interfaces>) -> [Reading; 2] {
        let Some(rows) = rows else {
            self.last = None;
            return [Reading::Failed; 2];
        };
        if rows.is_empty() {
            self.last = None;
            return [Reading::Offline; 2];
        }
        let old = self.last.replace((at, rows));
        let Some((time, previous)) = old else {
            return [Reading::Warming; 2];
        };
        let dt = at.saturating_sub(time);
        let current = &self.last.as_ref().unwrap().1;
        if dt.is_zero() || dt > FAST || current.keys().ne(previous.keys()) {
            return [Reading::Warming; 2];
        }
        std::array::from_fn(|i| {
            let sum = current.iter().try_fold(0u64, |s, (id, c)| {
                s.checked_add(c[i].checked_sub(previous[id][i])?)
            });
            sum.map(|v| Reading::Value(v as f64 / dt.as_secs_f64()))
                .unwrap_or(Reading::Warming)
        })
    }
}
#[derive(Clone, Debug, Default)]
pub struct Frame {
    pub seq: u64,
    pub at: Duration,
    pub values: [Reading; 6],
    pub memory: Option<Capacity>,
    pub capacity: Option<(Duration, Capacity)>,
    pub volume: String,
    pub drive: Option<u32>,
    pub history: VecDeque<(Duration, [Reading; 6])>,
}
impl Frame {
    pub fn append(&mut self, now: Duration) {
        self.seq += 1;
        self.at = now;
        while self
            .history
            .front()
            .is_some_and(|(t, _)| now.saturating_sub(*t) > Duration::from_secs(60))
            || self.history.len() >= 61
        {
            self.history.pop_front();
        }
        self.history.push_back((now, self.values));
    }
    pub fn expire(&mut self, now: Duration) {
        if now.saturating_sub(self.at) > FAST {
            self.values = [Reading::Stale; 6];
            self.memory = None;
        }
        if self
            .capacity
            .is_some_and(|(t, _)| now.saturating_sub(t) >= SLOW)
        {
            self.capacity = None;
        }
    }
    pub fn needs_refresh(&self, previous: &Self, eco: bool, items: &[Metric]) -> bool {
        !eco || self.seq != previous.seq.wrapping_add(1)
            || self.at.saturating_sub(previous.at) >= Duration::from_millis(1500)
            || items.iter().any(|&m| {
                !matches!(
                    (self.values[m as usize], previous.values[m as usize]),
                    (Reading::Value(_), Reading::Value(_)) | (Reading::Offline, Reading::Offline)
                )
            })
    }
}
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Settings {
    pub version: u16,
    pub items: Vec<Metric>,
    pub columns: usize,
    pub theme: usize,
    pub accent: usize,
    pub zoom: usize,
    pub charts: bool,
    pub floating: bool,
    pub folded: bool,
    pub eco: bool,
    pub position: Option<(i32, i32)>,
    pub notified: bool,
}
impl Default for Settings {
    fn default() -> Self {
        Self {
            version: 1,
            items: vec![Cpu, Memory],
            columns: 2,
            theme: 0,
            accent: 0,
            zoom: 1,
            charts: true,
            floating: false,
            folded: false,
            eco: true,
            position: None,
            notified: false,
        }
    }
}
impl Settings {
    pub fn validate(&mut self) {
        let mut seen = [false; 6];
        self.items
            .retain(|&m| !std::mem::replace(&mut seen[m as usize], true));
        if self.items.is_empty() {
            self.items.push(Cpu);
        }
        self.columns = self.columns.clamp(1, self.items.len());
        self.zoom = self.zoom.min(2);
        self.theme = self.theme.min(2);
        self.accent = self.accent.min(5);
    }
    pub fn toggle(&mut self, m: Metric) {
        if let Some(i) = self.items.iter().position(|v| *v == m) {
            if self.items.len() > 1 {
                self.items.remove(i);
            }
        } else {
            self.items.push(m);
        }
        self.validate()
    }
    pub fn swap(&mut self, i: usize, j: usize) {
        if i < self.items.len() && j < self.items.len() {
            self.items.swap(i, j);
        }
    }
}
