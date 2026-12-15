//! Startup allowlists. Enumeration, hotplug and open use the same predicates.

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Serial {
    any: bool,
    ports: Vec<String>,
}

fn number(bytes: &mut &[u8]) -> Result<u32, String> {
    let (part, rest) = bytes.split_first_chunk::<4>().ok_or("short device grant")?;
    *bytes = rest;
    Ok(u32::from_le_bytes(*part))
}

fn count(bytes: &mut &[u8]) -> Result<u32, String> {
    match number(bytes)? {
        n @ 1..=64 => Ok(n),
        _ => Err("list between 1 and 64 entries".into()),
    }
}

impl Serial {
    pub fn parse(mut bytes: &[u8]) -> Result<Self, String> {
        if bytes == [1] {
            return Ok(Self {
                any: true,
                ports: Vec::new(),
            });
        }
        if bytes.split_off_first() != Some(&0) {
            return Err("expected AnyPort or Named".into());
        }
        let mut ports = Vec::new();
        for _ in 0..count(&mut bytes)? {
            let len = number(&mut bytes)? as usize;
            let port = bytes
                .split_off(..len)
                .and_then(|p| std::str::from_utf8(p).ok())
                .filter(|s| Self::valid(s))
                .ok_or("use uppercase COM1 through COM65535")?;
            if ports.iter().any(|s| s == port) {
                return Err(format!("{port} is repeated"));
            }
            ports.push(port.to_owned());
        }
        if !bytes.is_empty() {
            return Err("trailing serial grant bytes".into());
        }
        Ok(Self { any: false, ports })
    }

    /// Never let even AnyPort construct a path outside the COM namespace.
    pub fn valid(port: &str) -> bool {
        port.strip_prefix("COM").is_some_and(|s| {
            !s.starts_with('0') && s.bytes().all(|b| b.is_ascii_digit()) && s.parse::<u16>().is_ok()
        })
    }

    pub fn allows(&self, port: &str) -> bool {
        (self.any && Self::valid(port)) || self.ports.iter().any(|p| p == port)
    }
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Hid(Vec<Filter>);

#[derive(Clone, Debug, PartialEq, Eq)]
struct Filter {
    vendor: u16,
    product: Option<u16>,
    page: Option<u16>,
}

fn id(bytes: &mut &[u8]) -> Result<u16, String> {
    u16::try_from(number(bytes)?).map_err(|_| "HID identifier exceeds 16 bits".into())
}

fn scoped(bytes: &mut &[u8]) -> Result<Option<u16>, String> {
    match bytes.split_off_first() {
        Some(0) => Ok(None),
        Some(1) => Ok(Some(id(bytes)?)),
        _ => Err("malformed HID filter".into()),
    }
}

impl Hid {
    pub fn parse(mut bytes: &[u8]) -> Result<Self, String> {
        let mut filters = Vec::new();
        for _ in 0..count(&mut bytes)? {
            let filter = Filter {
                vendor: id(&mut bytes)?,
                product: scoped(&mut bytes)?,
                page: scoped(&mut bytes)?,
            };
            if filters.contains(&filter) {
                return Err("repeated HID filter".into());
            }
            filters.push(filter);
        }
        if !bytes.is_empty() {
            return Err("trailing HID filter bytes".into());
        }
        Ok(Self(filters))
    }

    pub fn allows(&self, vendor: u16, product: u16, page: u16) -> bool {
        self.0.iter().any(|f| {
            f.vendor == vendor
                && f.product.is_none_or(|v| v == product)
                && f.page.is_none_or(|v| v == page)
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn serial_scope_is_exact_even_for_similar_ports() {
        let grant = Serial::parse(&[0, 1, 0, 0, 0, 4, 0, 0, 0, b'C', b'O', b'M', b'1']).unwrap();
        assert!(grant.allows("COM1"));
        assert!(!grant.allows("COM10"));
        let any = Serial::parse(&[1]).unwrap();
        assert!(any.allows("COM65535"));
        for p in [
            "COM0",
            "COM+1",
            "COM01",
            "COM",
            "COM65536",
            "COM1\0",
            "COM1/../COM2",
            "LPT1",
        ] {
            assert!(!any.allows(p));
        }
        assert!(Serial::parse(&[1, 1]).is_err());
        assert!(Serial::parse(&[0, 0, 0, 0, 0]).is_err());
    }

    #[test]
    fn hid_filter_checks_all_three_fields_together() {
        let bytes = [1, 0, 0, 0, 1, 0, 0, 0, 1, 2, 0, 0, 0, 1, 3, 0, 0, 0];
        let policy = Hid::parse(&bytes).unwrap();
        assert!(policy.allows(1, 2, 3));
        assert!(!policy.allows(1, 2, 4));
        assert!(!policy.allows(2, 2, 3));
        assert!(!policy.allows(1, 3, 3));
        assert!(Hid::parse(&bytes[..15]).is_err());
        let wildcard = Hid::parse(&[1, 0, 0, 0, 1, 0, 0, 0, 0, 0]).unwrap();
        assert!(wildcard.allows(1, 65535, 65535));
        assert!(!wildcard.allows(2, 65535, 65535));
    }
}
