import logic.VtGrid
import pf.Canvas
import pf.Signals as Engine exposing [Elem, HandlerOf, Signal]

Screen := [].{
	view : Signal(ctx, VtGrid), HandlerOf(ctx, Canvas.Size) -> Elem(ctx)
	view = |grid, on_size| {
		glyphs = grid.map(paint)
		cursor_x = grid.map(
			|screen| match screen.cursor() {
				Hidden => []
				At({ x, .. }) => [8.0 + x.to_f32() * 9.0]
			},
		)
		cursor_y = grid.map(
			|screen| match screen.cursor() {
				Hidden => 0.0
				At({ y, .. }) => 25.0 + y.to_f32() * 19.0
			},
		)
		Canvas.signals_view(
			{
				description: Described({ label: Engine.const("Terminal"), details: grid.map(|screen| Details(screen.copy())) }),
				test_id: "terminal",
				height: Fill,
				world: Engine.const(Canvas.world_rect(0.0, 0.0, 1.0, 1.0)),
				fit: Fill,
				on_size: Handle(on_size),
			},
			[
				{
					key: "paper",
					kind: Rects({ x: Engine.const([0.0]), y: Same(Engine.const(0.0)), w: Same(Engine.const(1.0)), h: Same(Engine.const(1.0)) }),
					fill: Same(Engine.const(Color(paper))),
				},
				{
					key: "backgrounds",
					kind: Rects({
						x: glyphs.map(|marks| marks.x),
						y: PerMark(glyphs.map(|marks| marks.y)),
						w: Same(Engine.const(9.0)),
						h: Same(Engine.const(19.0)),
					}),
					space: ScreenSpace,
					fill: PerMark(glyphs.map(|marks| marks.bg)),
				},
				{
					key: "glyphs",
					kind: Labels({
						x: glyphs.map(|marks| marks.x),
						y: glyphs.map(|marks| marks.y),
						text: glyphs.map(|marks| marks.labels),
						font_family: "Consolas",
						font_size: Same(Engine.const(14.0)),
						numerals: Tabular,
						anchor: TopLeft,
						padding: 0.0,
						collide: NoCollide,
					}),
					fill: PerMark(glyphs.map(|marks| marks.fg)),
					space: ScreenSpace,
				},
				{
					key: "caret",
					kind: Rects({ x: cursor_x, y: Same(cursor_y), w: Same(Engine.const(9.0)), h: Same(Engine.const(2.0)) }),
					fill: Same(Engine.const(Color(Canvas.rgb(129, 208, 255)))),
					space: ScreenSpace,
				},
			],
		)
	}
}

paper = Canvas.rgb(16, 21, 30)

foreground = Canvas.rgb(221, 230, 242)

palette = [
	Canvas.rgb(36, 39, 49),
	Canvas.rgb(244, 94, 102),
	Canvas.rgb(87, 201, 133),
	Canvas.rgb(238, 190, 74),
	Canvas.rgb(96, 158, 253),
	Canvas.rgb(201, 128, 218),
	Canvas.rgb(73, 195, 202),
	Canvas.rgb(212, 217, 226),
	Canvas.rgb(112, 126, 151),
	Canvas.rgb(255, 126, 134),
	Canvas.rgb(153, 235, 180),
	Canvas.rgb(255, 218, 134),
	Canvas.rgb(143, 194, 255),
	Canvas.rgb(234, 180, 255),
	Canvas.rgb(142, 238, 244),
	Canvas.rgb(255, 255, 255),
]

level : U8 -> U8
level = |value| if (value == 0) 0 else 55 + value * 40

color : VtGrid.Color, Canvas.Rgba -> Canvas.Rgba
color = |code, fallback| match code {
	Theme => fallback
	Rgb(r, g, b) => Canvas.rgb(r, g, b)
	Indexed(n) if n < 16 => palette.get(n.to_u64()) ?? fallback
	Indexed(n) if n >= 232 => {
		grey = 8 + (n - 232) * 10
		Canvas.rgb(grey, grey, grey)
	}
	Indexed(n) => {
		offset = n - 16
		Canvas.rgb(level(offset // 36), level((offset // 6) % 6), level(offset % 6))
	}
}

Marks : { x : List(F32), y : List(F32), labels : List(Str), fg : List(Canvas.MarkColor), bg : List(Canvas.MarkColor) }

paint : VtGrid -> Marks
paint = |grid| {
	var $x = []
	var $y = []
	var $labels = []
	var $fg = []
	var $bg = []
	var $top = 8.0.F32
	for line in grid.lines() {
		var $left = 8.0.F32
		for cell in line {
			ink = cell.ink
			code = match (ink.fg, ink.intensity) {
				(Indexed(n), Bold) if n < 8 => Indexed(n + 8)
				_ => ink.fg
			}
			fg = color(code, foreground)
			bg = color(ink.bg, paper)
			if cell.text != " " or bg != paper or ink.polarity == Inverse {
				$x = $x.append($left)
				$y = $y.append($top)
				$labels = $labels.append(cell.text)
				$fg = $fg.append(Color(if (ink.polarity == Inverse) bg else fg))
				$bg = $bg.append(Color(if (ink.polarity == Inverse) fg else bg))
			}
			$left = $left + 9.0
		}
		$top = $top + 19.0
	}
	{ x: $x, y: $y, labels: $labels, fg: $fg, bg: $bg }
}

## A skipped blank still moves the next glyph one cell to the right.
expect paint(VtGrid.new({ columns: 8, rows: 1 }).feed(" hi".to_utf8())).x == [17.0, 26.0]
