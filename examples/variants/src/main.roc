app [grants, main] { pf: platform "../../../platform/main.roc" }

import Build
import VariantsStyle
import pf.Dashboard
import pf.Engine exposing [Elem]
import pf.Format
import pf.Grants
import pf.Ui

main : Engine.Program(_)
main = Engine.program_store(
	{ media: Dashboard.breakpoint_queries },
	|boot| store.with_initial(cells.breakpoint, Dashboard.initial_breakpoint(boot)),
	|boot| view(Dashboard.initial_breakpoint(boot)),
)

## Zero host grants: pure Roc compile-time variants, `Format`, and `Dashboard`
## responsive density & breakpoint showcase.
grants = Grants.none

initial_breakpoint_value : Dashboard.Breakpoint
initial_breakpoint_value = Expanded

store = Engine.store(
	VariantsStore,
	{
		locale_key: Engine.cell("en-US"),
		density_key: Engine.cell("standard"),
		breakpoint: Engine.cell(initial_breakpoint_value),
	}.Engine.Cells,
)

cells = store.cells()

design = VariantsStyle.{}

variant_badge : Build.Kind -> { label : Str, tone : Ui.SemanticTone }
variant_badge = |kind| match kind {
	Release => { label: "Release", tone: Positive }
	Development => { label: "Dev", tone: Warning }
}

locale_for : Str -> Format.LocaleInfo
locale_for = |key| match key {
	"de-DE" => Format.de_de
	"ja-JP" => Format.ja_jp
	"en-GB" => Format.en_gb
	_ => Format.en_us
}

density_for : Str -> Ui.Density
density_for = |key| match key {
	"compact" => Compact
	"comfortable" => Comfortable
	_ => Standard
}

density_label : Str -> Str
density_label = |key| match key {
	"compact" => "Compact"
	"comfortable" => "Comfortable"
	_ => "Standard"
}

breakpoint_label : Dashboard.Breakpoint -> Str
breakpoint_label = |bp| match bp {
	Compact => "Compact (< 640 DIP)"
	Medium => "Medium (640-1007 DIP)"
	Expanded => "Expanded (1008-1439 DIP)"
	Wide => "Wide (>= 1440 DIP)"
}

sample_epoch_ms : I64
sample_epoch_ms = 1796817600000

format_readouts : Str -> { requests : Str, budget : Str, bundle : Str, build_date : Str }
format_readouts = |locale_key| {
	locale = locale_for(locale_key)
	{
		requests: Format.number(128450.75, { locale, min_decimals: 2, max_decimals: 2 }),
		budget: Format.currency(48920.5, { locale, decimals: locale.currency_decimals }),
		bundle: Format.bytes(3428352, { locale, base: BinaryIec, decimals: 1 }),
		build_date: Format.date_iso(sample_epoch_ms, {}),
	}
}

## Everything in the top card comes from `Build.config`, fixed when the app
## was built. Below it, pure-Roc `Format` and `Dashboard` demonstrate zero-grant
## locale formatting, live density scaling, and responsive viewport breakpoints.
view : Dashboard.Breakpoint -> Elem(Engine.StoreRoot(_))
view = |initial_bp| {
	config = Build.config
	badge = variant_badge(config.kind)
	locale_key = cells.locale_key.signal()
	density_key = cells.density_key.signal()
	breakpoint = cells.breakpoint.signal()
	readouts = locale_key.map(format_readouts)

	Ui.window(
		{
			appearance: density_key.map(|d| { ..design.appearance, density: density_for(d) }),
			title: Engine.const(Ui.WindowTitle.Title("Variants: ${config.label}")),
			startup: { size: Size({ width: 780, height: 620 }) },
		},
		Ui.scroll_view(
			{ axis: Vertical, height: Fill, width: Fill },
			Ui.vstack(
				design.page,
				[
					Dashboard.watch_breakpoint({
						initial: initial_bp,
						on_change: |bp| [cells.breakpoint.set(bp)],
					}),
					Ui.hstack(
						design.header,
						[
							Ui.hstack(
								design.title_row,
								[
									Ui.text_with(Engine.const(config.label), design.title),
									Ui.badge(Engine.const(badge.label), { tone: Engine.const(badge.tone) }),
									Ui.badge(Engine.const("Grants.none"), { tone: Engine.const(Secondary) }),
								],
							),
							Ui.badge(breakpoint.map(breakpoint_label), { tone: Engine.const(Accent) }),
						],
					),
					Ui.panel(
						design.card,
						Ui.vstack(
							design.card_body,
							[
								Ui.text(Engine.const("Service: ${config.service}")),
								Ui.divider({}),
								Ui.text_with(
									Engine.const("Values in this window come from Build.config, chosen when the executable was built."),
									design.caption,
								),
							].concat(debug_panel(config)),
						),
					),
					Ui.panel(
						design.card,
						Ui.vstack(
							design.card_body,
							[
								Ui.hstack(
									design.row_between,
									[
										Ui.text_with(Engine.const("Pure-Roc Format & Responsive Density"), design.section),
										Ui.text_with(
											{ bp: breakpoint, d: density_key }.Engine.Signal.map(
												|s| "Breakpoint: ${breakpoint_label(s.bp)} · Density: ${density_label(s.d)}",
											),
											design.caption,
										),
									],
								),
								Ui.hstack(
									design.controls,
									[
										Ui.combo_box(
											{
												label: "Locale preset",
												selected: locale_key.map(|k| Selected(k)),
												on_select: Engine.handle(
													|sel| match sel {
														Selected(key) => [cells.locale_key.set(key)]
														NoSelection => []
													},
												),
											},
											Ui.options([
												Ui.Choice.{ key: "en-US", label: "English (US)" },
												Ui.Choice.{ key: "en-GB", label: "English (UK)" },
												Ui.Choice.{ key: "de-DE", label: "Deutsch (DE)" },
												Ui.Choice.{ key: "ja-JP", label: "Japanese (JP)" },
											]),
										),
										Ui.radio_group(
											{
												label: "Density",
												selected: density_key,
												on_select: Engine.handle(|k| [cells.density_key.set(k)]),
											},
											Ui.radios([
												Ui.Choice.{ key: "compact", label: "Compact" },
												Ui.Choice.{ key: "standard", label: "Standard" },
												Ui.Choice.{ key: "comfortable", label: "Comfortable" },
											]),
										),
									],
								),
								Dashboard.stat_strip({
									items: [
										{ key: "req", label: Engine.const("Requests"), value: readouts.map(|r| r.requests) },
										{ key: "bud", label: Engine.const("Monthly budget"), value: readouts.map(|r| r.budget) },
										{ key: "bin", label: Engine.const("Binary size"), value: readouts.map(|r| r.bundle) },
										{ key: "dt", label: Engine.const("Build date"), value: readouts.map(|r| r.build_date) },
									],
								}),
								Ui.text_with(
									readouts.map(|r| "Formatted: ${r.requests} · ${r.budget} · ${r.bundle} · ${r.build_date}"),
									design.mono,
								),
								Dashboard.density_scope(
									Compact,
									Ui.panel(
										design.scope_card,
										Ui.hstack(
											design.row_between,
											[
												Ui.text_with(Engine.const("Subtree Compact density scope"), design.section),
												Ui.badge(Engine.const("Zero host grants"), { tone: Engine.const(Positive) }),
											],
										),
									),
								),
							],
						),
					),
				],
			),
		),
	)
}

## Present in a build whose variant turns it on. When the value is off at
## compile time, the panel's text is left out of the EXE altogether.
debug_panel : Build.Config -> List(Elem(Engine.StoreRoot(_)))
debug_panel = |config|
	if config.debug_panel {
		account = if (config.test_account.is_empty()) "none" else config.test_account
		[
			Ui.divider({}),
			Ui.info_bar({
				severity: Engine.const(Warning),
				title: Engine.const("Development build active"),
				message: Engine.const("Diagnostic tools are compiled into this variant only and are excluded from release builds."),
			}),
			Ui.panel(
				design.debug_card,
				Ui.vstack(
					design.debug_body,
					[
						Ui.text_with(Engine.const("Debug panel"), design.section),
						Ui.text(Engine.const("Test account: ${account}")),
					],
				),
			),
		]
	} else {
		[]
	}

expect variant_badge(Release) == { label: "Release", tone: Positive }
expect variant_badge(Development) == { label: "Dev", tone: Warning }
expect format_readouts("en-US").requests == "128,450.75"
expect format_readouts("en-US").budget == "$48,920.50"
expect format_readouts("en-US").bundle == "3.3 MiB"
expect format_readouts("en-US").build_date == "2026-12-09"
expect format_readouts("de-DE").requests == "128.450,75"
expect format_readouts("de-DE").budget == "48.920,50 €"
expect format_readouts("de-DE").bundle == "3,3 MiB"
expect density_for("compact") == Compact
expect breakpoint_label(Compact) == "Compact (< 640 DIP)"
