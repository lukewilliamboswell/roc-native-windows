import cli.Cmd
import cli.Env
import cli.Http
import cli.OsStr
import cli.Path
import cli.System
import http.Request
import Meta

## Windows MSI packager download and invocation.
Msi := [].{

	# scripts/release.roc replaces this default with the release's packagers.
	release_packagers : List({ system : Str, url : Str, sha256 : Str })
	release_packagers = []

	download! : Str, U64 => Try(List(U8), _)
	download! = |url, limit| {
		request = Request.from_method(GET).with_uri(url).with_timeout(TimeoutMilliseconds(60_000))
		response = Http.send_streaming!(request, { max_redirects: 5 }) ? |problem| DownloadFailed(url, Str.inspect(problem))
		if response.status() != 200 {
			return Err(DownloadFailed(url, "HTTP ${response.status().to_str()}"))
		}
		response.read_to_end!(MaxBytes(limit)).map_err(|problem| DownloadFailed(url, Str.inspect(problem)))
	}

	helper! : Path.Path => Try(Str, _)
	helper! = |stage| {
		override = Env.var_str!(OsStr.from_str("ROC_WINDOWS_MSI")) ?? ""
		if !override.is_empty() {
			return if (Cmd.check_available!(override)) Ok(override) else Err(PackagerMissing(override))
		}
		system = System.target!()
		id = match (system.os(), system.arch()) {
			(MacOS(_), Arm64) => "macos-arm64"
			(MacOS(_), X64) => "macos-x64"
			(Windows(_), Arm64) => "windows-arm64"
			(Windows(_), X64) => "windows-x64"
			(Linux(_), Arm64) => "linux-arm64"
			(Linux(_), X64) => "linux-x64"
		}
		match Msi.release_packagers.find_first(|asset| asset.system == id) {
			Ok(asset) => {
				bytes = Msi.download!(asset.url, 32 * 1024 * 1024)?
				if Crypto.SHA256.hash(bytes).to_hex() != asset.sha256 {
					return Err(DownloadDigest(asset.url))
				}
				windows = id.starts_with("windows-")
				destination = stage.join(if (windows) "roc-windows-msi.exe" else "roc-windows-msi")
				Path.write_bytes!(destination, bytes)?
				program = Path.absolute!(destination)?.display()
				if !windows {
					made = Cmd.new("/bin/chmod").args(["700", OsStr.from_str(program)]).inherit_stdio().run!()?
					if made.status != Exited(0) {
						return Err(ChildFailed("prepare the MSI packager", Str.inspect(made.status)))
					}
				}
				Ok(program)
			}
			Err(_) => if (Cmd.check_available!("roc-windows-msi")) Ok("roc-windows-msi") else Err(PackagerMissing("roc-windows-msi"))
		}
	}

	write! : { dir : Str, name : Str, target : Str }, Meta.MsiMetadata, Try(Str, [Missing]), Try(Str, [Missing]), Path.Path, Path.Path => Try({}, _)
	write! = |built, metadata, display_name, aumid, stage, file| {
		helper = Msi.helper!(stage)?
		id = if (metadata.id.is_empty()) "org.roc-lang.local.${built.name}" else metadata.id
		common = [built.target, built.name, id, metadata.version, metadata.publisher, built.dir, file.display()]
		with_name = match display_name {
			Ok(title) => common.append(title)
			Err(Missing) => common
		}
		args = match aumid {
			Ok(aid) => with_name.append("--aumid").append(aid)
			Err(Missing) => with_name
		}
		outcome = Cmd.new(OsStr.from_str(helper)).args(args.map(OsStr.from_str)).inherit_stdio().run!()?
		if outcome.status == Exited(0) {
			Ok({})
		} else {
			Err(ChildFailed("MSI packaging", Str.inspect(outcome.status)))
		}
	}
}
