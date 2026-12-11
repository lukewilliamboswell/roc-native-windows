//! Worker-only Canvas label measurements. One transfer per bounded batch.
//! Request records are little-endian font size (f32), byte length (u32),
//! UTF-8 text. The answer is a status byte followed by f32 widths in DIPs.
use super::{preempt, workers};
use crate::abi::RocList;
use crate::scene::fonts;
use host_policy::context::Effect;
use host_scene::Scene;

fn measure(mut bytes: &[u8]) -> Option<Vec<u8>> {
    if bytes.len() > 1_048_576 {
        return None;
    }
    let mut labels = Vec::new();
    let mut extended = false;
    while !bytes.is_empty() {
        if labels.len() >= 4096 {
            return None;
        }
        let (head, tail) = bytes.split_at_checked(8)?;
        let size = f32::from_le_bytes(head[..4].try_into().ok()?);
        if !(1.0..=512.0).contains(&size) {
            return None;
        }
        let len = u32::from_le_bytes(head[4..].try_into().ok()?) as usize;
        let (label, rest) = tail.split_at_checked(len)?;
        let text = std::str::from_utf8(label).ok()?;
        extended |= fonts::needs_extended_fonts(text);
        labels.push((text, size));
        bytes = rest;
    }

    let mut scene = Scene::new();
    fonts::register_core_ui_fonts(&mut scene);
    if extended {
        fonts::register_extended_fallback_fonts(&mut scene);
    }
    let family = fonts::preferred_ui_font_family();
    let mut answer = Vec::with_capacity(1 + 4 * labels.len());
    answer.push(0);
    for (text, size) in labels {
        answer.extend(scene.label_width(family, text, size).to_le_bytes());
    }
    Some(answer)
}

#[unsafe(no_mangle)]
extern "C" fn roc_job_label_widths(request: RocList) -> RocList {
    workers::job_effect(|| {
        let bytes = if crate::context::check(Effect::JobInput).is_err() {
            vec![254]
        } else {
            measure(request.bytes()).unwrap_or_else(|| vec![1])
        };
        // SAFETY: Roc transferred a single reference to the request.
        unsafe { request.release_bytes() };
        // The memory gate may abandon the attempt without unwinding.
        let len = bytes.len();
        workers::with_job_run(|run| run.pending_answer = bytes);
        preempt::gate_reserve(workers::reserve_bytes_for_list(len));
        let reply = workers::with_job_run(|run| std::mem::take(&mut run.pending_answer));
        RocList::try_owned_bytes(&reply).unwrap_or_else(|| {
            preempt::set_pending_fate(preempt::StopCause::OutOfMemory);
            RocList::EMPTY
        })
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn invalid_records_do_not_trigger_shaping() {
        for data in [vec![0], vec![0; 8], vec![0; 1_048_577]] {
            assert!(measure(&data).is_none());
        }
        let mut packet = f32::to_le_bytes(12.0).to_vec();
        packet.extend(1u32.to_le_bytes());
        assert!(measure(&packet).is_none());
        packet.push(255);
        assert!(measure(&packet).is_none());
    }

    #[test]
    fn proportional_letters_and_tabular_digits_share_a_batch() {
        let mut req = Vec::new();
        for (label, size) in [
            ("III", 12.0_f32),
            ("WWW", 12.0),
            ("111", 12.0),
            ("888", 12.0),
            ("WWW", 24.0),
            ("فرع", 14.0),
        ] {
            req.extend(size.to_le_bytes());
            req.extend(u32::try_from(label.len()).unwrap().to_le_bytes());
            req.extend(label.as_bytes());
        }
        let result = measure(&req).unwrap();
        assert_eq!(result[0], 0);
        let widths: Vec<_> = result[1..]
            .as_chunks::<4>()
            .0
            .iter()
            .map(|w| f32::from_le_bytes(*w))
            .collect();
        assert_eq!(widths.len(), 6);
        assert!(widths.iter().all(|&w| w.is_finite() && w > 0.0));
        assert!(widths[1] > widths[0]);
        assert!((widths[2] - widths[3]).abs() < 0.01);
        assert!(widths[4] > widths[1] * 1.8);
    }
}
