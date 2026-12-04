use std::collections::BTreeMap;
use std::io::{self, Cursor, Read, Seek, SeekFrom};

const RCDATA: u32 = 10;
const MARKER: u32 = 504;
const DIRECTORY_FLAG: u32 = 1 << 31;
const RAW: usize = 0x400;
const VA: u32 = 0x2000;

/// Corrupts an image given its resource descriptor and section header offsets.
type Corruption = fn(&mut Vec<u8>, usize, usize);

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
enum Outcome {
    Absent,
    Present,
    Malformed,
}

fn check(image: &[u8]) -> Outcome {
    match super::has_non_shipping_marker(Cursor::new(image)) {
        Ok(false) => Outcome::Absent,
        Ok(true) => Outcome::Present,
        Err(_) => Outcome::Malformed,
    }
}

struct Fixture {
    pe32: bool,
    ids: Vec<u32>,
    languages: Vec<u16>,
    payload: Vec<u8>,
    /// A section header placed before `.rsrc`: virtual size, VA, raw size, raw offset.
    leading_section: Option<[u32; 4]>,
}

impl Fixture {
    fn new(marker: bool) -> Self {
        Fixture {
            pe32: false,
            ids: vec![if marker { MARKER } else { 501 }],
            languages: vec![0x409],
            payload: b"roc-windows-scenario-1".to_vec(),
            leading_section: None,
        }
    }

    /// A PE image whose `.rsrc` section at file offset `RAW` holds
    /// RT_RCDATA -> ids -> languages -> one data entry and its payload.
    fn build(&self) -> Vec<u8> {
        let mut rsrc = Vec::new();
        table(&mut rsrc, &[(RCDATA, DIRECTORY_FLAG | 0x18)]);
        let ids = 0x18;
        let languages = ids + 16 + 8 * self.ids.len();
        let entries = languages + 16 + 8 * self.languages.len();
        let payload = entries + 16;
        let id_entries: Vec<_> = self
            .ids
            .iter()
            .map(|&id| (id, DIRECTORY_FLAG | languages as u32))
            .collect();
        table(&mut rsrc, &id_entries);
        let language_entries: Vec<_> = self
            .languages
            .iter()
            .map(|&language| (u32::from(language), entries as u32))
            .collect();
        table(&mut rsrc, &language_entries);
        for value in [VA + payload as u32, self.payload.len() as u32, 0, 0] {
            rsrc.extend(value.to_le_bytes());
        }
        rsrc.extend(&self.payload);

        let mut image = vec![0; RAW + rsrc.len().next_multiple_of(0x200)];
        image[..2].copy_from_slice(b"MZ");
        put32(&mut image, 0x3c, 0x80);
        image[0x80..0x84].copy_from_slice(b"PE\0\0");
        put16(&mut image, 0x84, if self.pe32 { 0x14c } else { 0x8664 });
        let optional = 0x98;
        let directories = if self.pe32 { 96 } else { 112 };
        let optional_size = directories + 16 * 8;
        put16(&mut image, 0x94, optional_size as u16);
        put16(&mut image, optional, if self.pe32 { 0x10b } else { 0x20b });
        put32(&mut image, optional + directories - 4, 16);
        put32(&mut image, optional + directories + 16, VA);
        put32(&mut image, optional + directories + 20, rsrc.len() as u32);
        let mut section = optional + optional_size;
        if let Some(fields) = self.leading_section {
            image[section..section + 6].copy_from_slice(b".rdata");
            for (index, value) in fields.into_iter().enumerate() {
                put32(&mut image, section + 8 + 4 * index, value);
            }
            section += 40;
        }
        put16(
            &mut image,
            0x86,
            1 + u16::from(self.leading_section.is_some()),
        );
        image[section..section + 5].copy_from_slice(b".rsrc");
        put32(&mut image, section + 8, rsrc.len() as u32);
        put32(&mut image, section + 12, VA);
        let raw_size = (image.len() - RAW) as u32;
        put32(&mut image, section + 16, raw_size);
        put32(&mut image, section + 20, RAW as u32);
        image[RAW..RAW + rsrc.len()].copy_from_slice(&rsrc);
        image
    }
}

fn table(out: &mut Vec<u8>, ids: &[(u32, u32)]) {
    out.extend([0; 14]);
    out.extend((ids.len() as u16).to_le_bytes());
    for &(id, offset) in ids {
        out.extend(id.to_le_bytes());
        out.extend(offset.to_le_bytes());
    }
}

fn put32(image: &mut [u8], offset: usize, value: u32) {
    image[offset..offset + 4].copy_from_slice(&value.to_le_bytes());
}

fn put16(image: &mut [u8], offset: usize, value: u16) {
    image[offset..offset + 2].copy_from_slice(&value.to_le_bytes());
}

fn get32(image: &[u8], offset: usize) -> u32 {
    u32::from_le_bytes(image[offset..offset + 4].try_into().unwrap())
}

fn get16(image: &[u8], offset: usize) -> usize {
    usize::from(u16::from_le_bytes([image[offset], image[offset + 1]]))
}

fn optional_header(image: &[u8]) -> usize {
    get32(image, 0x3c) as usize + 24
}

fn section_header(image: &[u8]) -> usize {
    optional_header(image) + get16(image, optional_header(image) - 4)
}

fn section_count(image: &[u8]) -> usize {
    get16(image, optional_header(image) - 18)
}

fn resource_descriptor(image: &[u8]) -> usize {
    let optional = optional_header(image);
    let directories = if get16(image, optional) == 0x10b {
        96
    } else {
        112
    };
    optional + directories + 16
}

#[test]
fn detects_the_execution_marker_without_confusing_the_app_title_or_unrelated_bytes() {
    assert_eq!(check(&Fixture::new(true).build()), Outcome::Present);
    let mut shipping = Fixture::new(false);
    shipping.payload = b"roc-windows-scenario".to_vec();
    assert_eq!(check(&shipping.build()), Outcome::Absent);
    assert_eq!(check(b"demo executable"), Outcome::Absent);
    assert_eq!(check(b""), Outcome::Absent);
    assert_eq!(check(b"M"), Outcome::Absent);
}

#[test]
fn detects_the_marker_in_pe32_and_pe32_plus_images() {
    for pe32 in [true, false] {
        for marker in [true, false] {
            let mut fixture = Fixture::new(marker);
            fixture.pe32 = pe32;
            let expected = if marker {
                Outcome::Present
            } else {
                Outcome::Absent
            };
            assert_eq!(check(&fixture.build()), expected, "pe32={pe32}");
        }
    }
}

#[test]
fn detects_the_marker_under_any_language() {
    for languages in [
        vec![0],
        vec![0x409],
        vec![0x0c0a],
        vec![0x7fff],
        vec![0xffff],
        vec![0x409, 0x411, 0x804],
        vec![],
    ] {
        let mut fixture = Fixture::new(true);
        fixture.languages = languages.clone();
        assert_eq!(check(&fixture.build()), Outcome::Present, "{languages:?}");
    }
}

#[test]
fn detects_the_marker_regardless_of_payload() {
    for payload in [
        &b"roc-windows-scenario-1"[..],
        b"roc-windows-development-1",
        b"",
        b"roc-windows-shipping",
        &[0xff; 300],
    ] {
        let mut fixture = Fixture::new(true);
        fixture.payload = payload.to_vec();
        assert_eq!(check(&fixture.build()), Outcome::Present);
    }
    // A data entry whose payload RVA points nowhere is still a marker.
    let mut image = Fixture::new(true).build();
    let entry = RAW + 0x18 + 16 + 8 + 16 + 8;
    put32(&mut image, entry, 0xdead_0000);
    assert_eq!(check(&image), Outcome::Present);
}

#[test]
fn finds_the_marker_among_other_rcdata_ids() {
    let mut fixture = Fixture::new(true);
    fixture.ids = vec![1, 2, 501, 503, MARKER, 505];
    assert_eq!(check(&fixture.build()), Outcome::Present);
    fixture.ids = vec![1, 2, 501, 503, 505];
    assert_eq!(check(&fixture.build()), Outcome::Absent);
}

#[test]
fn an_earlier_section_with_padded_raw_data_does_not_hide_the_marker() {
    // `.rdata` is mapped at 0x1f00..0x1f80, but its raw data runs on to
    // 0x2100 in the file and so covers the resource RVA. The loader maps
    // sections by virtual size, so the resources are still in `.rsrc`.
    let mut fixture = Fixture::new(true);
    fixture.leading_section = Some([0x80, 0x1f00, 0x200, 0x200]);
    assert_eq!(check(&fixture.build()), Outcome::Present);
}

#[test]
fn rejects_a_pe_with_an_out_of_bounds_resource_table() {
    let mut image = Fixture::new(true).build();
    put32(&mut image, RAW + 20, DIRECTORY_FLAG | 0x1000);
    assert_eq!(check(&image), Outcome::Malformed);
}

#[test]
fn truncated_images_are_malformed_never_absent() {
    let image = Fixture::new(true).build();
    let resource_end = RAW + get32(&image, resource_descriptor(&image) + 4) as usize;
    for length in 2..resource_end {
        assert_eq!(
            check(&image[..length]),
            Outcome::Malformed,
            "length {length}"
        );
    }
    // Section padding after the resource directory is not needed.
    assert_eq!(check(&image[..resource_end]), Outcome::Present);
}

#[test]
fn malformed_headers_and_resource_directories_are_reported() {
    let base = Fixture::new(true).build();
    let descriptor = resource_descriptor(&base);
    let section = section_header(&base);
    let cases: [(&str, Corruption); 10] = [
        ("PE signature", |image, _, _| image[0x80] = b'X'),
        ("optional magic", |image, _, _| put16(image, 0x98, 0x0107)),
        ("e_lfanew past the file", |image, _, _| {
            put32(image, 0x3c, 0xffff_fff0)
        }),
        ("optional header too small", |image, _, _| {
            put16(image, 0x94, 8)
        }),
        ("resource RVA without size", |image, descriptor, _| {
            put32(image, descriptor + 4, 0)
        }),
        (
            "resource RVA outside every section",
            |image, descriptor, _| put32(image, descriptor, 0x9000),
        ),
        ("resource size past the raw data", |image, _, section| {
            put32(image, section + 16, 0x10)
        }),
        (
            "resource size past the virtual size",
            |image, _, section| put32(image, section + 8, 0x10),
        ),
        ("root entry count past the directory", |image, _, _| {
            put16(image, RAW + 14, 0xffff)
        }),
        ("RT_RCDATA entry is data, not a directory", |image, _, _| {
            put32(image, RAW + 20, 0x18)
        }),
    ];
    for (name, corrupt) in cases {
        let mut image = base.clone();
        corrupt(&mut image, descriptor, section);
        assert_eq!(check(&image), Outcome::Malformed, "{name}");
    }
}

#[test]
fn images_without_resources_are_absent() {
    let mut image = Fixture::new(true).build();
    let descriptor = resource_descriptor(&image);
    image[descriptor..descriptor + 8].fill(0);
    assert_eq!(check(&image), Outcome::Absent);
    let mut image = Fixture::new(true).build();
    put32(&mut image, 0x98 + 108, 2);
    assert_eq!(check(&image), Outcome::Absent);
    // A zero RVA with a size is "no resources" to the Windows loader
    // (RtlImageDirectoryEntryToData), so the host cannot see a marker either.
    let mut image = Fixture::new(true).build();
    put32(&mut image, descriptor, 0);
    assert_eq!(check(&image), Outcome::Absent);
}

/// Records the buffers the parser asks the file to fill.
struct Counting<'a> {
    inner: Cursor<&'a [u8]>,
    total: u64,
    largest: usize,
}

impl Read for Counting<'_> {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        self.largest = self.largest.max(buf.len());
        let count = self.inner.read(buf)?;
        self.total += count as u64;
        Ok(count)
    }
}

impl Seek for Counting<'_> {
    fn seek(&mut self, pos: SeekFrom) -> io::Result<u64> {
        self.inner.seek(pos)
    }
}

/// Checks `image` and asserts that no buffer was larger than the file and
/// that the reads added up to little more than one pass over it. The NT
/// headers are read once as PE32 to find the magic and again as PE32+, so
/// a few hundred header bytes may be read twice.
fn check_bounded(image: &[u8]) -> Outcome {
    let mut reader = Counting {
        inner: Cursor::new(image),
        total: 0,
        largest: 0,
    };
    let outcome = match super::has_non_shipping_marker(&mut reader) {
        Ok(false) => Outcome::Absent,
        Ok(true) => Outcome::Present,
        Err(_) => Outcome::Malformed,
    };
    assert!(
        reader.largest <= image.len(),
        "asked for {} bytes from a {}-byte file",
        reader.largest,
        image.len()
    );
    assert!(
        reader.total <= image.len() as u64 + 1024,
        "read {} bytes from a {}-byte file",
        reader.total,
        image.len()
    );
    outcome
}

#[test]
fn hostile_sizes_do_not_cause_unbounded_reads() {
    let base = Fixture::new(true).build();
    let descriptor = resource_descriptor(&base);
    let section = section_header(&base);
    let cases: [(&str, Corruption); 6] = [
        ("section raw size", |image, _, section| {
            put32(image, section + 16, u32::MAX);
            put32(image, section + 8, u32::MAX)
        }),
        ("section raw offset", |image, _, section| {
            put32(image, section + 20, 0xffff_0000)
        }),
        ("resource size", |image, descriptor, section| {
            put32(image, descriptor + 4, 0xffff_0000);
            put32(image, section + 16, u32::MAX);
            put32(image, section + 8, u32::MAX)
        }),
        ("section count", |image, _, _| put16(image, 0x86, u16::MAX)),
        ("data directory count", |image, _, _| {
            put32(image, 0x98 + 108, u32::MAX)
        }),
        ("optional header size", |image, _, _| {
            put16(image, 0x94, u16::MAX)
        }),
    ];
    for (name, corrupt) in cases {
        let mut image = base.clone();
        corrupt(&mut image, descriptor, section);
        assert_ne!(check_bounded(&image), Outcome::Absent, "{name}");
    }
}

#[test]
fn reports_io_errors_as_io_errors() {
    struct Failing;
    impl Read for Failing {
        fn read(&mut self, _: &mut [u8]) -> io::Result<usize> {
            Err(io::Error::other("disk on fire"))
        }
    }
    impl Seek for Failing {
        fn seek(&mut self, _: SeekFrom) -> io::Result<u64> {
            Ok(4096)
        }
    }
    let error = super::has_non_shipping_marker(Failing).unwrap_err();
    assert_eq!(error.kind(), io::ErrorKind::Other);
}

// Local-only campaigns over real executables built by `windows.roc`. Run with
// `ROC_PE_FIXTURES=<dir> cargo test --release -- --ignored --nocapture`.
// Executables whose names contain `scenario` or `development` must carry
// the marker; every other `.exe` in the directory must not.

fn real_binaries() -> Vec<(String, Vec<u8>)> {
    let Ok(dir) = std::env::var("ROC_PE_FIXTURES") else {
        panic!("set ROC_PE_FIXTURES to a directory of .exe files");
    };
    let mut binaries: Vec<_> = std::fs::read_dir(dir)
        .unwrap()
        .map(|entry| entry.unwrap().path())
        .filter(|path| path.extension().is_some_and(|ext| ext == "exe"))
        .map(|path| {
            let name = path.file_name().unwrap().to_string_lossy().into_owned();
            (name, std::fs::read(path).unwrap())
        })
        .collect();
    binaries.sort();
    binaries
}

fn expected(name: &str) -> Outcome {
    if name.contains("scenario") || name.contains("development") {
        Outcome::Present
    } else {
        Outcome::Absent
    }
}

/// Finds the file offset of the resource directory in a real binary.
fn resource_offset(image: &[u8]) -> Option<usize> {
    let rva = get32(image, resource_descriptor(image));
    let sections = section_header(image);
    (0..section_count(image))
        .map(|index| sections + 40 * index)
        .find(|&header| {
            let va = get32(image, header + 12);
            rva != 0 && rva >= va && rva < va + get32(image, header + 8)
        })
        .map(|header| (get32(image, header + 20) + rva - get32(image, header + 12)) as usize)
}

/// Names the header or resource field at `at` in campaign reports.
fn field(image: &[u8], rsrc: usize, at: usize) -> String {
    let headers = get32(image, 0x3c) as usize;
    let optional = optional_header(image);
    let sections = section_header(image);
    let directories = resource_descriptor(image) - 16;
    if at < 0x40 {
        format!("dos+{at:#x}")
    } else if at < headers {
        "dos stub".into()
    } else if at < optional {
        format!("file header+{:#x}", at - headers)
    } else if at < directories {
        format!("optional+{:#x}", at - optional)
    } else if at < sections {
        format!(
            "data directory {}+{}",
            (at - directories) / 8,
            (at - directories) % 8
        )
    } else if at < rsrc {
        let fields = [
            "name",
            "name",
            "virtual size",
            "va",
            "raw size",
            "raw ptr",
            "relocs",
            "lines",
            "counts",
            "flags",
        ];
        format!(
            "section {} {}",
            (at - sections) / 40,
            fields[(at - sections) % 40 / 4]
        )
    } else {
        format!("rsrc+{:#x}", at - rsrc)
    }
}

#[test]
#[ignore = "needs locally built executables"]
fn real_binaries_report_their_marker() {
    for (name, image) in real_binaries() {
        assert_eq!(check_bounded(&image), expected(&name), "{name}");
        eprintln!("{name}: {:?}", expected(&name));
    }
}

/// Mutates headers and resource directories of real executables at random.
/// Every run must stay within the file; the report lists how often each
/// outcome occurred, with one example mutation for each.
#[test]
#[ignore = "local fuzzing campaign"]
fn fuzz_mutated_real_binaries() {
    let iterations: u64 = std::env::var("ROC_PE_FUZZ_ITERATIONS")
        .map(|text| text.parse().unwrap())
        .unwrap_or(20_000);
    let mut state = 0x9e37_79b9_7f4a_7c15u64;
    let mut next = move || {
        state ^= state << 13;
        state ^= state >> 7;
        state ^= state << 17;
        state
    };
    let mut outcomes = BTreeMap::<(String, Outcome), (u64, String)>::new();
    for (name, mut image) in real_binaries() {
        let Some(rsrc) = resource_offset(&image) else {
            eprintln!("{name}: no resource directory, skipped");
            continue;
        };
        let headers = section_header(&image) + 40 * section_count(&image);
        let regions = [(0, headers), (rsrc, 0x400)];
        for _ in 0..iterations {
            let mut saved = Vec::new();
            let mut log = Vec::new();
            for _ in 0..1 + next() % 4 {
                let (start, len) = regions[(next() % 2) as usize];
                let at = start + (next() as usize) % len;
                saved.push((at, image[at]));
                image[at] = match next() % 4 {
                    0 => 0,
                    1 => 0xff,
                    2 => image[at] ^ (1 << (next() % 8)),
                    _ => next() as u8,
                };
                log.push(format!("{at:#x}={:#04x}", image[at]));
            }
            let truncate = (next() % 16 == 0).then(|| (next() as usize) % (rsrc + 0x400));
            let outcome = check_bounded(&image[..truncate.unwrap_or(image.len())]);
            outcomes
                .entry((name.clone(), outcome))
                .or_insert_with(|| (0, format!("{} truncate={truncate:?}", log.join(" "))))
                .0 += 1;
            for (at, byte) in saved.into_iter().rev() {
                image[at] = byte;
            }
        }
    }
    for ((name, outcome), (count, example)) in &outcomes {
        eprintln!("{count:>8}  {name}: {outcome:?}\n          e.g. {example}");
    }
}

/// Applies every single-byte change of zero, 0xff or one flipped bit to the
/// headers and the start of the resource directory, and lists the fields
/// whose change alters the outcome.
#[test]
#[ignore = "local mutation sweep"]
fn sweep_single_byte_mutations_of_real_binaries() {
    let mut changes = BTreeMap::<String, u64>::new();
    for (name, mut image) in real_binaries() {
        let Some(rsrc) = resource_offset(&image) else {
            continue;
        };
        let baseline = expected(&name);
        let headers = section_header(&image) + 40 * section_count(&image);
        for at in (0..headers).chain(rsrc..rsrc + 0x100) {
            let original = image[at];
            let place = field(&image, rsrc, at);
            let mut values = vec![0, 0xff];
            values.extend((0..8).map(|bit| original ^ (1 << bit)));
            for value in values.into_iter().filter(|&value| value != original) {
                image[at] = value;
                let outcome = check_bounded(&image);
                if outcome != baseline {
                    let key = format!("{}: {place} -> {outcome:?}", name.trim_end_matches(".exe"));
                    *changes.entry(key).or_default() += 1;
                }
            }
            image[at] = original;
        }
    }
    for (change, count) in &changes {
        eprintln!("{count:>5}  {change}");
    }
}
