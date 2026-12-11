import Engine exposing [Elem, HandlerOf, Signal]
import Ui
import Canvas
import ChartCore
import FluentTokens
import Geometry

## Shared geometry, diagnostics and linked interaction for charts and diagrams.
Viz := [].{
	Point := { x : F32, y : F32 }.{
		is_eq : _
	}
	Rect := { x : F32, y : F32, w : F32, h : F32 }.{
		is_eq : _
	}
	TextProps := { x : F32, y : F32, text : Str, anchor : Canvas.LabelAnchor ?? Center, size : F32 ?? 12.0 }.{
		is_eq : _
	}
	Shape : [Box(Rect), Dot({ x : F32, y : F32, r : F32 }), Line(List(Point)), Polygon(List(Point)), Text(TextProps)]
	Mark := {
		shape : Shape,
		key : Str ?? "",
		label : Str ?? "",
		series : Str ?? "",
		part : Str ?? "",
		query : Str ?? "",
		token : Str ?? "@viz.1",
		stroke : F32 ?? 1.5,
		dash : List(F32) ?? [],
	}.{
		is_eq : _
	}
	Row := { key : Str, label : Str, cells : List(Str) }.{
		is_eq : _
	}
	Issue := { key : Str ?? "", code : Str, message : Str, severity : [Warning, Error] ?? Warning }.{
		is_eq : _
	}
	Plan := {
		width : F32,
		height : F32,
		title : Str,
		description : Str ?? "",
		revision : U64 ?? 0,
		marks : List(Mark),
		columns : List(Str) ?? [],
		rows : List(Row) ?? [],
		issues : List(Issue) ?? [],
	}.{
		is_eq : _
	}
	Pick : [Cleared, Entity(Str), Part({ key : Str, series : Str, part : Str }), Group({ key : Str, query : Str, revision : U64 })]
	Props(ctx) := {
		plan : Signal(ctx, Plan),
		height : Ui.SizeSpec ?? Fixed(360),
		width : Ui.Width ?? Fill,
		selection : [Local, Controlled({ value : Signal(ctx, Pick), on_change : HandlerOf(ctx, Pick) })] ?? Local,
		reference : Str ?? "",
		test_id : Str ?? "",
	}
}
