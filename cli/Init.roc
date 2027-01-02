import cli.Env
import cli.OsStr
import cli.Path
import cli.Stdout
import Bundle
import Command
import Meta
import PlatformOverride
import Workflow

## Create an app in DIR (by default, the current directory) from offline embedded scaffolds.
Init := [].{

	Step : { path : Str, contents : [Text(Str), Bytes(List(U8))] }

	plan : Str, Str, Str, Command.Template -> List(Step)
	plan = |name, reference, workflow, template| {
		(files, template_id) = match template {
			Starter => (Bundle.starter, "com.example.mediaplayer")
			Simple => (Bundle.simple, "com.example.counter")
		}
		scaffold = files.map(
			|file| {
				updated = match file.contents {
					Text(text) => Text(rewrite_file(file.path, text, { source: reference, template_id, project: name, version: Bundle.version }))
					Bytes(bytes) => Bytes(bytes)
				}
				{ path: file.path, contents: updated }
			},
		)
		scaffold.concat([
			{ path: ".gitignore", contents: Text(gitignore) },
			{ path: Workflow.path, contents: Text(workflow) },
		])
	}

	run! : Command.Initialized => Try({}, _)
	run! = |{ dir, override, template }| {
		location = if (dir == ".") Env.cwd!()?.display() else dir.drop_suffix("/")
		reference = Init.platform_reference!(dir, override)?
		steps = Init.plan(Meta.app_name(location), reference, Workflow.text!()?, template)
		for step in steps {
			target = Init.place(dir, step.path)
			if Path.exists!(Path.utf8(target))? {
				return Err(InitConflict(target))
			}
		}
		for step in steps {
			target = Init.place(dir, step.path)
			parent = Str.join_with(target.replace_each("\\", "/").split_on("/").drop_last(1), "/")
			if !parent.is_empty() {
				Path.create_all!(Path.utf8(parent))?
			}
			match step.contents {
				Text(text) => Path.write_utf8!(Path.utf8(target), text)?
				Bytes(bytes) => Path.write_bytes!(Path.utf8(target), bytes)?
			}
		}
		Stdout.line!("Created ${Init.place(dir, "src/main.roc")}. From ${dir}, build with ${Command.tool_name} build.")
	}

	platform_reference! : Str, PlatformOverride.Choice => Try(Str, _)
	platform_reference! = |dir, override| {
		chosen = match override {
			ReplacePlatform(value) => value
			DefaultPlatform => {
				configured = Env.var_str!(OsStr.from_str("ROC_WINDOWS_PLATFORM")) ?? ""
				if (!configured.is_empty()) configured else Bundle.platform_url
			}
		}
		reference = if PlatformOverride.is_url(chosen) {
			chosen
		} else {
			src_path = Path.utf8(Init.place(dir, "src"))
			target_path = Path.utf8(chosen)
			if !Path.is_file!(target_path)? {
				return Err(MissingPlatform(chosen))
			}
			directory = resolve_path!(Path.absolute!(src_path)?)?
			target = resolve_path!(Path.absolute!(target_path)?)?
			style = match Path.to_raw(directory) {
				WindowsU16s(_) => Windows
				_ => Posix
			}
			PlatformOverride.relative_path(directory.display(), target.display(), style) ? |_| DifferentDrive
		}
		if PlatformOverride.can_declare(reference) {
			Ok(reference)
		} else {
			Err(InvalidPlatform(chosen))
		}
	}

	place : Str, Str -> Str
	place = |dir, path| if (dir == ".") path else "${dir.drop_suffix("/")}/${path}"

	with_platform : Str, Str -> Str
	with_platform = |source, url|
		match source.split_on("platform \"") {
			[before, rest, ..] =>
				match rest.split_on("\"") {
					[_, .. as after] => "${before}platform \"${url}\"${Str.join_with(after, "\"")}"
					_ => source
				}
			_ => source
		}
}

rewrite_file : Str, Str, { source : Str, template_id : Str, project : Str, version : Str } -> Str
rewrite_file = |path, text, { source, template_id, project, version }|
	match path {
		"src/main.roc" => Init.with_platform(text, source)
		"windows.json" => text.replace_first("\"${template_id}\"", "\"com.example.${project}\"")
		"README.md" => {
			revision = if (version == "development") "main" else version
			text.replace_each("../../docs/images/", "https://raw.githubusercontent.com/lukewilliamboswell/roc-native-windows/${revision}/docs/images/")
		}
		_ => text
	}

resolve_path! : Path.Path => Try(Path.Path, _)
resolve_path! = |path|
	match Path.canonicalize!(path) {
		Ok(resolved) => Ok(resolved)
		Err(PathErr(NotFound, _)) as missing =>
			match (Path.parent(path), Path.filename(path)) {
				(Ok(parent), Ok(name)) => resolve_path!(parent).map_ok(|resolved| resolved.join(name.display()))
				_ => missing
			}
		Err(problem) => Err(problem)
	}

gitignore =
	\\# Written by `${Command.tool_name}`:
	\\/build/
	\\/dist/
	\\/.roc-fuzz/
	\\/.roc-star/
	\\/config/selected/
	\\/config/.selected.*/
	\\/.zig-cache/
	\\

expect {
	source = "app [grants, main] { logic: \"../logic/main.roc\", pf: platform \"../../../platform/main.roc\" }"
	Init.with_platform(source, "https://x/0.0.1/h.tar.zst") == "app [grants, main] { logic: \"../logic/main.roc\", pf: platform \"https://x/0.0.1/h.tar.zst\" }"
}

expect {
	here = Init.plan("my-app", Bundle.platform_url, "", Starter).map(|step| step.path)
	!here.contains("windows.roc")
		and [
			"README.md",
			"src/main.roc",
			"logic/main.roc",
			"windows.json",
			".gitignore",
			".github/workflows/release.yml",
		].all(|path| here.contains(path))
}

expect {
	steps = Init.plan("my-counter", "../../platform/main.roc", "wf", Simple)
	paths = steps.map(|step| step.path)
	manifest = steps.keep_if(|step| step.path == "windows.json").first().map_ok(|step| step.contents)
	main_file = steps.keep_if(|step| step.path == "src/main.roc").first().map_ok(|step| step.contents)
	main_ok = match main_file {
		Ok(Text(text)) => text.contains("pf: platform \"../../platform/main.roc\"")
		_ => Bool.False
	}
	manifest_ok = match manifest {
		Ok(Text(text)) => text.contains("\"com.example.my-counter\"")
		_ => Bool.False
	}
	main_ok and manifest_ok and paths.contains("tests/specs/counter.scm") and paths.contains(".github/workflows/release.yml")
}

expect [Starter, Simple].all(
	|template|
		Init.plan("example", Bundle.platform_url, "", template).all(
			|step|
				match step.contents {
					Text(text) if step.path.ends_with(".roc") => !text.contains("# tag::") and !text.contains("# end::") and !text.contains("# TODO(")
					_ => Bool.True
				},
		),
)
