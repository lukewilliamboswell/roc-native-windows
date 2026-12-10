app [grants, main] { pf: platform "../../../platform/main.roc" }

import pf.Engine exposing [Elem]
import pf.Grants
import pf.Notifications
import pf.Print
import pf.SingleInstance
import pf.Tray
import pf.Ui

## Internal desktop integration test fixture exercising Window placement &
## minimize-to-tray, Tray icon & quit, Notifications, Print, and SingleInstance
## with Boot Section 16 launch URLs and launch files.
main : Engine.Program(_)
main = Engine.program_store(
	{
		url_schemes: ["rnw-test"],
		launch_files: AcceptLaunchFiles,
	},
	|boot| {
		boot_url_text = match Engine.boot_url(boot) {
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
	Grants.tray,
	Grants.notifications({ app_id: "Roc.DesktopFeatures" }),
	Grants.print,
	Grants.single_instance({ app_id: "Roc.DesktopFeatures" }),
])

ToastAction : [Idle, SendValid, SendInvalid, DismissDue, ClearAll, QueryStatus]

PrintAction : [Idle, PrintScene, PrintPages]

QuitMode : [StayOpen, SoftQuit, ForceQuit]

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
						SoftQuit => [Engine.command(Tray.quit({}))]
						ForceQuit => [Engine.command(Tray.force_quit({}))]
					},
					Engine.ignore({}),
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
				Engine.element(
					"prim-box",
					[
						Engine.test_id("print-target"),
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
			],
		),
	)
}
