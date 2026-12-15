//! Build an MSI from a staged app. This tool runs on the packaging machine.

mod pe;
mod table_order;

use embala_msi::{FileSpec, MsiArch, MsiSpec};
use msi::{Column, Delete, Expr, Insert, Select, Update, Value};
use sha2::{Digest, Sha256};
use std::collections::BTreeSet;
use std::ffi::OsStr;
use std::fs::{self, File};
use std::io::{self, Write};
use std::path::Path;
use std::process::ExitCode;
use uuid::Uuid;

type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;

fn main() -> ExitCode {
    match run() {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("roc-windows-msi: {error}");
            ExitCode::FAILURE
        }
    }
}

const USAGE: &str = "usage: roc-windows-msi TARGET NAME ID VERSION PUBLISHER STAGE OUTPUT [DISPLAY_NAME] [--aumid AUMID]";

fn run() -> Result<()> {
    let raw_args = std::env::args_os().skip(1).collect::<Vec<_>>();
    let text = |arg: &OsStr| {
        arg.to_str()
            .map(str::to_owned)
            .ok_or("expected UTF-8 installer metadata")
    };
    let mut positional = Vec::new();
    let mut aumid: Option<String> = None;
    let mut iter = raw_args.iter();
    while let Some(arg) = iter.next() {
        if arg == "--aumid" {
            if aumid.is_some() {
                return Err(USAGE.into());
            }
            let val = iter.next().ok_or(USAGE)?;
            aumid = Some(text(val)?);
        } else {
            positional.push(text(arg)?);
        }
    }
    let [
        target,
        name,
        identifier,
        version,
        publisher,
        stage,
        output,
        optional @ ..,
    ] = positional.as_slice()
    else {
        return Err(USAGE.into());
    };
    if optional.len() > 1 {
        return Err(USAGE.into());
    }
    let arch = match target.as_str() {
        "x64mingw" => MsiArch::X86_64,
        "arm64mingw" => MsiArch::Aarch64,
        _ => return Err(format!("unknown Windows target {target}").into()),
    };
    let display_name = optional.first().map(String::as_str);
    let spec = spec(
        arch,
        name,
        display_name,
        identifier,
        version,
        publisher,
        Path::new(stage),
        aumid.as_deref(),
    )?;
    build(&spec, Path::new(output), aumid.as_deref())
}

fn build(spec: &MsiSpec, output: &Path, aumid: Option<&str>) -> Result<()> {
    embala_msi::build(spec, output)?;
    let file = fs::OpenOptions::new().read(true).write(true).open(output)?;
    let mut package = msi::Package::open(file)?;
    // ARM64 requires Windows Installer schema 500. Embala 0.15 writes 200.
    package.summary_info_mut().set_page_count(500);
    configure_install(&mut package, &spec.identifier, &spec.display_name, aumid)?;
    package.flush()?;
    let tables = table_order::schema(&package);
    drop(package);
    table_order::restore(output, &tables)?;
    Ok(())
}

fn configure_install(
    package: &mut msi::Package<File>,
    identifier: &str,
    display_name: &str,
    aumid: Option<&str>,
) -> Result<()> {
    // Keep both filesystem locations stable when the app's display name changes.
    // Supply a short alias for Windows Installer's Directory table.
    let digest = format!("{:x}", Sha256::digest(identifier));
    let directory_name = format!("{}|roc-{identifier}", &digest[..8]);
    package.update_rows(
        Update::table("Directory")
            .set("DefaultDir", Value::Str(directory_name.clone()))
            .with(Expr::col("Directory").eq(Expr::string("INSTALLDIR"))),
    )?;
    package.insert_rows(Insert::into("Directory").row(vec![
        Value::Str("AppProgramMenuFolder".into()),
        Value::Str("ProgramMenuFolder".into()),
        Value::Str(directory_name),
    ]))?;
    package.update_rows(
        Update::table("Shortcut")
            .set("Directory_", Value::Str("AppProgramMenuFolder".into()))
            .with(Expr::col("Shortcut").eq(Expr::string("AppShortcut"))),
    )?;
    package.update_rows(
        Update::table("Registry")
            .set(
                "Key",
                Value::Str(format!(r"Software\roc-native-windows\{identifier}")),
            )
            .with(Expr::col("Registry").eq(Expr::string("ShortcutRegistry"))),
    )?;
    // RemoveFolders removes this group if it is empty after RemoveShortcuts.
    package.create_table(
        "CreateFolder",
        vec![
            Column::build("Directory_").primary_key().id_string(72),
            Column::build("Component_").primary_key().id_string(72),
        ],
    )?;
    package.insert_rows(Insert::into("CreateFolder").row(vec![
        Value::Str("AppProgramMenuFolder".into()),
        Value::Str("ShortcutComponent".into()),
    ]))?;
    if let Some(aumid) = aumid {
        // Bind `PKEY_AppUserModel_ID` on the Start Menu shortcut so Windows 11
        // routes Action Center toast notifications and taskbar grouping to this app.
        package.create_table(
            "MsiShortcutProperty",
            vec![
                Column::build("MsiShortcutProperty")
                    .primary_key()
                    .id_string(72),
                Column::build("Shortcut_").id_string(72),
                Column::build("PropertyKey").string(255),
                Column::build("PropVariantValue").nullable().string(255),
            ],
        )?;
        package.insert_rows(Insert::into("MsiShortcutProperty").row(vec![
            Value::Str("AppShortcutAumid".into()),
            Value::Str("AppShortcut".into()),
            Value::Str("{9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3}, 5".into()),
            Value::Str(aumid.to_owned()),
        ]))?;
        // Register the AUMID's user-visible DisplayName under HKCU so Action Center
        // labels notifications cleanly immediately after install.
        package.insert_rows(Insert::into("Registry").row(vec![
            Value::Str("AppAumidDisplayName".into()),
            Value::Int(1), // msidbRegistryRootCurrentUser (HKCU)
            Value::Str(format!(r"Software\Classes\AppUserModelId\{aumid}")),
            Value::Str("DisplayName".into()),
            Value::Str(display_name.to_owned()),
            Value::Str("ShortcutComponent".into()),
        ]))?;
    }

    // The moved resources need new component codes. Retain the UpgradeCode
    // so Windows Installer can replace packages built with the old layout.
    const COMPONENT_NAMESPACE: Uuid = Uuid::from_u128(0x9f10b529_c5d0_4e52_817f_fdc06bdc6f2c);
    let mut components = Vec::new();
    for row in package.select_rows(Select::table("Component"))? {
        let previous = row["ComponentId"]
            .as_str()
            .ok_or("invalid component code")?;
        let code = Uuid::new_v5(&COMPONENT_NAMESPACE, previous.as_bytes());
        let shortcut = row["Component"].as_str() == Some("ShortcutComponent");
        let component = row
            .columns()
            .iter()
            .map(|column| match column.name() {
                "ComponentId" => Value::Str(format!("{:X}", code.braced())),
                "Directory_" if shortcut => Value::Str("AppProgramMenuFolder".into()),
                name => row[name].clone(),
            })
            .collect();
        components.push(component);
    }
    package.delete_rows(Delete::from("Component"))?;
    package.insert_rows(Insert::into("Component").rows(components))?;
    // Start the transaction before removing the old product so a failed
    // installation can roll back to it. ProcessComponents follows at 1600.
    package.update_rows(
        Update::table("InstallExecuteSequence")
            .set("Sequence", Value::Int(1501))
            .with(Expr::col("Action").eq(Expr::string("RemoveExistingProducts"))),
    )?;
    Ok(())
}

#[allow(clippy::too_many_arguments)]
fn spec(
    arch: MsiArch,
    name: &str,
    display_name: Option<&str>,
    identifier: &str,
    version: &str,
    publisher: &str,
    stage: &Path,
    aumid: Option<&str>,
) -> Result<MsiSpec> {
    let display_name = display_name.unwrap_or(name);
    validate_metadata(name, display_name, identifier, version, publisher, aumid)?;
    let mut files = Vec::new();
    let main_executable = format!("{name}.exe");
    add_file(stage, &main_executable, &mut files)?;
    if pe::has_non_shipping_marker(File::open(stage.join(&main_executable))?)? {
        return Err(
            "scenario and development executables cannot be packaged for distribution".into(),
        );
    }
    for notice in ["LICENSE", "THIRD_PARTY_LICENSES.md"] {
        if stage.join(notice).symlink_metadata().is_ok() {
            add_file(stage, notice, &mut files)?;
        }
    }
    match stage.join("assets").symlink_metadata() {
        Ok(meta) if meta.is_dir() => collect_assets(stage, "assets", &mut files)?,
        Ok(_) => return Err("expected assets to be a directory".into()),
        Err(error) if error.kind() == io::ErrorKind::NotFound => {}
        Err(error) => return Err(error.into()),
    }
    files.sort_by(|left, right| left.dest.cmp(&right.dest));
    let mut hash = Sha256::new();
    hash.update(b"install-layout-v2\0");
    for text in [
        env!("CARGO_PKG_VERSION"),
        arch.template(),
        name,
        identifier,
        version,
        publisher,
    ] {
        hash.update((text.len() as u64).to_le_bytes());
        hash.update(text);
    }
    if display_name != name {
        hash.update(b"display_name\0");
        hash.update((display_name.len() as u64).to_le_bytes());
        hash.update(display_name);
    }
    if let Some(aumid) = aumid {
        hash.update(b"aumid\0");
        hash.update((aumid.len() as u64).to_le_bytes());
        hash.update(aumid);
    }
    for file in &files {
        hash.update((file.dest.len() as u64).to_le_bytes());
        hash.update(&file.dest);
        let mut contents = File::open(&file.src)?;
        let mut file_hash = Sha256::new();
        io::copy(&mut contents, &mut HashWriter(&mut file_hash))?;
        hash.update(file_hash.finalize());
    }
    // Embala derives product and package IDs from the full version. A suffix
    // distinguishes architectures and changed payloads while Windows Installer
    // still compares the numeric version and keeps the same UpgradeCode.
    let version = format!(
        "{version}+{}.{:x}",
        arch.template().to_ascii_lowercase(),
        hash.finalize()
    );
    Ok(MsiSpec {
        name: name.into(),
        display_name: display_name.into(),
        version,
        identifier: identifier.into(),
        publisher: publisher.into(),
        description: display_name.into(),
        homepage: None,
        arch,
        main_executable,
        files,
        service: None,
        add_to_path: false,
        registry: Vec::new(),
    })
}

struct HashWriter<'a>(&'a mut Sha256);
impl Write for HashWriter<'_> {
    fn write(&mut self, bytes: &[u8]) -> io::Result<usize> {
        self.0.update(bytes);
        Ok(bytes.len())
    }
    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

fn validate_metadata(
    name: &str,
    display_name: &str,
    identifier: &str,
    version: &str,
    publisher: &str,
    aumid: Option<&str>,
) -> Result<()> {
    if !valid_segment(name) || name.len() > 64 || name.contains(['[', ']', '|']) {
        return Err(
            "the application name must be a Windows-safe ASCII name of at most 64 bytes".into(),
        );
    }
    if !valid_segment(display_name) || display_name.len() > 64 || display_name.contains(['[', ']'])
    {
        return Err("display_name must be a Windows-safe ASCII name of at most 64 bytes".into());
    }
    let labels = identifier.split('.').collect::<Vec<_>>();
    if identifier.len() > 96
        || labels.len() < 2
        || labels.iter().any(|label| {
            label.is_empty()
                || !label
                    .bytes()
                    .all(|byte| byte.is_ascii_lowercase() || byte.is_ascii_digit() || byte == b'-')
        })
    {
        return Err(
            "--id must be a lowercase reverse-DNS identifier, such as org.example.my-app".into(),
        );
    }
    if publisher.trim().is_empty()
        || publisher.len() > 64
        || !publisher
            .bytes()
            .all(|byte| byte.is_ascii_graphic() || byte == b' ')
    {
        return Err("--publisher must be a nonempty ASCII name of at most 64 bytes".into());
    }
    let parts = version.split('.').collect::<Vec<_>>();
    if parts.len() != 3
        || parts.iter().zip([255, 255, 65_535]).any(|(part, max)| {
            !part.bytes().all(|byte| byte.is_ascii_digit())
                || (part.len() > 1 && part.starts_with('0'))
                || part.parse::<u32>().map_or(true, |number| number > max)
        })
    {
        return Err(
            "--app-version must be MAJOR.MINOR.PATCH within MSI limits (255.255.65535)".into(),
        );
    }
    if let Some(aumid) = aumid
        && !valid_aumid(aumid)
    {
        return Err(
            "--aumid must be 2 to 4 dot-separated ASCII segments (3..=128 bytes), such as Acme.TodoApp"
                .into(),
        );
    }
    Ok(())
}

fn valid_aumid(aumid: &str) -> bool {
    if !(3..=128).contains(&aumid.len()) || !aumid.is_ascii() {
        return false;
    }
    let segments = aumid.split('.').collect::<Vec<_>>();
    if !(2..=4).contains(&segments.len()) {
        return false;
    }
    segments.iter().all(|seg| {
        let bytes = seg.as_bytes();
        !bytes.is_empty()
            && bytes[0].is_ascii_alphabetic()
            && bytes[1..]
                .iter()
                .all(|&b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-')
    })
}

fn valid_segment(segment: &str) -> bool {
    let device = segment
        .split('.')
        .next()
        .unwrap_or_default()
        .to_ascii_uppercase();
    let reserved = matches!(device.as_str(), "AUX" | "CON" | "NUL" | "PRN")
        || (device.len() == 4
            && (device.starts_with("COM") || device.starts_with("LPT"))
            && matches!(device.as_bytes()[3], b'1'..=b'9'));
    !segment.is_empty()
        && !segment.ends_with(['.', ' '])
        && !reserved
        && segment.bytes().all(|byte| {
            (byte.is_ascii_graphic() || byte == b' ') && !b"<>:\"/\\|?*".contains(&byte)
        })
}

fn add_file(root: &Path, dest: &str, files: &mut Vec<FileSpec>) -> Result<()> {
    let src = root.join(dest);
    if !src.symlink_metadata()?.is_file() {
        return Err(format!("expected a regular file at {}", src.display()).into());
    }
    files.push(FileSpec {
        src,
        dest: dest.into(),
    });
    Ok(())
}

fn collect_assets(root: &Path, prefix: &str, files: &mut Vec<FileSpec>) -> Result<()> {
    let mut names = BTreeSet::new();
    for entry in fs::read_dir(root.join(prefix))? {
        let entry = entry?;
        let name = entry.file_name();
        let name = name
            .to_str()
            .filter(|name| valid_segment(name))
            .ok_or_else(|| {
                format!(
                    "MSI asset names must be Windows-safe ASCII: {}",
                    entry.path().display()
                )
            })?;
        if !names.insert(name.to_ascii_lowercase()) {
            return Err(format!("assets have the same Windows name in {prefix}: {name}").into());
        }
        let dest = format!("{prefix}/{name}");
        if entry.file_type()?.is_dir() {
            collect_assets(root, &dest, files)?;
        } else {
            add_file(root, &dest, files)?;
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use msi::{Package, Select};
    use std::io::{Cursor, Read};

    #[cfg(windows)]
    fn assert_windows_installer_opens_database(path: &Path) {
        use std::os::windows::ffi::OsStrExt;

        #[link(name = "msi")]
        unsafe extern "system" {
            fn MsiOpenDatabaseW(path: *const u16, mode: *const u16, handle: *mut u32) -> u32;
            fn MsiCloseHandle(handle: u32) -> u32;
        }

        let path: Vec<_> = path.as_os_str().encode_wide().chain([0]).collect();
        let mut handle = 0;
        // SAFETY: The path is NUL terminated, the null mode requests
        // read-only access, and the result is written into a valid handle.
        let result = unsafe { MsiOpenDatabaseW(path.as_ptr(), std::ptr::null(), &mut handle) };
        assert_eq!(result, 0, "Windows Installer rejected the MSI database");
        // SAFETY: The successful call returned an open database handle.
        assert_eq!(unsafe { MsiCloseHandle(handle) }, 0);
    }

    #[test]
    fn installers_embed_assets_and_use_distinct_package_codes() {
        let dir = std::env::temp_dir().join(format!(
            "roc-windows-msi-test-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        fs::create_dir(&dir).unwrap();
        let cleanup = Cleanup(dir);
        let dir = &cleanup.0;
        fs::create_dir_all(dir.join("assets/images")).unwrap();
        fs::write(dir.join("demo.exe"), b"demo program").unwrap();
        fs::write(dir.join("assets/images/sample.bmp"), b"demo asset").unwrap();
        fs::write(dir.join("LICENSE"), b"demo license").unwrap();
        let default_name = spec(
            MsiArch::X86_64,
            "demo",
            None,
            "org.example.demo",
            "1.2.3",
            "Example",
            dir,
            None,
        )
        .unwrap();
        assert_eq!(default_name.display_name, "demo");
        assert_eq!(default_name.main_executable, "demo.exe");
        let mut identities = Vec::new();
        for arch in [MsiArch::X86_64, MsiArch::Aarch64] {
            let input = spec(
                arch,
                "demo",
                Some("Aurora Player"),
                "org.example.demo",
                "1.2.3",
                "Example",
                dir,
                None,
            )
            .unwrap();
            let output = dir.join(format!("{}.msi", arch.template()));
            build(&input, &output, None).unwrap();
            #[cfg(windows)]
            assert_windows_installer_opens_database(&output);
            let first = fs::read(&output).unwrap();
            build(&input, &output, None).unwrap();
            assert_eq!(first, fs::read(&output).unwrap());

            let mut package = Package::open(Cursor::new(first)).unwrap();
            let summary = package.summary_info();
            assert_eq!(summary.arch(), Some(arch.template()));
            assert_eq!(summary.page_count(), Some(500));
            let package_code = summary.uuid().unwrap();
            let properties = package
                .select_rows(Select::table("Property"))
                .unwrap()
                .map(|row| {
                    (
                        row[0].as_str().unwrap().to_owned(),
                        row[1].as_str().unwrap().to_owned(),
                    )
                })
                .collect::<std::collections::BTreeMap<_, _>>();
            assert_eq!(properties["ProductVersion"], "1.2.3");
            assert_eq!(properties["Manufacturer"], "Example");
            assert_eq!(properties["ProductName"], "Aurora Player");
            let shortcuts = package
                .select_rows(Select::table("Shortcut"))
                .unwrap()
                .collect::<Vec<_>>();
            let [shortcut] = shortcuts.as_slice() else {
                panic!("expected one Start menu shortcut")
            };
            assert_eq!(shortcut[1].as_str(), Some("AppProgramMenuFolder"));
            assert!(shortcut[2].as_str().unwrap().ends_with("|Aurora Player"));
            let (install_dir, start_menu_group) = directory_names(&mut package);
            assert!(install_dir.ends_with("|roc-org.example.demo"));
            assert_eq!(install_dir, start_menu_group);
            let create_folders = package
                .select_rows(Select::table("CreateFolder"))
                .unwrap()
                .collect::<Vec<_>>();
            assert_eq!(create_folders.len(), 1);
            assert_eq!(create_folders[0][0].as_str(), Some("AppProgramMenuFolder"));
            assert_eq!(create_folders[0][1].as_str(), Some("ShortcutComponent"));
            assert_eq!(shortcut[8], msi::Value::Null); // Default icon comes from the target.
            assert_eq!(shortcut[11].as_str(), Some("INSTALLDIR"));
            let target = shortcut[4].as_str().unwrap().to_owned();
            let files = package
                .select_rows(Select::table("File"))
                .unwrap()
                .map(|row| {
                    (
                        row[0].as_str().unwrap().to_owned(),
                        row[2].as_str().unwrap().to_owned(),
                    )
                })
                .collect::<Vec<_>>();
            let executable = files
                .iter()
                .find(|(_, name)| name.ends_with("|demo.exe"))
                .unwrap();
            assert_eq!(target, format!("[#{}]", executable.0));
            let actions = package
                .select_rows(Select::table("InstallExecuteSequence"))
                .unwrap()
                .map(|row| {
                    (
                        row[0].as_str().unwrap().to_owned(),
                        row[2].as_int().unwrap(),
                    )
                })
                .collect::<std::collections::BTreeMap<_, _>>();
            assert!(actions["InstallInitialize"] < actions["RemoveExistingProducts"]);
            assert!(actions["RemoveExistingProducts"] < actions["ProcessComponents"]);
            assert!(actions["RemoveShortcuts"] < actions["RemoveFiles"]);
            let msi_file = files
                .iter()
                .find(|(_, name)| name.ends_with("sample.bmp"))
                .unwrap();
            let stream = package
                .select_rows(Select::table("Media"))
                .unwrap()
                .next()
                .unwrap()[3]
                .as_str()
                .unwrap()
                .trim_start_matches('#')
                .to_owned();
            let mut cabinet = Vec::new();
            package
                .read_stream(&stream)
                .unwrap()
                .read_to_end(&mut cabinet)
                .unwrap();
            let mut cabinet = cab::Cabinet::new(Cursor::new(cabinet)).unwrap();
            let mut payload = Vec::new();
            cabinet
                .read_file(&msi_file.0)
                .unwrap()
                .read_to_end(&mut payload)
                .unwrap();
            assert_eq!(payload, b"demo asset");
            assert!(files.iter().any(|(_, name)| name.ends_with("LICENSE")));
            identities.push((
                package_code,
                properties["ProductCode"].clone(),
                properties["UpgradeCode"].clone(),
            ));
        }
        assert_ne!(identities[0].0, identities[1].0);
        assert_ne!(identities[0].1, identities[1].1);
        assert_eq!(identities[0].2, identities[1].2);

        let other_app = spec(
            MsiArch::X86_64,
            "demo",
            Some("Aurora Player"),
            "con.example.other",
            "1.2.3",
            "Example",
            dir,
            None,
        )
        .unwrap();
        let output = dir.join("other.msi");
        build(&other_app, &output, None).unwrap();
        let mut other = Package::open(File::open(output).unwrap()).unwrap();
        let (install_dir, start_menu_group) = directory_names(&mut other);
        assert!(install_dir.ends_with("|roc-con.example.other"));
        assert_eq!(install_dir, start_menu_group);
    }

    fn directory_names<R: Read + std::io::Seek>(package: &mut Package<R>) -> (String, String) {
        let directories = package
            .select_rows(Select::table("Directory"))
            .unwrap()
            .collect::<Vec<_>>();
        let select = |id| {
            directories
                .iter()
                .find(|row| row["Directory"].as_str() == Some(id))
                .unwrap()
        };
        let install = select("INSTALLDIR");
        let menu = select("AppProgramMenuFolder");
        assert_eq!(
            install["Directory_Parent"].as_str(),
            Some("ProgramFiles64Folder")
        );
        assert_eq!(menu["Directory_Parent"].as_str(), Some("ProgramMenuFolder"));
        (
            install["DefaultDir"].as_str().unwrap().to_owned(),
            menu["DefaultDir"].as_str().unwrap().to_owned(),
        )
    }

    #[test]
    fn validates_the_display_name_before_packaging() {
        for name in ["", "Invalid/Name", "Unclosed [", "COM1", "Non-ASCII é"] {
            assert!(
                validate_metadata("demo", name, "org.example.demo", "1.2.3", "Example", None)
                    .is_err()
            );
        }
        assert!(
            validate_metadata(
                "demo",
                "Aurora Player",
                "org.example.demo",
                "1.2.3",
                "Example",
                Some("Acme.ReadingList")
            )
            .is_ok()
        );
        for bad_aumid in ["", "Single", "A.B.C.D.E", "1Bad.App", "Acme.Bad/Id"] {
            assert!(
                validate_metadata(
                    "demo",
                    "Aurora Player",
                    "org.example.demo",
                    "1.2.3",
                    "Example",
                    Some(bad_aumid)
                )
                .is_err()
            );
        }
    }

    #[test]
    fn aumid_writes_shortcut_property_and_hkcu_registry_rows() {
        let dir = std::env::temp_dir().join(format!(
            "roc-windows-msi-aumid-test-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        fs::create_dir(&dir).unwrap();
        let cleanup = Cleanup(dir);
        let dir = &cleanup.0;
        fs::write(dir.join("demo.exe"), b"demo program").unwrap();

        let aumid = "Acme.TodoApp";
        let with_aumid = spec(
            MsiArch::X86_64,
            "demo",
            Some("Todo App"),
            "org.example.demo",
            "1.0.0",
            "Acme",
            dir,
            Some(aumid),
        )
        .unwrap();
        let without_aumid = spec(
            MsiArch::X86_64,
            "demo",
            Some("Todo App"),
            "org.example.demo",
            "1.0.0",
            "Acme",
            dir,
            None,
        )
        .unwrap();
        assert_ne!(with_aumid.version, without_aumid.version);

        let output = dir.join("aumid.msi");
        build(&with_aumid, &output, Some(aumid)).unwrap();
        #[cfg(windows)]
        assert_windows_installer_opens_database(&output);
        let first = fs::read(&output).unwrap();
        build(&with_aumid, &output, Some(aumid)).unwrap();
        assert_eq!(first, fs::read(&output).unwrap());

        let mut package = Package::open(Cursor::new(first)).unwrap();
        let props = package
            .select_rows(Select::table("MsiShortcutProperty"))
            .unwrap()
            .collect::<Vec<_>>();
        assert_eq!(props.len(), 1);
        assert_eq!(
            props[0]["MsiShortcutProperty"].as_str(),
            Some("AppShortcutAumid")
        );
        assert_eq!(props[0]["Shortcut_"].as_str(), Some("AppShortcut"));
        assert_eq!(
            props[0]["PropertyKey"].as_str(),
            Some("{9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3}, 5")
        );
        assert_eq!(props[0]["PropVariantValue"].as_str(), Some(aumid));

        let regs = package
            .select_rows(Select::table("Registry"))
            .unwrap()
            .collect::<Vec<_>>();
        let aumid_reg = regs
            .iter()
            .find(|r| r["Registry"].as_str() == Some("AppAumidDisplayName"))
            .expect("AppAumidDisplayName registry row");
        assert_eq!(aumid_reg["Root"].as_int(), Some(1));
        assert_eq!(
            aumid_reg["Key"].as_str(),
            Some(r"Software\Classes\AppUserModelId\Acme.TodoApp")
        );
        assert_eq!(aumid_reg["Name"].as_str(), Some("DisplayName"));
        assert_eq!(aumid_reg["Value"].as_str(), Some("Todo App"));
        assert_eq!(aumid_reg["Component_"].as_str(), Some("ShortcutComponent"));
    }

    struct Cleanup(std::path::PathBuf);
    impl Drop for Cleanup {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }
}
