//! A launch as `Win.Cmd` sends it to the host: the decoder at the door.
//!
//! `platform/Cmd.roc` (`encode`) writes a `Cmd` as bytes, every number
//! little-endian and every string a `u32` byte count then UTF-8:
//!
//! ```text
//! program  u8 (0 named, 1 asset) str
//! args     u32 count, then each: u8 tag
//!            0 text   str
//!            1 asset  str             (a packaged file's path)
//!            2 file   u64 token, u64 start, u64 len, u64 size
//! cwd      u8 (0 inherit, 1 set) [str]
//! env      u32 count, then each: str name, str value
//! stderr   u8 (0 pipe, 1 discard, 2 merge)
//! ```
//!
//! Anything else is a contract violation by the platform, not something an
//! app can cause, and the host crashes the job naming it.

use crate::pipes::Stderr;

/// A program as the app named it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Program {
    /// `Cmd.new`: a path, or a name searched for on the app's startup `PATH`.
    Named(String),
    /// `Cmd.asset`: a packaged program, by asset catalog alias.
    Asset(String),
}

/// One argument as the app gave it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Arg {
    /// `args`: exactly this text.
    Text(String),
    /// `arg_asset`: the real path of a packaged file, by catalog alias.
    Asset(String),
    /// `arg_file`: the path of a file the job holds, by its handle token
    /// and the range of it the value names.
    File {
        token: u64,
        start: u64,
        len: u64,
        size: u64,
    },
}

impl Arg {
    /// Whether a file argument names its whole file. A slice is refused:
    /// a path gives the child the whole file, which the slice does not.
    pub fn is_whole_file(&self) -> bool {
        match self {
            Arg::File {
                start, len, size, ..
            } => *start == 0 && len == size,
            _ => true,
        }
    }
}

/// Everything `output!` and `spawn!` are asked to start.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Request {
    pub program: Program,
    pub args: Vec<Arg>,
    /// `None` inherits the app's working folder.
    pub cwd: Option<String>,
    /// Variables set on top of the app's startup environment, in order.
    pub env: Vec<(String, String)>,
    pub stderr: Stderr,
}

/// The bytes did not hold a request. The offset is where reading stopped.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Malformed {
    pub at: usize,
}

/// At most this many arguments or variables: far more than Windows'
/// 32,767-character command line can carry.
pub const MAX_ITEMS: u32 = 32_767;

struct Reader<'a> {
    bytes: &'a [u8],
    at: usize,
}

impl<'a> Reader<'a> {
    fn take(&mut self, n: usize) -> Result<&'a [u8], Malformed> {
        let end = self
            .at
            .checked_add(n)
            .filter(|end| *end <= self.bytes.len())
            .ok_or(Malformed { at: self.at })?;
        let taken = &self.bytes[self.at..end];
        self.at = end;
        Ok(taken)
    }

    fn u8(&mut self) -> Result<u8, Malformed> {
        Ok(self.take(1)?[0])
    }

    fn u32(&mut self) -> Result<u32, Malformed> {
        let b = self.take(4)?;
        Ok(u32::from_le_bytes([b[0], b[1], b[2], b[3]]))
    }

    fn u64(&mut self) -> Result<u64, Malformed> {
        let low = u64::from(self.u32()?);
        let high = u64::from(self.u32()?);
        Ok(low | (high << 32))
    }

    fn str(&mut self) -> Result<String, Malformed> {
        let at = self.at;
        let len = self.u32()? as usize;
        let bytes = self.take(len)?;
        String::from_utf8(bytes.to_vec()).map_err(|_| Malformed { at })
    }

    fn count(&mut self) -> Result<u32, Malformed> {
        let at = self.at;
        let n = self.u32()?;
        if n > MAX_ITEMS {
            return Err(Malformed { at });
        }
        Ok(n)
    }
}

/// Decode a request, or say where it was malformed.
pub fn decode(bytes: &[u8]) -> Result<Request, Malformed> {
    let mut r = Reader { bytes, at: 0 };
    let program = match r.u8()? {
        0 => Program::Named(r.str()?),
        1 => Program::Asset(r.str()?),
        _ => return Err(Malformed { at: 0 }),
    };
    let count = r.count()?;
    let mut args = Vec::with_capacity(count as usize);
    for _ in 0..count {
        let at = r.at;
        args.push(match r.u8()? {
            0 => Arg::Text(r.str()?),
            1 => Arg::Asset(r.str()?),
            2 => Arg::File {
                token: r.u64()?,
                start: r.u64()?,
                len: r.u64()?,
                size: r.u64()?,
            },
            _ => return Err(Malformed { at }),
        });
    }
    let at = r.at;
    let cwd = match r.u8()? {
        0 => None,
        1 => Some(r.str()?),
        _ => return Err(Malformed { at }),
    };
    let count = r.count()?;
    let mut env = Vec::with_capacity(count as usize);
    for _ in 0..count {
        env.push((r.str()?, r.str()?));
    }
    let at = r.at;
    let stderr = match r.u8()? {
        0 => Stderr::Pipe,
        1 => Stderr::Discard,
        2 => Stderr::MergeStdout,
        _ => return Err(Malformed { at }),
    };
    if r.at != bytes.len() {
        return Err(Malformed { at: r.at });
    }
    Ok(Request {
        program,
        args,
        cwd,
        env,
        stderr,
    })
}

/// Encode a request as the platform does. The host uses it only in tests;
/// `platform/Cmd.roc` has expects that pin the same bytes.
pub fn encode(request: &Request) -> Vec<u8> {
    fn str(out: &mut Vec<u8>, s: &str) {
        out.extend((s.len() as u32).to_le_bytes());
        out.extend(s.as_bytes());
    }
    let mut out = Vec::new();
    match &request.program {
        Program::Named(name) => {
            out.push(0);
            str(&mut out, name);
        }
        Program::Asset(alias) => {
            out.push(1);
            str(&mut out, alias);
        }
    }
    out.extend((request.args.len() as u32).to_le_bytes());
    for arg in &request.args {
        match arg {
            Arg::Text(text) => {
                out.push(0);
                str(&mut out, text);
            }
            Arg::Asset(alias) => {
                out.push(1);
                str(&mut out, alias);
            }
            Arg::File {
                token,
                start,
                len,
                size,
            } => {
                out.push(2);
                for n in [token, start, len, size] {
                    out.extend(n.to_le_bytes());
                }
            }
        }
    }
    match &request.cwd {
        None => out.push(0),
        Some(dir) => {
            out.push(1);
            str(&mut out, dir);
        }
    }
    out.extend((request.env.len() as u32).to_le_bytes());
    for (name, value) in &request.env {
        str(&mut out, name);
        str(&mut out, value);
    }
    out.push(match request.stderr {
        Stderr::Pipe => 0,
        Stderr::Discard => 1,
        Stderr::MergeStdout => 2,
    });
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample() -> Request {
        Request {
            program: Program::Named("git".into()),
            args: vec![
                Arg::Text("log".into()),
                Arg::Asset("notes".into()),
                Arg::File {
                    token: 0x0101_0005,
                    start: 0,
                    len: 9,
                    size: 9,
                },
            ],
            cwd: Some(r"C:\work".into()),
            env: vec![("GIT_PAGER".into(), "".into())],
            stderr: Stderr::MergeStdout,
        }
    }

    #[test]
    fn a_request_round_trips() {
        let request = sample();
        assert_eq!(decode(&encode(&request)), Ok(request));
    }

    /// The bytes `platform/Cmd.roc`'s expect pins for the same command.
    #[test]
    fn the_platform_writes_these_bytes() {
        let request = Request {
            program: Program::Asset("tool".into()),
            args: vec![Arg::Text("a b".into())],
            cwd: None,
            env: vec![("K".into(), "v".into())],
            stderr: Stderr::Discard,
        };
        assert_eq!(
            encode(&request),
            [
                1, 4, 0, 0, 0, b't', b'o', b'o', b'l', 1, 0, 0, 0, 0, 3, 0, 0, 0, b'a', b' ', b'b',
                0, 1, 0, 0, 0, 1, 0, 0, 0, b'K', 1, 0, 0, 0, b'v', 1
            ]
        );
    }

    #[test]
    fn every_truncation_and_trailing_byte_is_malformed() {
        let bytes = encode(&sample());
        for end in 0..bytes.len() {
            assert!(decode(&bytes[..end]).is_err(), "truncated at {end}");
        }
        let mut longer = bytes.clone();
        longer.push(0);
        assert!(decode(&longer).is_err());
    }

    #[test]
    fn unknown_tags_and_bad_text_are_malformed() {
        assert!(decode(&[2, 0, 0, 0, 0]).is_err());
        assert!(decode(&[0, 1, 0, 0, 0, 0xff, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]).is_err());
        let mut bad_stderr = encode(&sample());
        *bad_stderr.last_mut().unwrap() = 3;
        assert!(decode(&bad_stderr).is_err());
    }

    #[test]
    fn a_slice_is_not_a_whole_file() {
        let whole = Arg::File {
            token: 1,
            start: 0,
            len: 4,
            size: 4,
        };
        let slice = Arg::File {
            token: 1,
            start: 1,
            len: 3,
            size: 4,
        };
        assert!(whole.is_whole_file() && !slice.is_whole_file());
        assert!(Arg::Text(String::new()).is_whole_file());
    }
}
