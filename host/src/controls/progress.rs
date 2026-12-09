use crate::Result;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) enum Progress {
    #[default]
    Idle,
    Indeterminate,
    Determinate {
        completed: u64,
        total: u64,
    },
}

impl Progress {
    pub(crate) fn parse(wire: &str) -> Result<Self> {
        match wire {
            "" | "idle" => Ok(Self::Idle),
            "indeterminate" => Ok(Self::Indeterminate),
            counts => {
                let (completed, total) = counts
                    .split_once('/')
                    .ok_or("expected a progress mode or completed/total counts")?;
                let completed = completed
                    .parse::<u64>()
                    .map_err(|_| "invalid completed count")?;
                let total = total.parse::<u64>().map_err(|_| "invalid total count")?;
                if total == 0 {
                    Ok(Self::Idle)
                } else {
                    Ok(Self::Determinate {
                        completed: completed.min(total),
                        total,
                    })
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn normalizes_zero_totals_and_caps_overshoot() {
        assert_eq!(Progress::parse("7/0"), Ok(Progress::Idle));
        assert_eq!(
            Progress::parse("27/10"),
            Ok(Progress::Determinate {
                completed: 10,
                total: 10,
            })
        );
        assert!(Progress::parse("minus/12").is_err());
    }

    #[test]
    fn parses_idle_indeterminate_and_determinate_counts() {
        assert_eq!(Progress::parse(""), Ok(Progress::Idle));
        assert_eq!(Progress::parse("idle"), Ok(Progress::Idle));
        assert_eq!(
            Progress::parse("indeterminate"),
            Ok(Progress::Indeterminate)
        );
        assert_eq!(
            Progress::parse("1/3"),
            Ok(Progress::Determinate {
                completed: 1,
                total: 3,
            })
        );
        assert_eq!(
            Progress::parse("0/42"),
            Ok(Progress::Determinate {
                completed: 0,
                total: 42,
            })
        );
        let total = u64::MAX;
        assert_eq!(
            Progress::parse(&format!("{}/{total}", total - 1)),
            Ok(Progress::Determinate {
                completed: total - 1,
                total,
            })
        );
        assert_eq!(
            Progress::parse(&format!("{total}/{total}")),
            Ok(Progress::Determinate {
                completed: total,
                total,
            })
        );
    }
}
