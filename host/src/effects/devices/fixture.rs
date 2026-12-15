//! A transcript belongs to one device. Each operation consumes the next
//! expected step. A simulated open never falls through to CreateFileW.

use super::*;
use std::collections::VecDeque;

#[derive(Default, Debug)]
pub(crate) struct Fixtures(Vec<Script>);

#[derive(Debug)]
struct Script {
    class: Class,
    row: Descriptor,
    present: Arc<AtomicBool>,
    operations: Arc<Mutex<VecDeque<Step>>>,
}

#[derive(Debug)]
struct Step {
    op: u8,
    data: Vec<u8>,
}

pub(super) struct Session {
    present: Arc<AtomicBool>,
    operations: Arc<Mutex<VecDeque<Step>>>,
}

fn hex(text: &str) -> Option<Vec<u8>> {
    if !text.is_ascii() || !text.len().is_multiple_of(2) || text.len() > 2 * LIMIT {
        return None;
    }
    (0..text.len())
        .step_by(2)
        .map(|i| u8::from_str_radix(&text[i..i + 2], 16).ok())
        .collect()
}

impl Fixtures {
    pub(crate) fn add(&mut self, source: &str) -> crate::Result<()> {
        let mut lines = source
            .lines()
            .map(str::trim)
            .filter(|s| !s.starts_with('#') && !s.is_empty());
        let fields: Vec<_> = lines
            .next()
            .unwrap_or_default()
            .split_whitespace()
            .collect();
        let id = |s: &str| u16::from_str_radix(s, 16).map_err(|_| format!("invalid device ID {s}"));
        let (class, row) = match fields.as_slice() {
            ["serial", port] if host_policy::devices::Serial::valid(port) => (
                Serial,
                Descriptor {
                    path: (*port).into(),
                    name: format!("Serial fixture {port}"),
                    ..Default::default()
                },
            ),
            ["hid", path, vendor, product, page, usage] => (
                Hid,
                Descriptor {
                    path: (*path).into(),
                    name: format!("HID fixture {path}"),
                    vendor: Some(id(vendor)?),
                    product: Some(id(product)?),
                    page: id(page)?,
                    usage: id(usage)?,
                    ..Default::default()
                },
            ),
            _ => return Err("expected serial COMn or hid PATH VID PID PAGE USAGE".into()),
        };
        if self
            .0
            .iter()
            .any(|s| s.class == class && s.row.path == row.path)
        {
            return Err("duplicate device fixture".into());
        }
        let mut operations = VecDeque::new();
        for line in lines {
            let (command, bytes) = line.split_once(' ').unwrap_or((line, ""));
            let op = match (class, command) {
                (_, "read") => 2,
                (_, "write") => 3,
                (Serial, "lines") | (Hid, "get") => 5,
                (Serial, "flush") | (Hid, "set") => 6,
                (_, "disconnect") => 0,
                (_, "timeout") => 1,
                _ => return Err(format!("invalid device operation {line}")),
            };
            let data = hex(bytes).ok_or_else(|| format!("invalid hex bytes in {line}"))?;
            let valid = match (class, op) {
                (_, 0 | 1) | (Serial, 6) => data.is_empty(),
                (Serial, 5) => matches!(data.as_slice(), [0..=2, 0..=2]),
                _ => !data.is_empty(),
            };
            if !valid {
                return Err(format!("invalid device payload in {line}"));
            }
            operations.push_back(Step { op, data });
        }
        self.0.push(Script {
            class,
            row,
            present: Arc::new(AtomicBool::new(true)),
            operations: Arc::new(Mutex::new(operations)),
        });
        Ok(())
    }
    pub(super) fn list(&self, class: Class) -> Vec<Descriptor> {
        self.0
            .iter()
            .filter(|s| {
                s.class == class && s.present.load(Ordering::Acquire) && s.row.allowed(class)
            })
            .map(|s| s.row.clone())
            .collect()
    }
    pub(super) fn open(&self, class: Class, path: &str) -> Result<Session> {
        let script = self
            .0
            .iter()
            .find(|s| s.class == class && s.row.path == path && s.row.allowed(class))
            .ok_or(DENIED)?;
        if !script.present.load(Ordering::Acquire) {
            return Err(DISCONNECTED);
        }
        Ok(Session {
            present: Arc::clone(&script.present),
            operations: Arc::clone(&script.operations),
        })
    }
    pub(super) fn change(
        &mut self,
        class: Class,
        path: &str,
        arrived: bool,
    ) -> crate::Result<bool> {
        let script = self
            .0
            .iter_mut()
            .find(|s| s.class == class && s.row.path == path)
            .ok_or("unknown device fixture")?;
        if script.present.load(Ordering::Acquire) == arrived {
            return Err("redundant device change".into());
        }
        if arrived {
            script.present = Arc::new(AtomicBool::new(true))
        } else {
            script.present.store(false, Ordering::Release)
        }
        Ok(script.row.allowed(class))
    }
}

impl Session {
    pub(super) fn run(&mut self, op: u8, bytes: &[u8]) -> Result<Vec<u8>> {
        if !self.present.load(Ordering::Acquire) {
            return Err(DISCONNECTED);
        }
        let mut operations = self.operations.lock().unwrap();
        let Some(step) = operations.pop_front() else {
            if op == 2 {
                return Err(TIMEOUT);
            }
            crate::spec::io::fail("unexpected operation after device transcript ended".into());
            return Err(INVALID);
        };
        if step.op == 0 {
            return Err(DISCONNECTED);
        }
        if step.op == 1 {
            return Err(TIMEOUT);
        }
        if step.op == op {
            if op == 2 {
                let mut data = step.data;
                if let Ok(encoded) = bytes.try_into().map(u32::from_le_bytes) {
                    if encoded == 0 {
                        return Err(INVALID);
                    }
                    if data.len() > encoded as usize {
                        let rest = data.split_off(encoded as usize);
                        operations.push_front(Step { op, data: rest });
                    }
                }
                return Ok(data);
            }
            if op == 5 && bytes.len() == 1 && step.data.first() == bytes.first() {
                return Ok(step.data);
            }
            if step.data == bytes {
                return Ok(Vec::new());
            }
        }
        crate::spec::io::fail(format!(
            "device transcript expected operation {}, received {op} or different bytes",
            step.op
        ));
        Err(INVALID)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hid_features_and_input_use_complete_reports() {
        let mut fixtures = Fixtures::default();
        fixtures
            .add("hid sample 1209 0001 FF00 0001\nget 0102\nset 01FF\nread 0005")
            .unwrap();
        let script = fixtures.0.pop().unwrap();
        let mut device = Session {
            present: script.present.clone(),
            operations: script.operations,
        };
        assert_eq!(device.run(5, &[1]), Ok(vec![1, 2]));
        assert_eq!(device.run(6, &[1, 255]), Ok(vec![]));
        assert_eq!(device.run(2, &[]), Ok(vec![0, 5]));
        script.present.store(false, Ordering::Release);
        assert_eq!(device.run(2, &[]), Err(DISCONNECTED));
        assert!(fixtures.add("hid bad 0000 0000 0 0\nget").is_err());
    }
    #[test]
    fn split_serial_reads_keep_the_unread_tail() {
        let mut fixtures = Fixtures::default();
        fixtures
            .add("serial COM7\nwrite 4849\nread 414243\n\ntimeout\ndisconnect")
            .unwrap();
        let script = fixtures.0.pop().unwrap();
        let mut port = Session {
            present: script.present,
            operations: script.operations,
        };
        assert_eq!(port.run(3, b"HI"), Ok(vec![]));
        assert_eq!(port.run(2, &2_u32.to_le_bytes()), Ok(b"AB".to_vec()));
        assert_eq!(port.run(2, &2_u32.to_le_bytes()), Ok(b"C".to_vec()));
        assert_eq!(port.run(2, &2_u32.to_le_bytes()), Err(TIMEOUT));
        assert_eq!(port.run(2, &2_u32.to_le_bytes()), Err(DISCONNECTED));
        assert!(fixtures.add("serial COM7\nwrite nope").is_err());
    }
}
