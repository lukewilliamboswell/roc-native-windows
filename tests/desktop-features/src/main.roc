app [grants, main] { pf: platform "../../../platform/main.roc" }

import pf.App
import pf.Clipboard
import pf.Effect
import pf.Files
import pf.Grants
import pf.Notifications
import pf.Print
import pf.Program
import pf.Signals as Engine exposing [Elem, Signal]
import pf.SignalsUi as Ui
import pf.SingleInstance
import pf.Tray

## Internal desktop integration test fixture exercising Window placement &
## minimize-to-tray, Tray icon & quit, Notifications, Print, and SingleInstance
## with Boot Section 16 launch URLs and launch files.
main : Program.Program(_)
main = Engine.program_store(
	{
		url_schemes: ["rnw-test"],
		launch_files: AcceptLaunchFiles,
	},
	|boot| {
		boot_url_text = match App.boot_url(boot) {
			Ok(url) => url
			Err(NoUrl) => "none"
		}
		boot_file_names = Str.join_with(boot.launch_files.map(|f| f.name()), ",")
		boot_files_text = "${boot.launch_files.len().to_str()}:${boot_file_names}:refused=${boot.launch_files_refused.to_str()}"
		store_with_boot(boot_url_text, boot_files_text)
	},
	|_| view(),
)

grants = Grants.use([
	Grants.files,
	Grants.clipboard,
	Grants.tray,
	Grants.notifications({ app_id: "Roc.DesktopFeatures" }),
	Grants.print,
	Grants.single_instance({ app_id: "Roc.DesktopFeatures" }),
])

ToastAction : [Idle, SendValid, SendInvalid, DismissDue, ClearAll, QueryStatus]

PrintAction : [Idle, PrintScene, PrintPages]

QuitMode : [StayOpen, SoftQuit, ForceQuit]

HtmlAskAction : [IdleHtmlAsk, AskNoGesture, AskTooLarge]

FolderTraverseReq := { seq : U64, target : [NoFolderTarget, FolderTarget(Files.Folder)] }.{
	is_eq : FolderTraverseReq, FolderTraverseReq -> Bool
	is_eq = |a, b| a.seq == b.seq
}

SaveTargetWriteReq := { seq : U64, target : [NoSaveTarget, SaveTarget(Files.SaveTarget)] }.{
	is_eq : SaveTargetWriteReq, SaveTargetWriteReq -> Bool
	is_eq = |a, b| a.seq == b.seq
}

VerifyAbsentReq := { seq : U64, name : Str, path : Str }.{
	is_eq : VerifyAbsentReq, VerifyAbsentReq -> Bool
	is_eq = |a, b| a.seq == b.seq
}

initial_html_ask : HtmlAskAction
initial_html_ask = IdleHtmlAsk

no_folder_req : FolderTraverseReq
no_folder_req = FolderTraverseReq.{ seq: 0, target: NoFolderTarget }

no_save_req : SaveTargetWriteReq
no_save_req = SaveTargetWriteReq.{ seq: 0, target: NoSaveTarget }

no_absent_req : VerifyAbsentReq
no_absent_req = VerifyAbsentReq.{ seq: 0, name: "", path: "" }

initial_toast : ToastAction
initial_toast = Idle

initial_print : PrintAction
initial_print = Idle

initial_quit : QuitMode
initial_quit = StayOpen

store_with_boot = |boot_url_text, boot_files_text| Engine.store(
	DesktopFeatures,
	{
		boot_url: Engine.cell(boot_url_text),
		boot_files: Engine.cell(boot_files_text),
		warm_url: Engine.cell("none"),
		warm_files: Engine.cell("0::refused=0"),
		hidden: Engine.cell(Bool.False),
		tray_clicks: Engine.cell(0.U64),
		placement: Engine.cell("unset"),
		toast_seq: Engine.cell(0.U64),
		toast_action: Engine.cell(initial_toast),
		toast_result: Engine.cell("none"),
		toast_status: Engine.cell("unknown"),
		toast_event: Engine.cell("none"),
		print_seq: Engine.cell(0.U64),
		print_action: Engine.cell(initial_print),
		print_result: Engine.cell("none"),
		quit_mode: Engine.cell(initial_quit),
		copy_html_result: Engine.cell("idle"),
		copy_html_ask_seq: Engine.cell(0.U64),
		copy_html_ask_action: Engine.cell(initial_html_ask),
		copy_html_auto: Engine.cell("idle"),
		copy_html_ask: Engine.cell("idle"),
		watch_event: Engine.cell("waiting"),
		folder_req: Engine.cell(no_folder_req),
		folder_entries: Engine.cell(""),
		folder_subdirs: Engine.cell(""),
		folder_walk: Engine.cell(""),
		save_write_req: Engine.cell(no_save_req),
		verify_absent_req: Engine.cell(no_absent_req),
		save_result: Engine.cell("idle"),
		tree_selected: Engine.cell(NoSelection),
		tree_expanded: Engine.cell(Set.empty()),
	}.Engine.Cells,
)

store_def = store_with_boot("none", "0::refused=0")

cells = store_def.cells()

format_placement : Ui.WindowPlacement -> Str
format_placement = |p| {
	mode = match p.mode {
		Normal => "normal"
		Maximized => "maximized"
		Minimized => "minimized"
		Fullscreen => "fullscreen"
	}
	"${p.x.to_str()},${p.y.to_str()},${p.width.to_str()}x${p.height.to_str()},${mode}"
}

format_toast_event : Notifications.Event -> Str
format_toast_event = |ev| match ev {
	Activated({ tag, action, payload, .. }) => match action {
		Body => "activated:${tag}:body:${payload}"
		Button(id) => "activated:${tag}:button:${id}:${payload}"
	}
	Dismissed({ tag, reason, .. }) => match reason {
		UserCanceled => "dismissed:${tag}:user-canceled"
		ApplicationHidden => "dismissed:${tag}:application-hidden"
		TimedOut => "dismissed:${tag}:timed-out"
	}
}

format_print_result : Try(Print.PrintSummary, Print.PrintError) -> Str
format_print_result = |res| match res {
	Ok({ pages_printed, copies }) => "printed:${pages_printed.to_str()}:${copies.to_str()}"
	Err(err) => "err:${Str.inspect(err)}"
}

labelled_text = |id, sig| Engine.element("prim-text", [Engine.test_id(id)], [Engine.text_s(sig)])

view : () -> Elem(Engine.StoreRoot(_))
view = || {
	vis = cells.hidden.signal().map(|h| if (h) Hidden else Visible)
	tooltip = cells.tray_clicks.signal().map(|n| "Desktop Test (${n.to_str()})")
	toast_req = cells.toast_seq.signal().map2(
		cells.toast_action.signal(),
		|seq, act| (seq, act),
	)
	print_req = cells.print_seq.signal().map2(
		cells.print_action.signal(),
		|seq, act| (seq, act),
	)

	Ui.window(
		{
			title: Engine.const(Title("Desktop Features")),
			visibility: vis,
			on_minimize: Handle(Engine.handle(|_| [cells.hidden.set(Bool.True)])),
			on_placement_change: Handle(Engine.handle(|p| [cells.placement.set(format_placement(p))])),
			tray: Tray({
				tooltip,
				on_event: Engine.handle(
					|ev| match ev {
						Click | DoubleClick => [cells.hidden.set(Bool.False), cells.tray_clicks.update(|n| n + 1)]
						MiddleClick | ContextMenu => [cells.tray_clicks.update(|n| n + 1)]
					},
				),
			}),
		},
		Ui.vstack(
			{ padding: Uniform(12), spacing: 6 },
			[
				Engine.watch(
					Engine.const({}),
					|_| [Notifications.events({})],
					Engine.react(
						|_, res| match res {
							Ok(ev) => [cells.toast_event.set(format_toast_event(ev))]
							Err(_) => []
						},
					),
				),
				Engine.watch(
					Engine.const({}),
					|_| [SingleInstance.activations({})],
					Engine.react(
						|_, res| match res {
							Ok({ url, files, refused }) => {
								u = match url {
									Url(s) => s
									NoUrl => "none"
								}
								names = Str.join_with(files.map(|f| f.name()), ",")
								[
									cells.warm_url.set(u),
									cells.warm_files.set("${files.len().to_str()}:${names}:refused=${refused.to_str()}"),
								]
							}
							Err(_) => []
						},
					),
				),
				Engine.watch(
					toast_req,
					|(seq, act)| match act {
						SendValid => [
							Notifications.send({
								title: "Task Due",
								body: "Finish release notes",
								tag: "due",
								group: "tasks",
								payload: "id=${seq.to_str()}",
								expiration: AfterSeconds(10),
								actions: [{ id: "open", label: "Open" }],
							}),
						]
						SendInvalid => [Notifications.send({ title: "" })]
						_ => []
					},
					Engine.react(
						|_, res| match res {
							Ok({}) => [cells.toast_result.set("ok")]
							Err(err) => [cells.toast_result.set("err:${Str.inspect(err)}")]
						},
					),
				),
				Engine.watch(
					toast_req,
					|(_, act)| match act {
						QueryStatus => [Notifications.status({})]
						_ => []
					},
					Engine.react(
						|_, res| match res {
							Ok(st) => [cells.toast_status.set(Str.inspect(st))]
							Err(err) => [cells.toast_status.set("err:${Str.inspect(err)}")]
						},
					),
				),
				Engine.watch(
					print_req,
					|(_, act)| match act {
						Idle => []
						PrintScene => [
							Print.scene({
								target_ref: "print-target",
								doc_name: "Desktop Scene",
								quality: Draft,
							}),
						]
						PrintPages => [
							Print.pages({
								doc_name: "Desktop Pages",
								quality: Draft,
								pages: [
									SceneRef("print-target"),
									RasterRgba({ width: 2, height: 2, rgba: [0, 0, 255, 255, 0, 0, 255, 255, 0, 0, 255, 255, 0, 0, 255, 255] }),
								],
							}),
						]
					},
					Engine.react(|_, res| [cells.print_result.set(format_print_result(res))]),
				),
				Engine.watch(
					cells.quit_mode.signal(),
					|mode| match mode {
						StayOpen => []
						SoftQuit => [Effect.command(Tray.quit({}))]
						ForceQuit => [Effect.command(Tray.force_quit({}))]
					},
					Engine.ignore({}),
				),
				Engine.watch(
					Engine.const(["tests/fixtures/sample.txt"]),
					|paths| [Files.watch_paths({ paths, debounce_ms: 50 })],
					Engine.react(
						|_, res| match res {
							Ok({ path, kind }) => {
								label = match kind {
									Modified => "modified"
									Removed => "removed"
								}
								[cells.watch_event.set("${label}:${path}")]
							}
							Err(err) => [cells.watch_event.set("err:${Str.inspect(err)}")]
						},
					),
				),
				Engine.watch(
					Engine.const({}),
					|_| [Clipboard.write_html({ html: "<b>auto</b>", text: "auto" })],
					Engine.react(
						|_, res| match res {
							Ok({}) => [cells.copy_html_auto.set("ok")]
							Err(err) => [cells.copy_html_auto.set("err:${Str.inspect(err)}")]
						},
					),
				),
				Engine.watch(
					cells.copy_html_ask_seq.signal().map2(cells.copy_html_ask_action.signal(), |seq, act| (seq, act)),
					|(_, act)| match act {
						IdleHtmlAsk => []
						AskNoGesture => [Clipboard.write_html({ html: "<b>hi</b>", text: "hi" })]
						AskTooLarge => {
							half = Str.repeat("a", 4_194_305)
							[Clipboard.write_html({ html: half, text: half })]
						}
					},
					Engine.react(
						|_, res| match res {
							Ok({}) => [cells.copy_html_ask.set("ok")]
							Err(err) => [cells.copy_html_ask.set("err:${Str.inspect(err)}")]
						},
					),
				),
				Engine.watch(
					cells.folder_req.signal(),
					|FolderTraverseReq.({ target, .. })| match target {
						NoFolderTarget => []
						FolderTarget(folder) => [folder.entries({})]
					},
					Engine.react(
						|_, res| match res {
							Ok({ children, .. }) => [cells.folder_entries.set("entries=${children.len().to_str()}")]
							Err(err) => [cells.folder_entries.set("entries=err:${Str.inspect(err)}")]
						},
					),
				),
				Engine.watch(
					cells.folder_req.signal(),
					|FolderTraverseReq.({ target, .. })| match target {
						NoFolderTarget => []
						FolderTarget(folder) => [folder.subdirectories({})]
					},
					Engine.react(
						|_, res| match res {
							Ok({ folders, .. }) => [cells.folder_subdirs.set("subdirs=${Str.join_with(folders.map(|f| f.name()), ",")}")]
							Err(err) => [cells.folder_subdirs.set("subdirs=err:${Str.inspect(err)}")]
						},
					),
				),
				Engine.watch(
					cells.folder_req.signal(),
					|FolderTraverseReq.({ target, .. })| match target {
						NoFolderTarget => []
						FolderTarget(folder) => [folder.walk({})]
					},
					Engine.react(
						|_, res| match res {
							Ok({ entries, .. }) => {
								formatted = entries.map(
									|entry| {
										k = match entry.kind {
											File => "File"
											Folder => "Folder"
										}
										"${entry.path}:${k}:${entry.size.to_str()}"
									},
								)
								[cells.folder_walk.set("walk=${Str.join_with(formatted, ",")}")]
							}
							Err(err) => [cells.folder_walk.set("walk=err:${Str.inspect(err)}")]
						},
					),
				),
				Engine.watch(
					cells.save_write_req.signal(),
					|SaveTargetWriteReq.({ target, .. })| match target {
						NoSaveTarget => []
						SaveTarget(save_target) => [save_target.write(Text("zip-payload"))]
					},
					Engine.react(
						|_, res| match res {
							Ok({ name, bytes_written, .. }) => [cells.save_result.set("saved:${name}:${bytes_written.to_str()}")]
							Err(err) => [cells.save_result.set("err:${Str.inspect(err)}")]
						},
					),
				),
				Engine.watch(
					cells.verify_absent_req.signal(),
					|VerifyAbsentReq.({ path, .. })| if (path.is_empty()) [] else [Files.open_file_at(path)],
					Engine.react(
						|_, res| match res {
							Err(NotFound) => [cells.save_result.update(|cur| "${cur}:absent")]
							_ => [cells.save_result.update(|cur| "${cur}:unexpected")]
						},
					),
				),
				labelled_text("boot-url", cells.boot_url.signal()),
				labelled_text("boot-files", cells.boot_files.signal()),
				labelled_text("warm-url", cells.warm_url.signal()),
				labelled_text("warm-files", cells.warm_files.signal()),
				labelled_text("placement", cells.placement.signal()),
				labelled_text("toast-result", cells.toast_result.signal()),
				labelled_text("toast-status", cells.toast_status.signal()),
				labelled_text("toast-event", cells.toast_event.signal()),
				labelled_text("print-result", cells.print_result.signal()),
				labelled_text("copy-html-result", cells.copy_html_result.signal()),
				labelled_text("copy-html-auto", cells.copy_html_auto.signal()),
				labelled_text("copy-html-ask", cells.copy_html_ask.signal()),
				labelled_text("watch-event", cells.watch_event.signal()),
				labelled_text(
					"folder-traverse",
					{
						e: cells.folder_entries.signal(),
						s: cells.folder_subdirs.signal(),
						w: cells.folder_walk.signal(),
					}.Signal.map(|{ e, s, w }| "${e};${s};${w}"),
				),
				labelled_text("save-result", cells.save_result.signal()),
				Engine.element(
					"prim-box",
					[
						Print.target("print-target"),
						Engine.attr("layout-w", "120"),
						Engine.attr("layout-h", "120"),
						Engine.attr("fill", "#CC2010FF"),
					],
					[],
				),
				Ui.hstack(
					{ spacing: 6 },
					[
						Ui.button(
							"Send Toast",
							{
								on_press: Engine.handle(|_| [cells.toast_seq.update(|n| n + 1), cells.toast_action.set(SendValid)]),
							},
						),
						Ui.button(
							"Send Invalid",
							{
								on_press: Engine.handle(|_| [cells.toast_seq.update(|n| n + 1), cells.toast_action.set(SendInvalid)]),
							},
						),
						Ui.button(
							"Check Status",
							{
								on_press: Engine.handle(|_| [cells.toast_seq.update(|n| n + 1), cells.toast_action.set(QueryStatus)]),
							},
						),
					],
				),
				Ui.hstack(
					{ spacing: 6 },
					[
						Ui.button(
							"Print Scene",
							{
								on_press: Engine.handle(|_| [cells.print_seq.update(|n| n + 1), cells.print_action.set(PrintScene)]),
							},
						),
						Ui.button(
							"Print Pages",
							{
								on_press: Engine.handle(|_| [cells.print_seq.update(|n| n + 1), cells.print_action.set(PrintPages)]),
							},
						),
						Ui.button(
							"Force Quit",
							{
								on_press: Engine.handle(|_| [cells.quit_mode.set(ForceQuit)]),
							},
						),
					],
				),
				Ui.hstack(
					{ spacing: 6 },
					[
						Ui.copy_html_button(
							"Copy Html",
							{
								html: Engine.const("<table><tr><td>Col1</td><td>Col2</td></tr></table>"),
								text: Engine.const("Col1\tCol2"),
								on_result: Engine.handle(|res| [cells.copy_html_result.set(Str.inspect(res))]),
							},
						),
						Ui.button(
							"Html No Gesture",
							{
								on_press: Engine.handle(|_| [cells.copy_html_ask_seq.update(|n| n + 1), cells.copy_html_ask_action.set(AskNoGesture)]),
							},
						),
						Ui.button(
							"Html Too Large",
							{
								on_press: Engine.handle(|_| [cells.copy_html_ask_seq.update(|n| n + 1), cells.copy_html_ask_action.set(AskTooLarge)]),
							},
						),
						Ui.folder_button(
							"Inspect Folder",
							{
								on_folder: Engine.handle(
									|sel| match sel {
										FolderChosen(folder) => [
											cells.folder_req.update(|prev| FolderTraverseReq.{ seq: prev.seq + 1, target: FolderTarget(folder) }),
										]
										FolderRefused(_) => [cells.folder_entries.set("refused")]
									},
								),
							},
						),
						Ui.save_file_button(
							"Save Export",
							{
								suggested_name: Engine.const("export.zip"),
								filters: [{ label: "Zip Archive", extensions: ["zip"] }],
								default_extension: Extension("zip"),
								on_save: Engine.handle(
									|sel| match sel {
										SaveTargetChosen(target) =>
											if target.path().ends_with("blocked.zip") {
												[
													cells.save_result.set("rejected:${target.name()}"),
													cells.verify_absent_req.update(|prev| VerifyAbsentReq.{ seq: prev.seq + 1, name: target.name(), path: target.path() }),
												]
											} else {
												[cells.save_write_req.update(|prev| SaveTargetWriteReq.{ seq: prev.seq + 1, target: SaveTarget(target) })]
											}
										SaveTargetCancelled => [cells.save_result.set("cancelled")]
										SaveTargetRefused(err) => [cells.save_result.set("refused:${Str.inspect(err)}")]
									},
								),
							},
						),
					],
				),
				Ui.tree_view(
					{
						label: Engine.const("Project Tree"),
						selected: cells.tree_selected.signal(),
						on_select: Engine.handle(|sel| [cells.tree_selected.set(sel)]),
						on_expand: Engine.handle(
							|{ key, expansion }| [
								cells.tree_expanded.update(
									|set| match expansion {
										Expanded => set.insert(key)
										Collapsed => set.remove(key)
									},
								),
							],
						),
						visible_rows: 2,
					},
					Ui.tree_nodes(
						Engine.const([
							{ key: "active", label: "Active Node", parent: Root, tone: Primary },
							{ key: "archived", label: "Archived Node", parent: Root, tone: Secondary },
						]),
						cells.tree_expanded.signal(),
					),
				),
			],
		),
	)
}
