# Proposal 04: Pure-Roc `Forms` Module & Enterprise Input Controls

- **Status:** Proposed (0.4.0 Feature Proposal Library)
- **Target Release:** `roc-native-windows` 0.4.0
- **Primary Modules:** `platform/Forms.roc` (exposed as `Forms` and `Win.Forms`), internal helpers `platform/Forms{Validation,Number,Choice,DateRange,Mask,History}.roc`, plus additive upgrades to `platform/Ui.roc`, `platform/FluentControls.roc`, `platform/FluentPickers.roc`, `platform/FluentOverlays.roc`, `platform/Primitive.roc`, `platform/System.roc`
- **Minimal Host Scope:** Surgical additions to `host/crates/host-scene` (`prim-text-edit` alignment/tabular/max-length/selection, focused wheel), `host/crates/host-a11y` (`SpinButton`, `Alert`, `required`, `active-descendant`, `controls`), and `host/src/win32/locale.rs` (`LocaleInfo`)
- **Design Benchmarks:** WinUI 3 (`NumberBox`, `AutoSuggestBox`, `CalendarDatePicker`, `CalendarView`, `Slider`), Fluent UI v9 (`Field`, `Combobox`, `TagPicker`, `SpinButton`), DevExpress & Syncfusion WinUI Editors (`SpinEdit`, `SfMaskedEdit`, `DateRangePicker`, `SfRangeSlider`), Windows Community Toolkit (`RangeSelector`, `TokenizingTextBox`), and idiomatic Roc Record Builders (`{ ... }.Check`)

---

## Executive Summary

`roc-native-windows` 0.3.0 delivers pure-Roc Fluent 2 controls rendered through `host-scene` and `host-a11y` onto a single DirectComposition surface with semantic `@token` resolution and zero child HWNDs. That foundation covers core controls (`text_field`, `combo_box`, `date_picker`, `time_picker`, `range_slider`, `search_box`), but real line-of-business (LOB) Windows desktop applications—accounting ledgers, ERP order entry, scheduling tools, CRM filters, inventory editors, and multi-step configuration wizards—hit seven recurring walls immediately.

This proposal specifies a **pure-Roc `Forms` module** and targeted upgrades to existing pickers, sliders, and text fields so enterprise forms work out of the box with **zero runtime eval, zero IEEE-754 money drift, full UI Automation accessibility, Fluent 2 visual parity (Light, Dark, and High Contrast), and idiomatic Roc Record Builder validation**. Over 90% of the design builds purely in Roc on top of `0.3.0`'s `Ui` + `Primitive` (or `Advanced`) seam; the remaining ~200 lines of pure-Rust `host-scene` / `host-a11y` additions are strictly scoped and isolated.

```mermaid
flowchart TD
    App["App Forms & Inspectors<br/>(ERP / Accounting / Scheduling / Settings)"]

    subgraph PureRoc["Pure-Roc Platform Layer (0.4.0)"]
        Forms["Forms (exposed as Forms & Win.Forms)<br/>FormField · Check · FieldState · NumberBox<br/>AutoSuggestBox · SearchableComboBox · TagPicker<br/>DateRangePicker · DateTimePicker · RangeSliderF64/I64<br/>MaskedTextField · Wizard/Stepper · UndoStack"]
        Ui["Ui & FluentControls / FluentPickers / FluentOverlays<br/>Calendar Zoom · Today/Clear · Blackout Dates · CivilTime Seconds<br/>TextField Adornments · Overlay Flyouts · Tooltips"]
        Engine["Engine (roc-signals 0.9.0)<br/>Signal · Cells · state · watch_latest · timer<br/>ref / Focus · scroll_into_view · guard_leave · on_document_key"]
        Format["System.LocaleInfo & Format<br/>Locale separators, currency, first weekday"]
        Prim["Primitive / Advanced<br/>prim-box · prim-text · prim-shape · prim-scroll · prim-text-edit"]
    end

    subgraph MinimalHost["Minimal Host Seam (~200 LOC Rust)"]
        Scene["host-scene (pure Rust)<br/>prim-text-edit: text-align, text-tabular, max-length, selection-range<br/>focused wheel event"]
        A11y["host-a11y (pure Rust)<br/>SpinButton · Alert · required · active-descendant · controls"]
        Win32["host/src/win32/locale.rs<br/>GetLocaleInfoEx numeric & calendar fields"]
    end

    App --> Forms
    Forms --> Ui
    Forms --> Engine
    Forms --> Format
    Forms --> Prim
    Ui --> Prim
    Prim --> Scene
    Prim --> A11y
    Format --> Win32
```

---

## 1. Motivation & Background Research

### 1.1 Seven Ways Real LOB Forms Fail Today

1. **Abusing `Ui.text_field` for currency, percentages, and fixed-point decimals:**
   Without a typed `NumberBox`, every app re-implements ad-hoc string parsing in `on_input` handlers, converts money to `F64` (introducing binary rounding drift such as `0.1 + 0.2 = 0.30000000000000004`), renders left-aligned proportional digits that jitter when values change, drops locale grouping/decimal separators (breaking European `1.234,50` vs. US/AU `1,234.50` users), lacks Up/Down/PageUp/PageDown/wheel stepping, and cannot accept quick arithmetic expressions (`1250 * 1.1`, `480 / 12`) that finance and operations staff expect from WinUI 3 `NumberBox` and Excel-like desktop tools.
2. **Lookup dropdowns collapsing past 25 items:**
   `Ui.combo_box` projects a flat non-searchable list of `{ key, label }` strings. In real LOB forms (selecting a customer from 4,000 accounts, a GL code with code + subtitle, or an airport/SKU), non-searchable combo boxes become unusable. Apps need instant local filtering, async `Worker`/HTTP debounced lookups with cancellation and loading skeletons, grouped/disabled items, secondary metadata, clearable selections, and free-text `AutoSuggestBox` behavior.
3. **No multi-select tag/token picker:**
   Selecting multiple recipients, assignees, cost centers, categories, or filter facets currently requires building bespoke checkbox dialogs or custom tag lists. Enterprise Windows apps expect a `TagPicker` / `TokenizingTextBox` pattern: inline dismissible chips inside the input chrome, `Backspace` to select/remove the last chip, delimiter splitting on paste (`alice@co.com; bob@co.com`), and keyboard-accessible chip removal.
4. **No `DateRangePicker` and 600-click date navigation:**
   - Reporting, invoicing, and audit screens filter by date ranges (`Last 30 Days`, `Month to Date`, `Quarter to Date`, `Year to Date`, or custom start/end) with hover range preview and linked constraints.
   - Meanwhile, `platform/FluentPickers.roc` currently expands its calendar inline (shifting page layout downward), steps only one month at a time (reaching a 1975 birth date takes 600 clicks!), has no `Today` or `Clear` buttons, cannot black out weekends/holidays, lacks `CivilTime` seconds precision, and offers no unified `DateTimePicker`.
5. **No horizontal dense form layouts or 4-tone field chrome:**
   `Ui.text_field`, `Ui.combo_box`, and `Ui.date_picker` hardcode top-stacked labels and a binary `Ui.Feedback : [Clear, Invalid(Str)]`. Enterprise master-detail inspectors and data-entry screens require compact label-left alignment (`Left(140)`), required `*` indicators, contextual help tooltips, persistent helper descriptions, and 4-tone semantic feedback (`Info`, `Warning`, `Invalid`, `Success`) wired cleanly to `a11y-labelled-by` and `a11y-described-by`.
6. **Fragmented validation, focus recovery, dirty guards, and undo/redo:**
   Validating a 15-field form with `Try` short-circuits on the first error, forcing users into frustrating submit-fix-submit loops. Apps hand-roll touched/dirty booleans per field, forget to move focus to the first invalid field on submit, lose unsaved work on accidental window close, build ad-hoc multi-step wizards, and omit `Ctrl+Z` / `Ctrl+Y` undo/redo across form fields.
7. **`Ui.range_slider` constrained to live `I32` updates:**
   `Ui.range_slider` (`platform/Ui.roc:946`) only supports `I32`, fires `on_change` on every pointer-move pixel (catastrophic when wired to a 50,000-row table filter or worker query), has no thumb value tooltips, no tick marks, and no paired `NumberBox` min/max inputs for exact entry.

### 1.2 Competitive Benchmark Matrix

| Capability | WinUI 3 | Fluent UI v9 | DevExpress / Syncfusion WinUI | `roc-native-windows` 0.4.0 `Forms` |
|---|---|---|---|---|
| Field wrapper (`Label`, `*`, help, hint, 4-tone feedback, label-left) | Manual per control | `Field` (4 states, horizontal/vertical) | `DataLayoutItem` | `Forms.field` (`Top \| Left(U32) \| AccessibleOnly`, 4 tones + `Ui.tooltip`) |
| Applicative multi-error validation | `INotifyDataErrorInfo` (mutable) | External (RHF/Zod) | `IDataErrorInfo` | Pure `Forms.Check(a)` **Roc Record Builder** (`{ ... }.Check`) |
| Typed numeric editor + arithmetic | `NumberBox` (`Double`, `AcceptsExpression`) | `SpinButton` | `SfNumberBox` / `SpinEdit` (decimal) | `Forms.number_box` (`Int(I64)` / `Decimal(I128)` / `Float`, safe pure parser) |
| Searchable lookup & async suggestions | `AutoSuggestBox` + Editable `ComboBox` | `Combobox` + `OptionGroup` | `SfComboBox` / `LookUpEdit` | `Forms.auto_suggest_box` + `Forms.searchable_combo_box` (local + `Engine.watch_latest` async) |
| Multi-select tokenizing chips | WCT `TokenizingTextBox` | `TagPicker` | `SfComboBox` token mode | `Forms.tag_picker` (inline chips, Backspace-remove, delimiter paste) |
| Date range + calendar zoom + blackout | `CalendarView` (zoom + blackout, no presets) | `DatePicker` (single) | `DateRangePicker` (dual-month + presets) | `Forms.date_range_picker` + `FluentPickers` zoom/Today/Clear/blackout/seconds/`DateTimePicker` |
| Range slider (`F64`/`I64`, commit, tooltips, ticks) | Single `Slider` + WCT `RangeSelector` | `Slider` (single) | `SfRangeSlider` (ticks, tooltips, commit) | `Forms.range_slider_{i64,f64}` (`on_change_committed`, tooltips, ticks, paired `NumberBox`) |
| Masked input + adornments | `TextBox` + WCT `TextBoxExtensions` | `Input` (`contentBefore`/`After`) | `SfMaskedEdit` / `TextEdit` | `Forms.text_field` adornments + `Forms.masked_text_field` (caret-preserving) |
| Multi-step wizard & form undo/redo | Manual | Manual | `WizardControl` | `Forms.wizard` (per-step `Check` gating) + `Forms.UndoStack(s)` (`Ctrl+Z`/`Ctrl+Y`) |

---

## 2. Module Architecture & Direct Platform Refinements

### 2.1 Exposed Modules

1. **New exposed module `platform/Forms.roc`:**
   - Added to `exposes` in `platform/main.roc`:
     `exposes [Clipboard, Cmd, Engine, Features, Files, Forms, Layout, System, Tcp, Ui, Win, Wire, Worker]`
   - Aliased inside `platform/Win.roc` as `Forms : Forms` so apps can write either `import pf.Forms` or `Win.Forms.*`.
   - Internals split across cohesive platform-private modules to keep compile times fast and `expect` suites focused:
     - `platform/FormsValidation.roc` — `Check(a)`, `FieldError`, `FieldState`, `ValidationTrigger`, built-in validators, `focus_first_invalid`, `dirty_guard`
     - `platform/FormsNumber.roc` — `NumericValue`, `NumberKind`, `NumberFormat`, `LocaleNumberSpec`, decimal/currency/percent parser & formatter, safe arithmetic expression AST & evaluator, `number_box`
     - `platform/FormsChoice.roc` — `LookupOption`, local fuzzy/substring scoring, async debounced resource wiring, `auto_suggest_box`, `searchable_combo_box`, `tag_picker`
     - `platform/FormsDateRange.roc` — `DateRange`, `DateRangePreset`, preset calculators, dual/single-month range calendar, `date_range_picker`, `date_time_picker`
     - `platform/FormsMask.roc` — `MaskSlot`, `MaskPattern`, `compile_mask`, pure edit/paste/caret delta engine, `masked_text_field`
     - `platform/FormsHistory.roc` — `UndoStack(s)`, coalescing, `saved_revision`, `wizard`/`stepper`
2. **Direct, clean upgrades to existing modules (pre-1.0 — no duplicate shadow types):**
   - `platform/Ui.roc`: Upgrade `Ui.Feedback` directly to `[Clear, Info(Str), Warning(Str), Invalid(Str), Success(Str)]` (one unified `Feedback` type across `Ui` and `Forms`, updating existing `match` sites in the same commit); upgrade `Ui.range_slider` directly to full-precision domains (`I64` / `F64`) with `on_change_committed`, ticks, thumb tooltips, and paired inputs rather than maintaining a legacy `I32`-only `Ui.range_slider` beside a duplicate `Forms.range_slider`.
   - `platform/FluentPickers.roc`: Upgrade `CivilTime` directly with `second : U8 ?? 0` and clean ISO formatting (`"HH:MM"` when `second == 0`, `"HH:MM:SS"` when `second > 0`, or explicit precision formatters); upgrade `DatePickerProps` with `show_today`, `show_clear`, `first_day_of_week`, `is_date_disabled`, and `feedback`.
   - `platform/FluentControls.roc`: Upgrade `hosted_text_field` and `hosted_range_slider` directly in place and update examples/tests in the same commit.

### 2.2 Zero-Waste Static Primitive Discipline

Every visual control in `Forms` follows the self-hosted `@token` pattern established in `platform/FluentControls.roc` and `host/src/scene/tokens.rs`:

- Use `Primitive.static_box`, `Primitive.static_text`, `Primitive.static_shape`, `Primitive.static_scroll`, and `Primitive.static_text_edit` with `@field.*`, `@control.*`, `@subtle.*`, `@accent.*`, `@text.*`, `@stroke.*`, `@menu.*`, `@tooltip.*` semantic tokens—**zero per-control `roc-system-facts` subscriptions** and zero Roc turns on hover/press/theme change.
- Use `fresh_map` (fold into pre-sized `List.with_capacity`) whenever constructing lists of `Elem(ctx)` or step descriptors to avoid Roc in-place list-reuse size mismatches (mirroring `platform/Ui.roc:2565`).
- All error types are closed or structured tag unions; display strings are formatted only at the presentation boundary (matching `docs/contributing.adoc`).

---

## 3. `FormField` — Unified Enterprise Field Wrapper & 4-Tone Feedback

### 3.1 Types & API

```roc
## Four semantic validation tones plus the neutral cleared state.
Feedback : [Clear, Info(Str), Warning(Str), Invalid(Str), Success(Str)]

## Convert existing `Ui.Feedback` into `Forms.Feedback` losslessly.
from_ui_feedback : Ui.Feedback -> Feedback
from_ui_feedback = |fb| match fb {
	Clear => Clear
	Invalid(msg) => Invalid(msg)
}

## Project `Forms.Feedback` down to `Ui.Feedback` for controls that only paint invalid state.
to_ui_feedback : Feedback -> Ui.Feedback
to_ui_feedback = |fb| match fb {
	Invalid(msg) => Invalid(msg)
	_ => Clear
}

## Where a field's label renders relative to its input control.
LabelPlacement : [Top, Left(U32), AccessibleOnly]

## Horizontal alignment of the label text inside a `Left(width)` column.
LabelAlign : [Start, End]

## Vertical density preset for enterprise forms.
FormDensity : [Standard, Compact]

FormFieldProps(ctx) := {
	## Stable unique identifier used to wire `a11y-id` cross-references
	## (`<id>-label`, `<id>-desc`, `<id>-feedback`) and spec locators.
	id : Str,
	label : Signal(ctx, Str),
	placement : LabelPlacement ?? Top,
	label_align : LabelAlign ?? Start,
	## Collapse `Left(width)` to `Top` when container width drops below this DIP breakpoint (0 = never).
	stack_below : U32 ?? 420,
	required : Bool ?? Bool.False,
	## Optional contextual help tooltip shown on an inline info glyph beside the label.
	help_tooltip : Signal(ctx, Str) ?? Engine.const(""),
	## Persistent secondary hint shown below the control (suppressed or placed below feedback per spec).
	description : Signal(ctx, Str) ?? Engine.const(""),
	feedback : Signal(ctx, Feedback) ?? Engine.const(Clear),
	density : FormDensity ?? Standard,
	enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
}

## Wrap any input control in consistent Fluent 2 label, required marker,
## help tooltip, description, and 4-tone validation feedback chrome.
field : FormFieldProps(ctx), Elem(ctx) -> Elem(ctx)
```

### 3.2 Fluent 2 Geometry & Token Matrix

| Part | `Standard` Density | `Compact` Density | Tokens / Typography |
|---|---|---|---|
| `Top` label gap below | 8 DIP (`TextBoxTopHeaderMargin`) | 4 DIP | `text_style: "body"`, `@text.primary` (disabled `@text.disabled`) |
| `Left(w)` column gap | 12 DIP | 8 DIP | Label box `w: Px(w)`, vertically aligned to first 32 DIP control row (`pad.top = 6`) |
| Required `*` glyph | `" *"` appended after label | `" *"` | `@text.critical`, `a11y-hidden="true"` (control itself sets `a11y-required="true"`) |
| Help icon trigger | 18 × 18 DIP hit area, `U+E946` 12 DIP, 4 DIP right of label | 16 × 16 DIP | `@text.secondary` → hover `@text.primary`; wrapped in `FluentOverlays.hosted_tooltip` (`placement: Top`, `show_delay_ms: 400`) |
| Control border override on feedback | 2 DIP bottom underline when focused; 1 DIP border at rest | Same | `Invalid`: `@text.critical`; `Warning`: `@text.warning`; `Success`: `@text.success`; `Info`/`Clear`: default `@field.*` |
| Feedback row (below control) | 4 DIP top margin, 4 DIP glyph-to-text gap | 2 DIP top margin | `text_style: "caption"` (12/16 DIP) + 12 DIP Segoe Fluent glyph |
| Description text | 4 DIP top margin | 2 DIP top margin | `text_style: "caption"`, `@text.secondary`, `wrap: Wrap` |

#### Four-Tone Feedback Mapping

| Tone | Glyph (Segoe Fluent Icons) | Foreground Token | `a11y-role` | `a11y-live` | Sets `a11y-invalid` on Control? |
|---|---|---|---|---|---|
| `Clear` | *(hidden)* | — | — | `Off` | `false` |
| `Info(msg)` | `U+E946` (`Info`) | `@text.secondary` | `Status` | `Polite` | `false` |
| `Warning(msg)` | `U+E7BA` (`Warning`) | `@text.warning` | `Status` | `Polite` | `false` |
| `Invalid(msg)` | `U+E783` (`ErrorBadge`) | `@text.critical` | `Alert` | `Assertive` | `true` |
| `Success(msg)` | `U+E73E` (`CheckMark`) | `@text.success` | `Status` | `Polite` | `false` |

### 3.3 `FormField` Accessibility Wiring & Suppressing Duplicate Labels

When an inner control (`Forms.number_box`, `Forms.text_field`, `Forms.searchable_combo_box`, `Forms.date_range_picker`, etc.) is placed inside `Forms.field`, apps pass `label_visibility: AccessibleOnly` (or use the `Forms.field_control` convention where `Forms.field` renders the visual label and assigns `a11y-id="${id}-label"`). The control sets:
- `a11y-labelled-by="${id}-label"`
- `a11y-described-by="${id}-feedback ${id}-desc"` (resolved by `host-a11y/src/tree.rs:793` `resolve_id_refs`, which already splits whitespace/comma-separated IDs and skips unmounted IDs cleanly!).
- `a11y-required="true"` when `required: Bool.True`.
- `a11y-invalid="true"` when `feedback` is `Invalid(_)`.

### 3.4 Layout Helpers (`Forms.section` & `Forms.form_grid`)

To eliminate boilerplate in dense multi-column forms:

```roc
FormSectionProps(ctx) := {
	title : Signal(ctx, Str),
	description : Signal(ctx, Str) ?? Engine.const(""),
	density : FormDensity ?? Standard,
	divider : Bool ?? Bool.True,
}

## A titled group of fields with `a11y-role="region"` and `a11y-labelled-by`.
section : FormSectionProps(ctx), List(Elem(ctx)) -> Elem(ctx)

## Two-column (or auto-fill) aligned form grid with consistent gaps.
form_grid : { columns : Ui.GridColumns ?? FixedColumns(2), density : FormDensity ?? Standard }, List(Elem(ctx)) -> Elem(ctx)
```

---

## 4. Validation Pipeline — Idiomatic Roc Record Builders & Lifecycle

### 4.1 Applicative `Check(a)` Record Builder

Roc's Record Builder syntax (`{ a: ..., b: ... }.Check`) desugars to nested `Check.map2` calls. Unlike `Try` (`?`), which short-circuits at the first failure, `Check.map2` **accumulates errors from every field in one pass**, returning either `Valid(typed_domain_record)` or `Invalid(all_errors)`.

```roc
## Structured validation failure attached to a field key and optional focus reference.
FieldError := {
	field : Str,
	reference : Str,
	code : ValidationCode,
	message : Str,
}.{
	is_eq : _
}

## Closed tag union of standard validation failure causes (apps extend via `Custom(Str)`).
ValidationCode : [
	Required,
	TooShort({ min : U64 }),
	TooLong({ max : U64 }),
	BelowMin(Str),
	AboveMax(Str),
	InvalidFormat,
	OutOfSet,
	DateDisabled,
	RangeInverted,
	CrossField(Str),
	Custom(Str),
]

## Applicative validation result compatible with Roc Record Builders (`{ ... }.Forms.Check`).
Check(a) := [Valid(a), Invalid(List(FieldError))].{

	## Construct a passing check holding `value`.
	ok : a -> Check(a)
	ok = |value| Valid(value)

	## Construct a failing check with one structured field error.
	fail : FieldError -> Check(a)
	fail = |err| Invalid([err])

	## Transform a valid value while preserving accumulated errors.
	map : Check(a), (a -> b) -> Check(b)
	map = |check, f| match check {
		Valid(a) => Valid(f(a))
		Invalid(errs) => Invalid(errs)
	}

	## Applicative combine called by Roc Record Builders (`{ ... }.Check`).
	## Accumulates errors from BOTH operands instead of short-circuiting.
	map2 : Check(a), Check(b), (a, b -> c) -> Check(c)
	map2 = |left, right, combine| match (left, right) {
		(Valid(a), Valid(b)) => Valid(combine(a, b))
		(Invalid(es), Valid(_)) => Invalid(es)
		(Valid(_), Invalid(es)) => Invalid(es)
		(Invalid(es1), Invalid(es2)) => Invalid(es1.concat(es2))
	}

	## Dependent validation (runs only after field-level checks pass, e.g. cross-field rules).
	and_then : Check(a), (a -> Check(b)) -> Check(b)
	and_then = |check, next| match check {
		Valid(a) => next(a)
		Invalid(errs) => Invalid(errs)
	}

	## Extract all errors (empty list when `Valid`).
	errors : Check(a) -> List(FieldError)
	errors = |check| match check {
		Valid(_) => []
		Invalid(errs) => errs
	}

	## Extract the first error for a given `field` key as `Forms.Feedback`.
	field_feedback : Check(a), Str -> Feedback
	field_feedback = |check, field_key|
		match check.errors().find_first(|e| e.field == field_key) {
			Ok(err) => Invalid(err.message)
			Err(_) => Clear
		}

	## Convert to standard `Try` at the domain/command boundary.
	to_try : Check(a) -> Try(a, List(FieldError))
	to_try = |check| match check {
		Valid(a) => Ok(a)
		Invalid(errs) => Err(errs)
	}
}
```

#### Idiomatic Usage Example (Invoice Form)

```roc
validate_invoice : InvoiceDraft -> Forms.Check(InvoiceCommand)
validate_invoice = |draft| {
	base = {
		customer: Forms.required_selection("customer", "inv-customer", "Select a customer", draft.customer),
		reference: Forms.trimmed_non_empty("reference", "inv-ref", "Reference is required", draft.reference)
			.and_then(|s| Forms.max_len("reference", "inv-ref", 40, s)),
		amount: Forms.required_decimal("amount", "inv-amount", "Enter an amount", draft.amount)
			.and_then(|d| Forms.min_decimal("amount", "inv-amount", positive_one_cent, "Amount must be positive", d)),
		issue_date: Forms.required_date("issue_date", "inv-issue", "Issue date is required", draft.issue_date),
		due_date: Forms.required_date("due_date", "inv-due", "Due date is required", draft.due_date),
		tags: Forms.max_items("tags", "inv-tags", 5, "Choose at most 5 cost centers", draft.tags),
	}.Forms.Check

	base.and_then(|inv|
		if FluentPickers.compare_dates(inv.due_date, inv.issue_date) == Lt {
			Forms.Check.fail(Forms.FieldError.{
				field: "due_date",
				reference: "inv-due",
				code: RangeInverted,
				message: "Due date cannot be earlier than issue date",
			})
		} else {
			Forms.Check.ok(inv)
		},
	)
}
```

#### Built-in Validator Combinators

| Combinator | Signature Summary | Purpose |
|---|---|---|
| `trimmed_non_empty` | `field, ref, msg, Str -> Check(Str)` | Trims whitespace and rejects empty strings |
| `min_len` / `max_len` | `field, ref, U64, Str -> Check(Str)` | Unicode scalar length bounds |
| `required_selection` | `field, ref, msg, Selection(k) -> Check(k)` | Unwraps `Selected(k)` |
| `required_number` / `required_decimal` | `field, ref, msg, NumberSelection -> Check(...)` | Unwraps `Number(...)` |
| `in_range_i64` / `in_range_dec` / `in_range_f64` | `field, ref, min, max, val -> Check(val)` | Inclusive numeric bounds |
| `required_date` / `required_date_range` | `field, ref, msg, ... -> Check(...)` | Unwraps `Date` / `Range` |
| `date_on_or_after` / `date_on_or_before` | `field, ref, bound, msg, CivilDate -> Check(CivilDate)` | Cross-date bounds |
| `matches_mask` | `field, ref, MaskPattern, msg, Str -> Check(Str)` | Verifies complete masked input |
| `email_basic` | `field, ref, msg, Str -> Check(Str)` | Practical single-`@` non-whitespace email check |
| `optional` | `(a -> Check(b)), [None, Some(a)] -> Check([None, Some(b)])` | Validates only when present |
| `all_checks` | `List(Check({})) -> Check({})` | Runs multiple independent rules on one value and collects every failure |

### 4.2 Field Lifecycle (`FieldState`) & Validate-on-Blur / Submit

To avoid showing red errors before the user finishes typing the first character, every form tracks per-field interaction state cleanly in pure Roc:

```roc
## Per-field interaction lifecycle.
FieldState : [Pristine, Touched, Dirty]

## When a field's validation feedback becomes visible.
ValidationMode : [
	## Show errors after the field loses focus OR after the user attempts submit;
	## once visible, re-validate live on every edit so errors clear immediately.
	OnBlurThenLive,
	## Show errors only after a submit attempt (then live until resolved).
	OnSubmitThenLive,
	## Show errors as soon as the field becomes Dirty.
	OnDirty,
	## Show errors immediately, even while Pristine.
	Immediate,
]

## Form-level tracking bag stored in an `Engine.cell` or `Engine.state`.
FormMeta := {
	fields : Dict(Str, FieldState),
	submit_attempts : U64,
	submitted : Bool,
	last_focus_seq : U64,
	focus_target : Str,
}.{
	empty : {} -> FormMeta
	mark_dirty : FormMeta, Str -> FormMeta
	mark_touched : FormMeta, Str -> FormMeta
	record_submit_failure : FormMeta, List(FieldError), List(Str) -> FormMeta
	reset : FormMeta -> FormMeta
	state_of : FormMeta, Str -> FieldState
	is_dirty : FormMeta -> Bool
}
```

```mermaid
stateDiagram-v2
    [*] --> Pristine
    Pristine --> Dirty : on_input / on_change
    Pristine --> Touched : on_blur (no edit)
    Dirty --> Touched : on_blur (first validation visible)
    Touched --> Touched : on_input (live re-validation)
    Dirty --> Dirty : on_input
    note right of Touched
      In OnBlurThenLive (default):
      - Pristine: errors hidden
      - Dirty (before submit): errors hidden
      - Touched OR submitted: errors shown live
    end note
```

`Forms.visible_feedback(meta, mode, check, field_key)` is a pure function returning `Feedback`, making every validation visibility rule directly testable with Roc `expect`s.

### 4.3 Focus-First-Invalid-Field via `Engine.ref`

When `Submit` runs and `validate(draft)` returns `Invalid(errs)`:
1. `meta.record_submit_failure(errs, field_order)` picks the first error in visual `field_order` (falling back to `errs.get(0)`) whose `reference` is non-empty, stores it in `meta.focus_target`, and increments `meta.last_focus_seq` (so clicking Submit twice in a row on the same invalid field still re-focuses it!).
2. A zero-visual effect helper mounts alongside the form:

```roc
## Issue Focus + ScrollIntoView whenever `submit_focus` advances to a new sequence number.
focus_first_invalid : Signal(ctx, { seq : U64, reference : Str }) -> Elem(ctx)
focus_first_invalid = |target| Engine.watch_changes(
	target,
	|{ seq, reference }|
		if seq == 0 or reference.is_empty() {
			[]
		} else {
			[
				Engine.command(Engine.scroll_into_view(reference, { block: Nearest, inline: Nearest, behavior: Smooth })),
				Engine.command(Focus(reference)),
			]
		},
	Engine.ignore({}),
)
```

This leverages `Engine.ref` (`platform/Engine.roc:1333`), `Focus(...)` (`platform/FluentPickers.roc:1117`), `Engine.scroll_into_view` (`platform/Engine.roc:1326`), and the host's `DirtyGuard` stale-focus protection (`host/src/window/turn_executor.rs:125`).

### 4.4 Unsaved-Changes Protection (`Engine.guard_leave` & Close Dialog)

`Forms` integrates directly with `Engine.guard_leave` (`platform/Engine.roc:1119`):

```roc
## Keep the platform leave guard active while `is_dirty` is True.
dirty_guard : Signal(ctx, Bool) -> Elem(ctx)
dirty_guard = |is_dirty| Engine.guard_leave(is_dirty)
```

For top-level Windows apps using `Ui.window({ close: Handle(on_close_request) })`, `Forms` provides a reusable confirmation helper `Forms.unsaved_changes_dialog`:

```roc
UnsavedChangesDialogProps(ctx) := {
	open : Signal(ctx, Bool),
	title : Signal(ctx, Str) ?? Engine.const("Unsaved changes"),
	message : Signal(ctx, Str) ?? Engine.const("You have unsaved changes. Save before closing?"),
	on_save : [NoSave, Handle(HandlerOf(ctx, Engine.Click))] ?? NoSave,
	on_discard : HandlerOf(ctx, Engine.Click),
	on_cancel : HandlerOf(ctx, {}),
}

unsaved_changes_dialog : UnsavedChangesDialogProps(ctx) -> Elem(ctx)
```

When a user clicks the window close button (`WM_CLOSE` → `close-request` in `host/src/window/mod.rs:931`) while `is_dirty` is `True`, the app opens `unsaved_changes_dialog` (`Ui.dialog` framed with `Footer`); if clean, it closes cleanly. Combining `Forms.dirty_guard(is_dirty)` with `Forms.UndoStack.is_dirty` means undoing back to the saved snapshot automatically disarms the guard!

---

## 5. `NumberBox` — Enterprise Typed Numeric Input

### 5.1 Numeric Domain (Zero IEEE-754 Money Drift)

```roc
## Exact fixed-point decimal stored as `unscaled * 10^(-scale)` with `scale` in `0..=18`.
Decimal := { unscaled : I128, scale : U8 }.{
	from_i64 : I64, U8 -> Decimal
	from_parts : { unscaled : I128, scale : U8 } -> Try(Decimal, [ScaleOutOfRange])
	rescale : Decimal, U8, RoundingMode -> Try(Decimal, [Overflow, ScaleOutOfRange])
	add : Decimal, Decimal -> Try(Decimal, [Overflow])
	sub : Decimal, Decimal -> Try(Decimal, [Overflow])
	mul : Decimal, Decimal, RoundingMode -> Try(Decimal, [Overflow])
	div : Decimal, Decimal, U8, RoundingMode -> Try(Decimal, [DivisionByZero, Overflow, ScaleOutOfRange])
	compare : Decimal, Decimal -> [Lt, Eq, Gt]
	to_canonical_str : Decimal -> Str
	is_eq : Decimal, Decimal -> Bool
}

RoundingMode : [HalfEven, HalfUp, Truncate]

## Static numeric mode of a NumberBox.
NumberKind : [
	Int,
	Decimal({ scale : U8, rounding : RoundingMode ?? HalfEven }),
	Float({ max_fraction_digits : U8 ?? 6 }),
]

## Typed numeric payload carried by signals and handlers.
NumberValue : [IntVal(I64), DecVal(Decimal), FloatVal(F64)]

## Optional numeric selection (empty field = `NoNumber`).
NumberSelection : [NoNumber, Number(NumberValue)]
```

*Why `I128` for `Decimal`?* `I128` holds 38 decimal digits (±1.7×10³⁸), covering every financial, scientific, and ERP currency/quantity amount (including 6-decimal unit prices × 12-digit quantities) without overflow or IEEE-754 representation artifacts. `IntVal(I64)` handles whole counts/IDs/years, and `FloatVal(F64)` handles engineering/scientific measurements (rejecting `NaN` and `±Inf`).

### 5.2 Locale-Aware Formatting & Parsing

```roc
## Locale rules populated from `System.LocaleInfo` (or deterministic `en_us` default in pure tests).
LocaleNumberSpec := {
	decimal_sep : Str ?? ".",
	group_sep : Str ?? ",",
	## Grouping widths from right to left; `[3]` for Western 1,234,567; `[3, 2]` for en-IN 12,34,567.
	group_sizes : List(U8) ?? [3],
	minus_sign : Str ?? "-",
	currency_symbol : Str ?? "$",
	## Windows LOCALE_ICURRENCY (0="$1", 1="1$", 2="$ 1", 3="1 $").
	currency_pos_pattern : U8 ?? 0,
	## Windows LOCALE_INEGCURR (0="($1)", 1="-$1", 2="$-1", ..., 8="-1 $").
	currency_neg_pattern : U8 ?? 1,
	percent_symbol : Str ?? "%",
}

CurrencyDisplay := {
	symbol : [LocaleCurrency, CustomSymbol(Str)] ?? LocaleCurrency,
	accounting_negatives : Bool ?? Bool.False,
}

PercentBasis : [
	## Stored value `15.5` displays as `15.5%`.
	WholePercent,
	## Stored value `0.155` displays as `15.5%`; typing `15.5` stores `0.155`.
	UnitFraction,
]

NumberFormat : [
	Plain,
	Grouped,
	Currency(CurrencyDisplay),
	Percent(PercentBasis),
	Unit({ prefix : Str ?? "", suffix : Str ?? "", grouped : Bool ?? Bool.True }),
]
```

**Display vs. Focus Editing Rules (matching WinUI 3 `NumberBox` & DevExpress `SpinEdit`):**
- **Unfocused:** Displays the fully formatted locale string (`$1,234.50`, `($45.00)`, `12.5%`, `42.0 kg`) right-aligned (`text-align="end"`) with OpenType tabular numerals (`text-tabular="true"`).
- **Focused:** Preserves user typing freely. On initial focus-in, selects all text if configured (`select_on_focus : Bool ?? Bool.True`) so rapid numeric data-entry (`Tab` → type `250` → `Tab` → type `19.95`) requires zero backspacing.
- **Commit (Enter or Blur):** Strips currency/unit/percent affixes and locale grouping separators (accepting ASCII space, NBSP `U+00A0`, and narrow NBSP `U+202F` as grouping whitespace for `fr-FR`/`fi-FI`), recognizes accounting parentheses `(123.45)` → `-123.45`, evaluates arithmetic expressions if `accepts_expression: Bool.True`, rescales/clamps to `[min, max]`, and commits `Number(...)` (or `NoNumber` if empty and nullable).
- **Invalid Draft:** Keeps the user's draft text visible (never silently wiping typed text!), emits `Err(NumberParseError)` / invalid feedback, and reverts on `Escape`.

### 5.3 Safe Pure-Roc Arithmetic Expression Evaluator (`accepts_expression`)

When `accepts_expression: Bool.True` (mirroring WinUI 3 `NumberBox.AcceptsExpression`), the pure-Roc parser in `platform/FormsNumber.roc` evaluates arithmetic expressions safely with **zero dynamic eval, bounded stack depth (32), and bounded token count (128)**:

```ebnf
expr   := term ( ('+' | '-') term )*
term   := unary ( ('*' | '/' | '%') unary )*
unary  := ('+' | '-') unary | primary
primary := NUMBER | '(' expr ')'
```

- Uses exact `Decimal` arithmetic when `kind` is `Decimal` (converting intermediates at `max(scale, 6)` and rounding once at the final commit to `scale`), checked `I128` arithmetic for `Int`, and finite `F64` arithmetic for `Float`.
- Examples: `"100 * 1.15"` → `115.00`; `"(1200 + 350) / 2"` → `775.00`; `"100 - 15%"` is explicitly rejected (no ambiguous `%` shorthand; `%` is modulo or stripped trailing percent only in `Percent` format) so behavior is 100% predictable.
- Errors are typed: `NumberParseError : [Empty, SyntaxError, DivisionByZero, Overflow, ExpressionTooComplex, NonFinite, BelowMin, AboveMax]`.

### 5.4 Steppers, Keyboard & Wheel UX

```roc
SpinButtonPlacement : [Compact, Inline, Hidden]

ClampPolicy : [Clamp, RejectOutOfRange, Wrap]

NumberBoxProps(ctx) := {
	label : Signal(ctx, Str),
	label_visibility : Ui.LabelVisibility ?? Visible,
	kind : NumberKind ?? Int,
	format : NumberFormat ?? Grouped,
	locale : Signal(ctx, LocaleNumberSpec) ?? Engine.const(LocaleNumberSpec.en_us),
	min : Signal(ctx, NumberSelection) ?? Engine.const(NoNumber),
	max : Signal(ctx, NumberSelection) ?? Engine.const(NoNumber),
	small_change : NumberValue ?? IntVal(1),
	large_change : NumberValue ?? IntVal(10),
	clamp_policy : ClampPolicy ?? Clamp,
	spin_buttons : SpinButtonPlacement ?? Inline,
	accepts_expression : Bool ?? Bool.False,
	allow_empty : Bool ?? Bool.True,
	select_on_focus : Bool ?? Bool.True,
	step_on_wheel : Bool ?? Bool.True,
	placeholder : Str ?? "",
	enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	read_only : Bool ?? Bool.False,
	feedback : Signal(ctx, Feedback) ?? Engine.const(Clear),
	width : Ui.SizeSpec ?? Fill,
	reference : Str ?? "",
	a11y_labelled_by : Str ?? "",
	a11y_described_by : Str ?? "",
	on_change : HandlerOf(ctx, NumberSelection),
	on_blur : [NoHandler, Handle(HandlerOf(ctx, {}))] ?? NoHandler,
}
```

- **`Inline` geometry (WinUI 3 `NumberBox`):** Inside the 32 DIP control box, two 32 × 28 DIP subtle icon buttons (`ChevronUp` `U+E70E` / `ChevronDown` `U+E70D` at 10 DIP) sit flush on the right edge (inset 2 DIP, radius 4, not tab stops, `a11y-hidden="true"` because the SpinButton exposes UIA `Increment`/`Decrement`).
- **`Compact` geometry (WinUI 3 `NumberBox`):** When focused, a floating 36 × 64 DIP vertical flyout (`FluentOverlays.hosted_flyout`, `placement: RightStart`) appears beside the right edge with stacked Up/Down buttons, preserving full input width in narrow columns.
- **Hold-to-repeat:** Pointer down on Up/Down steps immediately once, starts a 400 ms `Engine.timer(400)`, then steps every 60 ms via `Engine.interval(60)` until pointer up/cancel.
- **Keyboard & Wheel:** `ArrowUp`/`ArrowDown` step by `small_change`; `PageUp`/`PageDown` (and `Shift+ArrowUp`/`Shift+ArrowDown`) step by `large_change`; `Enter` commits; `Escape` reverts draft; mouse wheel steps by `±small_change` **only while focused** (never hijacking page scroll on accidental hover, matching WinUI 3 `NumberBox`).

---

## 6. `AutoSuggestBox`, Searchable `ComboBox` & `TagPicker`

### 6.1 Shared Lookup Architecture & Rich Options

All three controls share one composable foundation in `platform/FormsChoice.roc`:
- **Input chrome:** `Primitive.static_text_edit` inside a `@field.*` `prim-box` (32 DIP min height, radius 4; bottom corners square to 0 when popup opens below, top corners square when flipped above—per `docs/design/fluent/search-box.md` §1).
- **Popup surface:** `FluentOverlays.hosted_flyout` (`overlay-kind="flyout"`, `overlay-placement="bottom-start"`, `max_h: 374` DIP) with **focus remaining in the text input** (`ShowMode=Transient` semantics—caret stays live while Up/Down moves `active_index` in local state!).
- **Virtualized option list:** Uses a windowed viewport (36 DIP single-line row pitch, 52 DIP two-line subtitle row pitch) rendering at most `visible_rows + 4` overscan rows inside `Primitive.static_scroll` so 10,000+ local options filter and scroll at < 1 ms per turn.

```roc
## One selectable item for AutoSuggestBox, SearchableComboBox, and TagPicker.
LookupOption(k) := {
	key : k,
	label : Str,
	subtitle : Str ?? "",
	group : Str ?? "",
	icon : Ui.CommandIcon ?? NoIcon,
	enabled : Bool ?? Bool.True,
	## Extra searchable text not shown in the label (e.g. SKU, ticker, airport code).
	keywords : List(Str) ?? [],
}

## Local filtering strategy for in-memory option lists.
LocalFilter(k) : [
	Contains,
	StartsWith,
	## Subsequence fuzzy score ranking prefix > word-boundary > substring > subsequence.
	Fuzzy,
	Custom((Str, LookupOption(k) -> Bool)),
]

## Local synchronous options or async Worker/HTTP debounced lookup.
SuggestionSource(ctx, k) : [
	Local({
		options : Signal(ctx, List(LookupOption(k))),
		filter : LocalFilter(k) ?? Fuzzy,
		max_results : U64 ?? 100,
	}),
	Async({
		debounce_ms : U32 ?? 150,
		min_chars : U32 ?? 1,
		fetch : Str -> Engine.Ask(List(LookupOption(k)), Str),
		empty_prompt : Str ?? "Type to search...",
	}),
]
```

#### Async Debounce & Cancellation Flow (Zero Race Conditions)

```mermaid
sequenceDiagram
    participant User
    participant Input as prim-text-edit
    participant State as Local Engine.state
    participant Debounce as Engine.watch_latest (timer)
    participant Fetch as Engine.watch_latest (Worker/HTTP Ask)
    participant Flyout as Hosted Flyout Popup

    User->>Input: Types "ac"
    Input->>State: query = "ac", pending = True
    State->>Debounce: issues Engine.timer(150)
    User->>Input: Types "m" (80 ms later) -> "acm"
    Input->>State: query = "acm"
    Note over Debounce: watch_latest auto-cancels timer("ac")!
    State->>Debounce: issues Engine.timer(150)
    Debounce-->>State: 150 ms elapsed -> committed_query = "acm"
    State->>Fetch: issues fetch("acm") (HTTP or Worker Ask)
    Flyout-->>User: Renders 3 shimmer skeleton rows
    Fetch-->>State: Ok([Acme Corp, Acme Labs])
    Flyout-->>User: Renders results + Polite live announcement ("2 suggestions available")
```

Because `Engine.watch_latest` (`platform/Engine.roc:986`) automatically cancels superseded timers, HTTP requests, and Worker jobs on every change of `query`, late responses for `"ac"` can **never** overwrite `"acm"`—no manual request serials required.

### 6.2 `Forms.auto_suggest_box`

Matches `docs/design/fluent/search-box.md` 1:1:

```roc
QuerySubmission(k) : [
	SubmittedText(Str),
	ChosenOption(LookupOption(k)),
]

AutoSuggestBoxProps(ctx, k) := {
	label : Signal(ctx, Str),
	label_visibility : Ui.LabelVisibility ?? Visible,
	value : Signal(ctx, Str),
	source : SuggestionSource(ctx, k),
	placeholder : Str ?? "Search...",
	query_icon : [NoQueryIcon, QueryGlyph(Ui.Glyph)] ?? QueryGlyph(Search),
	update_text_on_select : Bool ?? Bool.True,
	clearable : Bool ?? Bool.True,
	no_results_text : Str ?? "No results found",
	enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	feedback : Signal(ctx, Feedback) ?? Engine.const(Clear),
	width : Ui.SizeSpec ?? Fill,
	reference : Str ?? "",
	on_input : HandlerOf(ctx, Str),
	on_suggestion_chosen : [NoHandler, Handle(HandlerOf(ctx, LookupOption(k)))] ?? NoHandler,
	on_submit : HandlerOf(ctx, QuerySubmission(k)),
}
```

- **Keyboard:** `ArrowDown` moves highlight from none → 0 → … → N-1 → back to none (restoring user's typed draft); `ArrowUp` wraps from none → N-1; `Enter` emits `ChosenOption(item)` if highlighted else `SubmittedText(query)` and closes popup; `Escape` closes popup and restores typed draft (or clears text when popup already closed, per `search-box.md` §3); `Tab` closes popup without committing highlight and moves focus.
- **Visual details:** Group headers render as non-focusable `caption` `@text.secondary` sticky bands with a top hairline `@stroke.divider`; disabled options render in `@text.disabled` and are skipped by Up/Down navigation; matched substring spans render in `body-strong`.

### 6.3 `Forms.searchable_combo_box`

Replaces linear-scan `Ui.combo_box` whenever option lists exceed ~20 items or carry rich metadata:

```roc
ComboSelection(k) : [NoSelection, Selected(k)]

SearchableComboBoxProps(ctx, k) := {
	label : Signal(ctx, Str),
	label_visibility : Ui.LabelVisibility ?? Visible,
	selected : Signal(ctx, ComboSelection(k)),
	## Resolved display label for the currently selected key when using Async sources
	## (where the selected option may not be in the current search page).
	selected_label : Signal(ctx, Str) ?? Engine.const(""),
	source : SuggestionSource(ctx, k),
	placeholder : Str ?? "Select...",
	clearable : Bool ?? Bool.True,
	open_on_focus : Bool ?? Bool.False,
	no_results_text : Str ?? "No matching options",
	enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	feedback : Signal(ctx, Feedback) ?? Engine.const(Clear),
	width : Ui.SizeSpec ?? Fill,
	reference : Str ?? "",
	on_select : HandlerOf(ctx, ComboSelection(k)),
	on_blur : [NoHandler, Handle(HandlerOf(ctx, {}))] ?? NoHandler,
}
```

- **Closed / Rest state:** Shows selected option's optional leading icon + label, clear button (`U+E894`, when `clearable` and selected), and trailing chevron button (`U+E70D`, 30 × 24 DIP hover overlay per `combo-box.md` §1).
- **Filtering state:** Typing opens the popup immediately below the field and filters options. `Enter` or clicking an option commits `Selected(opt.key)` and closes the popup. `Escape` or blurring without choosing reverts the input text back to the previously committed selection's label.
- **Keyboard:** `Alt+Down` or `F4` opens/closes the popup; `ArrowDown` when closed opens the popup and highlights the current selection; `Home`/`End` and `PageUp`/`PageDown` navigate options when popup is open.

### 6.4 `Forms.tag_picker` (`TokenizingTextBox` UX)

Multi-select searchable picker rendering dismissible Fluent pills inside the input border:

```roc
TagItem(k) := {
	key : k,
	label : Str,
	icon : Ui.CommandIcon ?? NoIcon,
	tone : Ui.SemanticTone ?? Secondary,
	removable : Bool ?? Bool.True,
}

BackspaceTagMode : [
	## First Backspace highlights the last chip; second Backspace removes it (WCT TokenizingTextBox default).
	SelectThenDelete,
	## Single Backspace removes the last chip immediately.
	ImmediateDelete,
]

TagPickerProps(ctx, k) := {
	label : Signal(ctx, Str),
	label_visibility : Ui.LabelVisibility ?? Visible,
	selected : Signal(ctx, List(TagItem(k))),
	source : SuggestionSource(ctx, k),
	placeholder : Str ?? "Add tags...",
	## Delimiters that tokenize typed input or pasted text (e.g. [",", ";", "\n"]).
	delimiters : List(Str) ?? [",", ";"],
	## Optional freeform parser when users may create tags not present in `source`.
	freeform : [Restricted, AllowFreeform(Str -> Try(TagItem(k), Str))] ?? Restricted,
	max_tags : [Unlimited, Max(U32)] ?? Unlimited,
	backspace_mode : BackspaceTagMode ?? SelectThenDelete,
	## Collapse overflow chips to "+N more" when unfocused in dense table/header filters.
	collapse_unfocused : Bool ?? Bool.False,
	enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	feedback : Signal(ctx, Feedback) ?? Engine.const(Clear),
	width : Ui.SizeSpec ?? Fill,
	reference : Str ?? "",
	on_change : HandlerOf(ctx, List(TagItem(k))),
	on_blur : [NoHandler, Handle(HandlerOf(ctx, {}))] ?? NoHandler,
}
```

#### TagPicker Anatomy & Keyboard/Paste Rules

```
┌──────────────────────────────────────────────────────────┐
│ [ Finance  × ] [ Q4 Audit  × ] [ urgent|            ] ⌄ │  min-h 32, wrap=true
└──────────────────────────────────────────────────────────┘
  ╭──────────────────────────────────────────────────────╮
  │ ▌ Urgent Priority   High-severity escalations        │  36–52 DIP option rows
  │   Urgent Billing    AP/AR hold queue                 │
  ╰──────────────────────────────────────────────────────╯
```

- **Chip anatomy:** 24 DIP tall pill (`radius: 4`, fill `@badge.neutral.fill` or semantic tone, 1 DIP `@stroke.control.default` border, highlighted chip gets 2 DIP `@accent.default` outline), 6 DIP left padding, `caption` text (`@text.primary`), trailing 16 × 16 DIP dismiss button (`U+E711` at 8 DIP, hover `@subtle.secondary`).
- **Backspace at caret 0:** Requires knowing whether the text input is empty (always available in pure Roc from `draft.is_empty()`!) or caret is at index 0 (enhanced by `selection-range` in §11). In `SelectThenDelete`, first Backspace sets `focused_chip = Selected(last_index)`; second Backspace (or `Delete`) removes it and announces `"Removed <label>"` via a polite live region.
- **ArrowLeft / ArrowRight chip traversal:** From empty input (or caret 0), `ArrowLeft` moves `focused_chip` backward through chips; `ArrowRight` past the last chip returns focus to the text edit.
- **Paste delimiter splitting:** `Forms.split_tokens(raw, delimiters)` splits on any delimiter plus `\r\n`/`\n`, trims each token, matches against `Local` options (case-insensitive key or label) or runs `freeform`, deduplicates against existing keys, enforces `max_tags`, and reports rejected tokens as transient `Warning("Skipped 2 unknown tags")` feedback.

---

## 7. `DateRangePicker` & `FluentPickers` Upgrades

### 7.1 Upgrades to `FluentPickers` (and `Ui.date_picker` / `Ui.time_picker`)

All upgrades extend `platform/FluentPickers.roc` cleanly without breaking existing `Ui.date_picker` / `Ui.time_picker` call sites.

#### 1. Month / Year / Decade Quick-Jump Views (`CalendarZoom`)

Eliminates the 600-click scroll to reach distant years (matching `docs/design/fluent/date-picker.md` §1 & §3):

```roc
CalendarZoom : [
	## 7×6 day grid for one month (`view.year`, `view.month`).
	DayGrid,
	## 4×3 grid of all 12 months (`Jan`..`Dec`) for `view.year`.
	MonthGrid,
	## 4×3 grid of 12 years covering the decade (`decade_start..=decade_start + 11`).
	YearGrid,
]
```

- **Header button:** The `"December 2026"` header becomes an interactive subtle button (`a11y-role="button"`, `a11y-name="December 2026, switch to month view"`).
  - Clicking in `DayGrid` zooms to `MonthGrid` (header becomes `"2026"`).
  - Clicking in `MonthGrid` zooms to `YearGrid` (header becomes `"2020 – 2029"`).
  - In `YearGrid`, the header button is disabled (top zoom level).
- **Selecting a cell:** Choosing `"1975"` in `YearGrid` sets `view.year = 1975` and zooms to `MonthGrid`; choosing `"Jul"` sets `view.month = 7` and zooms to `DayGrid`.
- **Keyboard:** `Ctrl+ArrowUp` zooms out (`DayGrid -> MonthGrid -> YearGrid`); `Ctrl+ArrowDown` zooms in; `ArrowLeft`/`Right`/`Up`/`Down` move in the 4×3 grid; `PageUp`/`PageDown` step by 1 month / 1 year / 10 years (clamped to `DateBounds`); `Escape` steps back to `DayGrid` (or closes flyout if already in `DayGrid`).

#### 2. `Today` & `Clear` Footer Action Bar

Added to `hosted_calendar_view` below a 1 DIP `@stroke.divider` hairline (36 DIP height, `Row`, `justify: Between`, `pad: 6, 8`):
- **`Today` button** (Subtle, shown when `show_today: Bool.True` and `today` is `Date(t)`): disabled if `t` is outside `DateBounds` or rejected by `is_date_disabled`. Clicking jumps `view` to `month_of(t)`, commits `Date(t)`, and closes the flyout.
- **`Clear` button** (Subtle, shown when `show_clear: Bool.True`): disabled when current selection is already `NoDate`. Clicking commits `NoDate` and closes the flyout.

#### 3. Blackout / Disabled-Date Predicate & Locale First Day of Week

```roc
## Added with defaults to `FluentPickers.DatePickerProps` and `Ui.DatePickerProps`:
is_date_disabled : CivilDate -> Bool ?? |_| Bool.False,
first_day_of_week : Weekday ?? Sunday,
show_today : Bool ?? Bool.True,
show_clear : Bool ?? Bool.True,
```

- `DateError` gains `DateDisabled` (typed rejection when a user types a blacked-out ISO date).
- Blackout cells render per `date-picker.md` §2: 1 DIP diagonal/horizontal strike-through in `@control.strong.default` (`1.25 * font_size` = 17.5 DIP wide `prim-shape` line), `@text.disabled` foreground, remain keyboard-focusable in the grid (`a11y-disabled="true"`, `a11y-description="Unavailable"`), and ignore click / Enter / Space.
- `grid_cell_with_start : MonthView, Weekday, U64 -> DayCell` shifts the 7-column weekday header and leading-day offset so `Monday`-first locales (AU, UK, EU, ISO-8601) render `Mo Tu We Th Fr Sa Su` cleanly.

#### 4. Overlay Flyout Lift (Zero Layout Shift)

`hosted_date_picker_view` and `hosted_time_picker_view` replace inline `Engine.when(open, ...)` expansion with `FluentOverlays.hosted_flyout({ open, on_dismiss, label, placement: BottomStart }, ...)` so opening a calendar inside a scrollable form or modal dialog floats cleanly above sibling controls and auto-flips above the field near the bottom edge of the window.

#### 5. `CivilTime` Optional Seconds Precision

```roc
## Direct upgrade with defaulted `second : U8 ?? 0`.
CivilTime := { hour : U8, minute : U8, second : U8 ?? 0 }.{
	from_parts : { hour : U8, minute : U8, second : U8 ?? 0 } -> Try(CivilTime, [HourOutOfRange, MinuteOutOfRange, SecondOutOfRange])
	parts : CivilTime -> { hour : U8, minute : U8, second : U8 }
	to_iso : CivilTime -> Str           # "HH:MM" when second == 0, else "HH:MM:SS"
	to_iso_with : CivilTime, TimePrecision -> Str
	is_eq : CivilTime, CivilTime -> Bool
}

TimePrecision : [Minutes, Seconds]
```

- Notice `FluentPickers.TimeError` (`platform/FluentPickers.roc:101`) *already* includes `SecondOutOfRange`!
- `TimePickerProps` gains `precision : TimePrecision ?? Minutes` and `second_increment : U8 ?? 1`.
- When `precision == Seconds`: editable text accepts `HH:MM:SS` (and `HH:MM`, defaulting seconds to `00`), and the looping flyout adds a `SecondColumn` (`00..59` stepped by `second_increment`) between `MinuteColumn` and `PeriodColumn`.

#### 6. `Forms.date_time_picker` (`CivilDateTime`)

```roc
CivilDateTime := { date : FluentPickers.CivilDate, time : FluentPickers.CivilTime }.{
	to_iso : CivilDateTime -> Str          # "YYYY-MM-DD HH:MM" or "YYYY-MM-DD HH:MM:SS"
	is_eq : CivilDateTime, CivilDateTime -> Bool
}

DateTimeSelection : [NoDateTime, DateTime(CivilDateTime)]
```

Renders a single 32 DIP editable field (`placeholder: "YYYY-MM-DD HH:MM"`) with a calendar+clock toggle opening a unified two-pane flyout: left pane = full zoomable `CalendarView` (300 DIP), vertical `@stroke.divider`, right pane = looping time columns (180 DIP), bottom footer = `Now` / `Clear` / `Apply` (committing both date and time atomically in one `on_change` event).

### 7.2 `Forms.date_range_picker`

```roc
## Inclusive Gregorian date range guaranteed to satisfy `start <= end`.
DateRange := { start : FluentPickers.CivilDate, end : FluentPickers.CivilDate }.{
	from_bounds : FluentPickers.CivilDate, FluentPickers.CivilDate -> DateRange
	## Normalizes reversed endpoints so `start <= end` always holds.
	from_bounds = |a, b|
		if FluentPickers.compare_dates(a, b) == Gt {
			DateRange.{ start: b, end: a }
		} else {
			DateRange.{ start: a, end: b }
		}

	days : DateRange -> U64
	days = |r| (FluentPickers.date_to_days(r.end) - FluentPickers.date_to_days(r.start) + 1).to_u64_wrap()

	contains : DateRange, FluentPickers.CivilDate -> Bool
	is_eq : DateRange, DateRange -> Bool
}

DateRangeSelection : [NoRange, Range(DateRange)]

DateRangePreset : [
	Today,
	Yesterday,
	Last7Days,
	Last30Days,
	MonthToDate,
	PreviousMonth,
	QuarterToDate,
	YearToDate,
	Custom({ key : Str, label : Str, resolve : FluentPickers.CivilDate -> DateRange }),
]

DateRangeCalendarLayout : [DualMonth, SingleMonth, AutoResponsive]

DateRangePickerProps(ctx) := {
	label : Signal(ctx, Str),
	label_visibility : Ui.LabelVisibility ?? Visible,
	value : Signal(ctx, DateRangeSelection),
	today : Signal(ctx, FluentPickers.CivilDate),
	min : Signal(ctx, FluentPickers.DateLimit) ?? Engine.const(NoLimit),
	max : Signal(ctx, FluentPickers.DateLimit) ?? Engine.const(NoLimit),
	min_span_days : U32 ?? 1,
	max_span_days : [NoMaxSpan, MaxDays(U32)] ?? NoMaxSpan,
	is_date_disabled : FluentPickers.CivilDate -> Bool ?? |_| Bool.False,
	first_day_of_week : FluentPickers.Weekday ?? Sunday,
	presets : List(DateRangePreset) ?? [Today, Last7Days, Last30Days, MonthToDate, QuarterToDate, YearToDate],
	calendar_layout : DateRangeCalendarLayout ?? AutoResponsive,
	show_clear : Bool ?? Bool.True,
	placeholder : Str ?? "YYYY-MM-DD – YYYY-MM-DD",
	enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	feedback : Signal(ctx, Feedback) ?? Engine.const(Clear),
	width : Ui.SizeSpec ?? Fill,
	reference : Str ?? "",
	on_change : HandlerOf(ctx, DateRangeSelection),
}
```

#### Exact Pure-Roc Preset Definitions (Given `today : CivilDate`)

| Preset | Start Date | End Date | Notes |
|---|---|---|---|
| `Today` | `today` | `today` | 1-day span |
| `Yesterday` | `add_days(today, -1)` | `add_days(today, -1)` | 1-day span |
| `Last7Days` | `add_days(today, -6)` | `today` | 7 inclusive days |
| `Last30Days` | `add_days(today, -29)` | `today` | 30 inclusive days |
| `MonthToDate` | `{ year: today.year, month: today.month, day: 1 }` | `today` | Calendar month start |
| `PreviousMonth` | First day of `step_month(month_of(today), -1)` | Last day of previous month | Full prior month |
| `QuarterToDate` | `{ year: today.year, month: ((today.month - 1) // 3) * 3 + 1, day: 1 }` | `today` | Jan 1 / Apr 1 / Jul 1 / Oct 1 |
| `YearToDate` | `{ year: today.year, month: 1, day: 1 }` | `today` | Jan 1 through `today` |

*(Every preset output is intersected/clamped against `min`/`max`; a preset that produces an empty intersection or violates `min_span_days`/`max_span_days` disables itself in the preset rail.)*

#### Dual-Month Range Flyout & Hover Preview State Machine

```
┌──────────────────┬───────────────────────────┬───────────────────────────┐
│ Presets          │  ‹  November 2026         │         December 2026  ›  │
│ ──────────────── │  Mo Tu We Th Fr Sa Su     │  Mo Tu We Th Fr Sa Su     │
│  Today           │                     1     │      1  2  3  4  5  6     │
│  Last 7 days     │   2  3  4  5  6  7  8     │   7  8 [9]░░░░░░░░░░░     │
│ ▌Last 30 days    │   9 10 11 12 13 14 15     │  ░░░░░░░░░░░░░░[18] 20    │
│  Month to date   │  16 17 18 19 20 21 22     │  21 22 23 24 25 26 27     │
│  Quarter to date │  23 24 25 26 27 28 29     │  28 29 30 31              │
│  Year to date    │  30                       │                           │
├──────────────────┴───────────────────────────┴───────────────────────────┤
│  Selected: 2026-12-09 – 2026-12-18 (10 days)          [ Clear ] [ Apply ]│
└──────────────────────────────────────────────────────────────────────────┘
```

- **Local selection state:** `RangeDraft : [Idle, PickingEnd({ anchor : CivilDate, hover : DateSelection })]`.
  - First click on any enabled day `d` enters `PickingEnd({ anchor: d, hover: Date(d) })`.
  - Pointer hover over day `h` (or keyboard cursor movement) updates `hover = Date(h)`. The preview band computes `DateRange.from_bounds(anchor, h)`: endpoints render as solid `@accent.default` circles (`@text.on-accent`), and intermediate days render a continuous horizontal band (`@accent.default` at 14% alpha, or `highlight` border in High Contrast).
  - Second click on day `e` (if `span` satisfies `[min_span_days, max_span_days]` and contains no blocked endpoints) commits `Range(DateRange.from_bounds(anchor, e))` and returns to `Idle`.
  - Clicking any preset highlights the preset item and commits immediately (or previews until `Apply` if `commit_mode: ApplyButton`).
  - Both start and end dates are also editable via the top `YYYY-MM-DD – YYYY-MM-DD` input field (accepting `..`, ` - `, ` to `, or `–` as range separators).

---

## 8. `RangeSlider` & `Slider` Upgrades

### 8.1 Typed `I64` & `F64` Sliders with `on_change_committed`

Upgrade `Ui.range_slider` directly (and re-export via `Forms` as needed) to full-precision integer and floating-point domains — replacing the legacy `I32`-only signature rather than keeping two separate range sliders:

```roc
RangeI64 := { low : I64, high : I64 }.{ is_eq : _ }
RangeF64 := { low : F64, high : F64 }.{ is_eq : _ }

TickPlacement : [NoTicks, TopLeft, BottomRight, Outside, Inline]

PairedInputsMode : [
	NoInputs,
	PairedInputs({
		position : [InlineEnds, Below] ?? InlineEnds,
		format : NumberFormat ?? Plain,
		input_width : U32 ?? 96,
	}),
]

RangeSliderF64Props(ctx) := {
	label : Signal(ctx, Str) ?? Engine.const(""),
	range : { min : F64, max : F64 } ?? { min: 0.0, max: 100.0 },
	step : F64 ?? 1.0,
	## Decimal places for step quantization (prevents 0.30000000000000004 drift).
	precision : U8 ?? 2,
	large_step : [AutoTenPercent, LargeStep(F64)] ?? AutoTenPercent,
	bins : Signal(ctx, List(U32)) ?? Engine.const([]),
	ticks : TickPlacement ?? NoTicks,
	tick_frequency : F64 ?? 0.0,
	show_value_tooltip : Bool ?? Bool.True,
	format_value : F64 -> Str ?? |v| format_fixed_f64(v, 2),
	inputs : PairedInputsMode ?? NoInputs,
	enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	reference : Str ?? "",
	## Fires continuously during pointer drag and keyboard stepping for smooth UI.
	on_change : HandlerOf(ctx, RangeF64),
	## Fires ONCE on pointer release, keyboard step commit, or paired NumberBox commit.
	## Wire expensive 50k-row queries / Worker jobs here!
	on_change_committed : [Ignore, Handle(HandlerOf(ctx, RangeF64))] ?? Ignore,
}

range_slider_f64 : Signal(ctx, RangeF64), RangeSliderF64Props(ctx) -> Elem(ctx)
range_slider_i64 : Signal(ctx, RangeI64), RangeSliderI64Props(ctx) -> Elem(ctx)
slider_f64 : Signal(ctx, F64), SliderF64Props(ctx) -> Elem(ctx)
slider_i64 : Signal(ctx, I64), SliderI64Props(ctx) -> Elem(ctx)
```

### 8.2 Key Behavioral Upgrades (Aligned with `docs/design/fluent/range-slider.md`)

1. **Drag-End Commit (`on_change_committed`) & Escape Cancel:**
   - Local state stores `{ dragging : [NotDragging, DragLow, DragHigh], drag_start_value : Range, key_tooltip_open : Bool }`.
   - On pointer down: snapshots `drag_start_value`.
   - On pointer move: fires `on_change` only.
   - On pointer up: fires `on_change_committed` **once** (only if value differs from `drag_start_value`).
   - On `Escape` while dragging: restores `drag_start_value` via `on_change` and suppresses `on_change_committed` (`range-slider.md` §3).
2. **Live Thumb Value Tooltips:**
   - Rendered above the active thumb (20 DIP above for pointer drag, 12 DIP above for keyboard, auto-hidden 1000 ms after last arrow key-up via `Engine.watch_latest` + `Engine.timer(1000)`).
   - Uses exact Fluent 2 tooltip tokens (`@tooltip.fill`, `@tooltip.border`, `@tooltip.text`, radius 4, padding `8,3,8,5`, 30 DIP height).
3. **Zero-DOM Tick Marks (`prim-shape`):**
   - Instead of spawning 100 `prim-box` nodes for ticks, `build_tick_path(min, max, tick_frequency)` generates a single SVG path string (`M x0 0 V 4 M x1 0 V 4 ...`, capped at 200 ticks) drawn by one `Primitive.static_shape` element in `@control.strong.default` (1 physical pixel stroke width, 4 DIP tall, 4 DIP from the rail for `TopLeft`/`BottomRight`/`Outside`, or 4 DIP inside the rail in `@field.focused.fill` for `Inline`).
4. **Paired `NumberBox` Inputs:**
   - `InlineEnds` places `[ Low NumberBox ]  ◉━━━━━━━◉  [ High NumberBox ]` in a single horizontal `Row` (`gap: 12`, `align: Center`); `Below` places them under the slider (`justify: Between`).
   - Low `NumberBox` automatically receives `max = value.high`; High `NumberBox` automatically receives `min = value.low`. Committing either fires both `on_change` and `on_change_committed`.

---

## 9. `TextField` Adornments & `MaskedTextField`

### 9.1 `Forms.text_field` Adornments, Password Reveal & Character Counter

```roc
TextAdornment(ctx) : [
	NoAdornment,
	TextAffix(Str),
	GlyphAffix(Ui.Glyph),
	ActionButton({
		glyph : Ui.Glyph,
		label : Str,
		on_press : HandlerOf(ctx, Engine.Click),
	}),
	Custom(Elem(ctx)),
]

PasswordRevealMode : [Never, ToggleReveal, HoldToReveal]

EnhancedTextFieldProps(ctx) := {
	label : Signal(ctx, Str),
	label_visibility : Ui.LabelVisibility ?? Visible,
	placeholder : Str ?? "",
	input_mode : [PlainText, Password] ?? PlainText,
	password_reveal : PasswordRevealMode ?? ToggleReveal,
	leading : TextAdornment(ctx) ?? NoAdornment,
	trailing : TextAdornment(ctx) ?? NoAdornment,
	clearable : Bool ?? Bool.False,
	max_length : [Unlimited, MaxChars(U32)] ?? Unlimited,
	show_counter : Bool ?? Bool.False,
	text_align : Primitive.TextAlign ?? Start,
	numerals : [Proportional, Tabular] ?? Proportional,
	enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	read_only : Bool ?? Bool.False,
	feedback : Signal(ctx, Feedback) ?? Engine.const(Clear),
	width : Ui.SizeSpec ?? Fill,
	reference : Str ?? "",
	a11y_labelled_by : Str ?? "",
	a11y_described_by : Str ?? "",
	on_input : HandlerOf(ctx, Str),
	on_blur : [NoHandler, Handle(HandlerOf(ctx, {}))] ?? NoHandler,
	on_commit : [NoHandler, Handle(HandlerOf(ctx, Str))] ?? NoHandler,
}
```

- **Anatomy:** Leading adornment (`pad.left = 8`, `@text.secondary`, `shrink: 0`), flexible `Primitive.static_text_edit` (`grow: 1`), optional clear button (`U+E894`, visible when focused & non-empty & not read-only), optional password reveal eye button (`Eye` `U+E890` / `EyeOff` `U+ED1A`), optional trailing adornment. All sit inside one 32 DIP `@field.*` border box so the 2 DIP bottom focus underline spans the full adorned field seamlessly.
- **Password Reveal:** Toggles local `revealed : Bool`, switching `prim-text-edit`'s `input-mode` between `"password"` and `"plain"` (`host/crates/host-scene/src/text_edit.rs:335` already preserves `committed_text()` cleanly across mode transitions!). In `HoldToReveal`, pointer-down sets `revealed = True` and pointer-up/cancel/blur resets `revealed = False`. On blur, `ToggleReveal` optionally resets to masked (`Bool.False`) for shoulder-surfing safety.
- **Character Counter:** Rendered bottom-right below the box (`"42 / 120"`, `caption`, `numerals: Tabular`, `@text.secondary`, shifting to `@text.warning` at ≥ 90% and `@text.critical` at 100%). Enforced both in `host-scene` via `max-length` (IME-safe) and defensively in Roc.

### 9.2 `Forms.masked_text_field` (Pure-Roc Pattern Masking)

```roc
## One slot of a compiled input mask.
MaskSlot : [
	Digit,          # '0'..'9'  (mask token '#')
	Letter,         # ASCII 'a'..'z' | 'A'..'Z'  (token 'A')
	UpperLetter,    # ASCII letter auto-uppercased  (token 'U')
	LowerLetter,    # ASCII letter auto-lowercased  (token 'L')
	AlphaNum,       # Letter or Digit  (token '*')
	HexDigit,       # '0'..'9' | 'a'..'f' | 'A'..'F' auto-uppercased (token 'H')
	Literal(Str),   # Fixed separator character(s) inserted automatically
]

MaskPattern := {
	slots : List(MaskSlot),
	prompt_char : Str,
}.{
	is_eq : _
}

MaskError : [EmptyPattern, NoInputSlots, DanglingEscape]

## Compile a concise mask string: '#' Digit, 'A' Letter, 'U' UpperLetter,
## 'L' LowerLetter, '*' AlphaNum, 'H' HexDigit, '\' escapes next char as Literal.
compile_mask : Str -> Try(MaskPattern, MaskError)

## Common enterprise presets.
mask_us_phone : MaskPattern      # "(###) ###-####"
mask_au_mobile : MaskPattern     # "#### ### ###"
mask_sku : MaskPattern           # "UUU-####-**"
mask_iban_gb : MaskPattern       # "UU## UUUU #### #### #### ##"
mask_card_number : MaskPattern   # "#### #### #### ####"

## Pure-Roc edit reconciliation result.
MaskResult : {
	## Raw unmasked slot characters (e.g. "5551234567").
	raw : Str,
	## Formatted display text (e.g. "(555) 123-4567" or "(555) 12_-____").
	display : Str,
	## Next caret position in Unicode scalar indices within `display`.
	caret : U64,
	## True when every non-literal slot is filled.
	complete : Bool,
}
```

#### Caret-Preserving Mask Edit Algorithm (Pure Roc)

Given previous `(prev_display, prev_caret)` and incoming `next_text` from `prim-text-edit`:
1. **Extract raw tokens:** Walk `next_text` alongside `pattern.slots`:
   - If the user typed a literal character at the exact literal position (e.g. typing `"-"` after `"555"`), consume it cleanly without duplicating.
   - Filter each candidate character against the next unfilled `MaskSlot` predicate (auto-uppercasing `UpperLetter`/`HexDigit`).
   - If the user pressed `Backspace` right after a literal (e.g. deleting the `"-"` in `"123-"`), detect that `next_text` is shorter than `prev_display` by 1 at a literal index and delete the **preceding filled slot** so Backspace never gets "stuck" on a separator!
2. **Format display:** Emit each filled slot, emit trailing/intervening literals up to the last filled slot (or full template with `prompt_char` when `show_prompt_when_focused: Bool.True`).
3. **Compute target caret:** Map the number of raw characters before the user's edit point forward through `pattern.slots`, advancing past any immediately following `Literal` runs so the caret always lands on the next editable slot.
4. **Apply caret:** Emit `selection-range="${caret},${caret}"` to `prim-text-edit` (§11.2.1), keeping mid-string editing and formatted paste (`"(555) 123-4567"` or `"5551234567"`) completely smooth.

---

## 10. `Stepper` / `Wizard` & `UndoStack(state)`

### 10.1 `Forms.wizard` & `Forms.stepper`

```roc
StepStatus : [Upcoming, Active, Completed, Error, Skipped]

WizardNavigation : [
	## Users must pass validation on step N before visiting N+1; Back is always allowed.
	Linear,
	## Users may jump freely to any previously visited step or the next step after validation.
	FreeJumpVisited,
	## Users may click any step header freely (validation runs on final Finish).
	FreeJumpAll,
]

WizardStep(ctx) := {
	key : Str,
	title : Signal(ctx, Str),
	subtitle : Signal(ctx, Str) ?? Engine.const(""),
	status : Signal(ctx, StepStatus),
	## Optional step-level validity check run when clicking Next / Finish.
	can_advance : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	body : () -> Elem(ctx),
}

WizardProps(ctx) := {
	label : Signal(ctx, Str),
	active_step : Signal(ctx, U64),
	orientation : [Horizontal, Vertical] ?? Horizontal,
	navigation : WizardNavigation ?? Linear,
	back_label : Signal(ctx, Str) ?? Engine.const("Back"),
	next_label : Signal(ctx, Str) ?? Engine.const("Next"),
	finish_label : Signal(ctx, Str) ?? Engine.const("Finish"),
	cancel : [NoCancel, Handle({ label : Signal(ctx, Str) ?? Engine.const("Cancel"), on_cancel : HandlerOf(ctx, Engine.Click) })] ?? NoCancel,
	on_step_change : HandlerOf(ctx, U64),
	## Fired when Next is pressed on an invalid step so the app can touch fields & focus first invalid.
	on_step_blocked : [NoHandler, Handle(HandlerOf(ctx, U64))] ?? NoHandler,
	on_finish : HandlerOf(ctx, Engine.Click),
}

wizard : WizardProps(ctx), List(WizardStep(ctx)) -> Elem(ctx)
```

- **Visual spec:** Horizontal step header renders numbered 24 × 24 DIP circular badges (`Active`: `@accent.default` fill + `@text.on-accent`; `Completed`: `@accent.default` fill + `Check` `U+E73E`; `Error`: `@text.critical` fill + `ErrorBadge` `U+E783`; `Upcoming`: `@control.default` + 1 DIP `@stroke.control.default`) connected by 1 DIP `@stroke.divider` rails (completed segments in `@accent.default`). Vertical mode places a 220 DIP left rail beside the active step's content panel.
- **Validation gating:** Clicking `Next` checks `can_advance`: if `True`, advances `active_step` and moves keyboard focus to the new step's heading (`Engine.ref("wizard-step-heading")`); if `False`, invokes `on_step_blocked(current_index)` so the app marks all fields in that step `Touched` and invokes `Forms.focus_first_invalid`.

### 10.2 Pure-Roc `Forms.UndoStack(state)` & `Ctrl+Z` / `Ctrl+Y` Wiring

```roc
UndoEntry(s) : {
	snapshot : s,
	label : Str,
	revision : U64,
}

## Bounded pure-Roc undo/redo history with typing-burst coalescing and clean-save tracking.
UndoStack(s) := {
	past : List(UndoEntry(s)),
	present : s,
	present_revision : U64,
	saved_revision : U64,
	next_revision : U64,
	future : List(UndoEntry(s)),
	limit : U64,
	coalesce_ms : U64,
	last_group : [NoGroup, ActiveGroup({ key : Str, at_ms : U64 })],
}.{
	## Initialize a clean stack whose current state is marked saved (default limit 100, coalesce 600 ms).
	init : s -> UndoStack(s)

	## Configure maximum retained undo entries (clamped to >= 1) and coalescing window in ms.
	with_config : UndoStack(s), { limit : U64 ?? 100, coalesce_ms : U64 ?? 600 } -> UndoStack(s)

	## Current state value.
	current : UndoStack(s) -> s

	## Push a discrete undo step (clears redo future, drops oldest entry beyond `limit`).
	## No-op when `next == present` (requires `s.is_eq`).
	push : UndoStack(s), Str, s -> UndoStack(s)
		where [s.is_eq : s, s -> Bool]

	## Coalesce rapid edits sharing the same `group` key (e.g. `"field:notes"`) within `coalesce_ms`
	## into one undo step, preserving the pre-burst snapshot in `past`.
	push_coalesced : UndoStack(s), { group : Str, label : Str, now_ms : U64, next : s } -> UndoStack(s)
		where [s.is_eq : s, s -> Bool]

	## Step backward one snapshot (returns unchanged stack if `past` is empty).
	undo : UndoStack(s) -> UndoStack(s)

	## Step forward one snapshot (returns unchanged stack if `future` is empty).
	redo : UndoStack(s) -> UndoStack(s)

	can_undo : UndoStack(s) -> Bool
	can_redo : UndoStack(s) -> Bool
	undo_label : UndoStack(s) -> [NoUndo, Label(Str)]
	redo_label : UndoStack(s) -> [NoRedo, Label(Str)]

	## Mark the current revision as saved (clears `is_dirty`).
	mark_saved : UndoStack(s) -> UndoStack(s)

	## True when `present_revision != saved_revision`.
	## Undoing all the way back to the saved revision automatically returns False!
	is_dirty : UndoStack(s) -> Bool
}
```

#### Global `Ctrl+Z` / `Ctrl+Y` / `Ctrl+Shift+Z` Wiring

Wired cleanly via `Engine.on_document_key` (`platform/Engine.roc:1295`) and `Chord.primary` (which maps to `Ctrl` on Windows):

```roc
## Attach form-level Undo (Ctrl+Z) and Redo (Ctrl+Y, Ctrl+Shift+Z) accelerators.
undo_accelerators : {
	on_undo : HandlerOf(ctx, {}),
	on_redo : HandlerOf(ctx, {}),
} -> Engine.Attr(ctx)
	where [ctx.outside_rows : () -> Engine.OutsideRows(ctx)]
```

**Preventing double-undo with `prim-text-edit`:**
- `host-scene`'s `prim-text-edit` (`host/crates/host-scene/src/text_edit.rs`) does not maintain a separate internal undo stack that fights controlled Roc values—all state lives in Roc (`Engine.cell` / `Engine.state`). Therefore, routing `Ctrl+Z` and `Ctrl+Y`/`Ctrl+Shift+Z` to `Forms.UndoStack` gives **unified, lossless, cross-field undo/redo** across text fields, number boxes, combo boxes, tag pickers, date pickers, and sliders with zero double-undo conflicts.
- While an IME composition session is active (`scene.is_ime_composing()`), `host-scene` suppresses document shortcuts until composition commits or cancels (`models/scene_input.qnt`), so `Ctrl+Z` never corrupts in-progress CJK input.

---

## 11. Minimal Host Additions Needed (Strict Seam Analysis)

### 11.1 Part A: Works 100% in Pure Roc on `0.3.0`'s `Ui` + `Primitive` / `Advanced` Seam (Zero Host Changes)

| Component / Feature | Pure-Roc Building Blocks Already Present |
|---|---|
| `Forms.field`, `Forms.section`, `Forms.form_grid` | `Primitive.static_box`, `Primitive.static_text`, `FluentOverlays.hosted_tooltip`, `a11y-id` + `a11y-labelled-by` + `a11y-described-by` (already resolved in `host-a11y/src/tree.rs:422-433`) |
| `Forms.Check(a)` Record Builders & Validators | Pure Roc nominal type + `map2` |
| `FieldState`, `FormMeta`, `focus_first_invalid`, `dirty_guard` | `Engine.ref`, `Engine.command(Focus(...))`, `Engine.scroll_into_view`, `Engine.guard_leave` |
| `NumberBox` `Decimal` (`I128`), locale format/parse, safe expression parser, steppers, hold-to-repeat | Pure Roc arithmetic/parser + `Primitive.static_text_edit` + `Engine.timer`/`Engine.interval` + `FluentOverlays.hosted_flyout` (Compact) |
| `AutoSuggestBox`, `SearchableComboBox`, `TagPicker` | `Primitive.static_text_edit` + `Primitive.static_scroll` + `FluentOverlays.hosted_flyout` + `Engine.watch_latest` + `Engine.timer` + `Engine.on_paste_text` |
| `DateRangePicker`, `DateTimePicker`, Calendar zoom (`DayGrid`/`MonthGrid`/`YearGrid`), `Today`/`Clear`, blackout dates, `CivilTime` seconds | Pure Roc `FluentPickers` Gregorian math + `Primitive.static_box` + `Primitive.static_shape` + `FluentOverlays.hosted_flyout` |
| `RangeSlider` `I64`/`F64`, `on_change_committed`, thumb tooltips, `prim-shape` tick marks, paired `NumberBox` | `Primitive.static_box` + `Primitive.static_shape` + `CaptureOnPress` + `Engine.timer` |
| `TextField` adornments, password reveal toggle, character counter | `Primitive.static_box` + `Primitive.static_text_edit` (`input-mode` switching already preserves secret text!) |
| `MaskedTextField` pattern compiler & raw/display masking | Pure Roc state machine |
| `Wizard` / `Stepper` & `UndoStack(s)` | Pure Roc state + `Engine.on_document_key` |

### 11.2 Part B: Minimal, Targeted Host Enhancements (~200 LOC Total)

Five small, strictly bounded additions elevate these controls from "functional" to native WinUI 3 parity:

#### 1. `prim-text-edit` Alignment, Tabular Numerals, Max Length & Caret Sync (`host/crates/host-scene`)

| Wire Attribute / Event | Files Touched | Implementation Summary | Est. LOC |
|---|---|---|---|
| `text-align="start\|center\|end"` on `prim-text-edit` | `attrs.rs`, `text_edit.rs`, `scene.rs` | Add `align: TextAlign` to `TextEditProps`; call `editor.set_alignment(Alignment::Start \| Middle \| End)` in `TextEditState` | ~25 |
| `text-tabular="true\|false"` on `prim-text-edit` | `attrs.rs`, `text_edit.rs`, `scene.rs` | Add `tabular: bool` to `TextEditProps`; insert OpenType `tnum=1` `StyleProperty::FontFeatures` in `apply_editor_styles` (matching `prim-text`) | ~15 |
| `max-length="<u32>"` on `prim-text-edit` | `attrs.rs`, `text_edit.rs`, `scene.rs` | Add `max_length: Option<u32>` to `TextEditProps`; enforce Unicode scalar cap in `insert_str`, `replace_selected_text`, and `ime_commit` (never truncating active IME preedit!) | ~25 |
| `selection-range="<anchor>,<focus>"` attr + `selection-change` event | `attrs.rs`, `text_edit.rs`, `scene.rs`, `types.rs` | Character-index `(usize, usize)` caret sync for `MaskedTextField` caret preservation and `TagPicker` caret-at-0 Backspace detection; deferred while `is_composing()` per `models/scene_input.qnt` | ~60 |

#### 2. Focused Wheel Event Forwarding (`host/crates/host-scene`)

| Wire Attribute / Event | Files Touched | Implementation Summary | Est. LOC |
|---|---|---|---|
| `wheel-policy="capture-when-focused"` + `"wheel"` event (`"<dx>,<dy>,<mods>"`) | `attrs.rs`, `scene.rs`, `types.rs`, `host/src/scene/mod.rs` | In `Scene::wheel` (`scene.rs:4685`), before falling through to `self.scroll(...)`, if the currently focused node (or its ancestor) opts into `capture-when-focused` and the pointer hits it, emit `SceneEvent::Wheel` and consume the wheel event so `NumberBox` steps without scrolling the page. | ~40 |

#### 3. UIA Roles & Relations (`host/crates/host-scene` & `host/crates/host-a11y`)

| Wire Attribute | AccessKit Mapping (`host-a11y/src/tree.rs`) | Used By | Est. LOC |
|---|---|---|---|
| `a11y-role="spin-button"` | `A11yRole::SpinButton` → `accesskit::Role::SpinButton` | `Forms.number_box` | ~6 |
| `a11y-role="alert"` | `A11yRole::Alert` → `accesskit::Role::Alert` | `FormField` `Invalid` feedback | ~6 |
| `a11y-required="true"` | `ak_node.set_required()` | `FormField` required inputs | ~10 |
| `a11y-active-descendant="<id>"` | `ak_node.set_active_descendant(resolved_ak_id)` | `AutoSuggestBox`, `SearchableComboBox`, `TagPicker` | ~15 |
| `a11y-controls="<id>"` | `ak_node.set_controls(resolved_ids)` (maps to UIA `ControllerFor`) | `AutoSuggestBox`, `SearchableComboBox`, `DateRangePicker` | ~15 |

#### 4. `System.LocaleInfo` Numeric & Calendar Settings (`host/src/win32/locale.rs` & `platform/System.roc`)

`host/src/win32/locale.rs` already implements `locale_setting(kind: u32)` over `GetLocaleInfoEx`. Extending `System` (or `System.regional_settings`) with a one-shot `System.locale_info : {} -> Engine.Ask(LocaleInfo, RegionalFailure)` reads:
- `LOCALE_SDECIMAL` (decimal separator)
- `LOCALE_STHOUSAND` (grouping separator)
- `LOCALE_SGROUPING` (grouping pattern, e.g. `"3;0"` or `"3;2;0"`)
- `LOCALE_SCURRENCY` (currency symbol), `LOCALE_ICURRENCY`, `LOCALE_INEGCURR`
- `LOCALE_SNEGATIVESIGN`, `LOCALE_SPERCENT`
- `LOCALE_IFIRSTDAYOFWEEK` (`0` = Monday … `6` = Sunday, mapped directly to `FluentPickers.Weekday`)

In spec runs (`host/src/spec/regional.rs`), `LocaleInfo` returns deterministic fixture values (`en-US` by default, overridable in spec `setup`). (~45 LOC Rust + ~40 LOC Roc).

#### 5. Prerequisite Note: `OverlayBridge` Window Integration

`host/src/scene/overlay.rs` already contains the full Win32 `OverlayStack` (`Flyout`, `Menu`, `Tooltip`, `Dialog`, monitor work-area clamping, light-dismiss hooks, DWM transient acrylic). Wiring `OverlayStack` into the top-level window route (`host/src/window`, noted at `overlay.rs:30`) unlocks non-layout-shifting popup surfaces for every overlay control in this proposal (`DatePicker`, `TimePicker`, `DateRangePicker`, `DateTimePicker`, `AutoSuggestBox`, `SearchableComboBox`, `TagPicker`, `NumberBox` Compact spin popup, and `FormField` help tooltips).

---

## 12. Accessibility (UIA), Fluent 2 Compliance & Testing Plan

### 12.1 UI Automation Role & Pattern Matrix

| Control | UIA ControlType (`accesskit::Role`) | Name / Relations | Patterns & Properties | Live Announcements |
|---|---|---|---|---|
| `FormField` wrapper | `Group` (transparent or region) | Label node has `a11y-id="<id>-label"`; hint has `<id>-desc`; feedback has `<id>-feedback` | Inner control sets `labelled_by`, `described_by`, `required`, `invalid` | `Invalid`: `Alert` + `Assertive`; `Info`/`Warning`/`Success`: `Status` + `Polite` |
| `NumberBox` | `Spinner` (`Role::SpinButton`) on `prim-text-edit` | From `FormField` or `label` | `RangeValue` (`value_now`, `value_min`, `value_max`, `value_step`), `Value` (`value_text` = formatted currency/percent), `Text`, actions `SetValue`, `Increment`, `Decrement` | Value changes via UIA `ValueProperty` / `RangeValue` |
| `AutoSuggestBox` | `Edit` (or `ComboBox` when popup open) | Header / explicit name | `Value`, `Text`, `ControllerFor` (`a11y-controls` → popup `ListBox`), `active_descendant` → highlighted `ListBoxOption` | Polite live region: `"<n> suggestions available"` / `"No results found"` (once per debounced cycle) |
| `SearchableComboBox` | `ComboBox` (`Role::ComboBox`) | Header / explicit name | `ExpandCollapse` (`a11y-expanded`), `Value`, `ControllerFor` → popup `ListBox`, `active_descendant` → `ListBoxOption` | Selection commit updates `Value`; popup open/close raises `ExpandCollapseState` |
| `TagPicker` | `Group` containing chip `List` (`ListItem` + dismiss `Button`) + `Edit` | Group named by field label; chip remove button named `"Remove <label>"` | `Edit` has `ControllerFor` → suggestion `ListBox`, `active_descendant` | Polite live region: `"Added <label>"` / `"Removed <label>"` |
| `DateRangePicker` | `Group` + `Edit` + toggle `Button` + flyout (`ListBox` presets + `Grid` calendars) | Day cells: full date + `"range start"` / `"in selected range"` / `"range end"` / `"unavailable"` | `Grid` (`row_count`, `col_count`), `Cell` (`selected`, `disabled`), `ExpandCollapse` on toggle | Polite live region on preset select / month navigation / range completion |
| `RangeSlider` (`I64`/`F64`) | `Group` + two `Slider` thumbs | `"Minimum <label>"`, `"Maximum <label>"` | `RangeValue` on each thumb (`low` has `max = high`, `high` has `min = low`) + `value_text` from `format_value` | `RangeValue` changed on each thumb |
| `MaskedTextField` | `Edit` (`Role::TextInput`) | Header / explicit name | `Value`, `Text`, `described_by` includes expected mask hint (e.g. `"Format: (###) ###-####"`) | Invalid/incomplete mask feedback via `FormField` `Alert` |
| `Wizard` / `Stepper` | Step list = `List` (`ListItem` with `"Step 2 of 4: Shipping, current"`); body = `Region` | Active step heading receives focus on transition | `a11y-selected` on active step | Polite live region: `"Step 2 of 4: Shipping"` |

### 12.2 Keyboard Traversal Matrix

| Control | `Tab` / `Shift+Tab` | `Arrow` Keys | `Home` / `End` / `PageUp` / `PageDown` | `Enter` / `Space` | `Escape` | Special Keys |
|---|---|---|---|---|---|---|
| `NumberBox` | Leaves control (spin buttons are NOT tab stops) | `Up`/`Down`: `±small_change`; `Left`/`Right`: caret | `PageUp`/`PageDown`: `±large_change`; `Home`/`End`: caret | `Enter`: evaluate expression & commit | Revert draft to last committed value | `Shift+Up/Down`: `±large_change`; Mouse wheel (focused): `±small_change` |
| `AutoSuggestBox` | Closes popup, restores typed text, moves focus | `Down`/`Up`: cycle highlight (focus stays in edit) | Caret in edit | `Enter`: submit highlighted or typed query | Close popup (if open) or clear text (if closed & non-empty) | Typing debounces 150 ms |
| `SearchableComboBox` | Commits or reverts per policy, closes popup, moves focus | Closed `Down`: open; Open `Down`/`Up`: move highlight | Open `Home`/`End`/`PgUp`/`PgDn`: jump options | `Enter`: select highlighted & close | Close popup & restore committed label | `F4`, `Alt+Down`/`Alt+Up`: toggle popup |
| `TagPicker` | Moves out (clear/chip buttons reachable via arrows) | `Left`/`Right` at caret 0: traverse chips; `Up`/`Down`: popup | `Home`/`End`: caret | `Enter`: add highlighted/freeform chip | Close popup or clear chip highlight | `Backspace` at empty/caret-0: select/remove last chip; `Ctrl+V`: split delimiters |
| `DatePicker` / `DateRangePicker` | Cycles Header → Prev → Next → Grid → Presets → Today/Clear | Grid: day/month/year navigation across boundaries | `Home`/`End`: first/last of month; `PgUp`/`PgDn`: prev/next month (or year/decade) | `Enter`/`Space`: pick date / zoom in | Zoom back to `DayGrid` or close flyout & focus field | `Ctrl+Up`: zoom out (`Day→Month→Year`); `Ctrl+Down`: zoom in |
| `RangeSlider` | Focuses Low thumb → High thumb → leaves | `Left`/`Down`: `−step`; `Right`/`Up`: `+step` | `Home`/`End`: thumb bounds; `PgUp`/`PgDn`: `±large_step` | — | While dragging: cancel drag & restore pre-drag value | — |
| `MaskedTextField` | Leaves control | `Left`/`Right`: move caret across slots | `Home`/`End`: start/end | `Enter`: `on_commit` | — | `Backspace` after literal deletes previous slot; `Ctrl+V` strips/reapplies mask |
| `Wizard` + `UndoStack` | Standard step body → Back → Next/Finish | Step headers (when free-jump): `Left`/`Right` | — | `Enter` on default button validates & advances | — | `Ctrl+Z`: Undo; `Ctrl+Y` / `Ctrl+Shift+Z`: Redo |

### 12.3 High Contrast & Reduced Motion Compliance

- **High Contrast (`ContrastPalette`):** Every control resolves `@token` slots through `SceneTokens` (`host/src/scene/tokens.rs`): inputs use `button` fill / `buttonText` border / 2 DIP `highlight` focus border on all 4 sides (`text-field.md` §4); selected range cells and highlighted options use `highlight` fill + `highlightText` foreground; blackout dates use `grayText` + `buttonText` strike-through; feedback badges keep high-contrast `windowText` borders and semantic icons (never relying on color alone!).
- **Reduced Motion:** All focus/hover brush transitions, calendar zoom transitions, and flyout entrance transitions snap immediately when `reduced_motion == true` (`SPI_GETCLIENTAREAANIMATION = false`).

### 12.4 Comprehensive Verification & Testing Plan

1. **Layer 1 — Pure Roc `expect` Suites (`roc test` / `blueprint run check`):**
   Every `expect` carries a `##` doc comment describing the invariant:
   - `FormsValidation.roc`: Record builder error accumulation across 6 fields (verifies all errors collected in field order), nested record builders, `and_then` cross-field rule gating, `FieldState` transition matrix (`OnBlurThenLive` vs. `OnSubmitThenLive` vs. `OnDirty` vs. `Immediate`), `record_submit_failure` focus sequence bumping.
   - `FormsNumber.roc`: Exact `Decimal` arithmetic (`0.1 + 0.2 == 0.3`, `I128` overflow rejection, `HalfEven` vs. `HalfUp` rounding), locale formatting & parsing (`en-US`, `de-DE`, `fr-FR` NBSP, `en-IN` `3;2` grouping, accounting negatives `(123.45)`), safe expression evaluator (precedence, parentheses, unary minus, division by zero, depth > 32 rejection, token > 128 rejection), min/max `Clamp` vs. `Wrap` vs. `RejectOutOfRange`.
   - `FormsChoice.roc`: Fuzzy/prefix/substring ranking determinism, group preservation, disabled-item skipping during keyboard wrap, `TagPicker` delimiter splitting on CSV/semicolon/newline paste, deduplication, `max_tags`, `SelectThenDelete` vs. `ImmediateDelete` Backspace state machine.
   - `FormsDateRange.roc` & `FluentPickers.roc`: All 8 preset calculators across leap years (`2024-02-29`), year boundaries (`2026-01-03` `Last7Days` → `2025-12-28`), and quarter boundaries; `DateRange.from_bounds` normalization; `CalendarZoom` transitions (`1975` reached in 3 transitions); blackout date rejection on click and ISO text entry; Monday-first vs. Sunday-first 42-cell grids; `CivilTime` seconds formatting & `SecondOutOfRange`.
   - `FormsMask.roc`: Mask compiler (`#`, `A`, `U`, `L`, `*`, `H`, `\` escape, error cases), mid-string insertion, Backspace skipping literals, formatted & unformatted paste, caret index invariants.
   - `FormsHistory.roc`: `UndoStack` `push`, `undo`, `redo`, `limit` eviction, `push_coalesced` within/outside `coalesce_ms` window, field-switch flush, `mark_saved` + undoing back to `saved_revision` clearing `is_dirty`.
2. **Layer 2 — Rust Host Unit Tests (`cargo test` in `host-scene`, `host-a11y`, `host`):**
   - `host-scene`: `prim-text-edit` `End` alignment layout rect, `tnum` font feature application, `max-length` scalar enforcement during `insert_str` / `replace_selected_text` / `ime_commit` (verifying active preedit is never truncated), `selection-range` sync deferred during IME composition, `wheel-policy="capture-when-focused"` consuming wheel only when focused.
   - `host-a11y`: `SpinButton`, `Alert`, `required`, `active_descendant`, and `controls` (`ControllerFor`) emission and minimal diffing in `A11yTree`.
   - `models/scene_input.qnt`: Extend Quint model to verify `max-length` and `selection-range` preserve the IME composition invariant.
3. **Layer 3 — Win32 Spec Runner & Accessibility Probe (`blueprint run test-native` & `blueprint run test-accessibility`):**
   - Upgrade existing showcase apps (`examples/todos`, `examples/workers`, `examples/fluent` — Section 12.5) with zero new directories in `examples/`, including Light, Dark, and High Contrast visual captures.
   - Behavior spec scenarios (`examples/{todos,workers,fluent}/tests/specs/*.scm`):
     - `examples/todos`: submit empty/invalid task draft → verify accumulated `Forms.Check` errors appear simultaneously and focus lands on first invalid `ref`; pick `1975` → `Jul` → `14` on `DatePicker` in 4 clicks via `CalendarZoom`; filter tasks via `DateRangePicker` preset & custom range hover preview; verify `Ctrl+Z` / `Ctrl+Y` (`UndoStack`) undoes/redoes task edits and clears dirty guard.
     - `examples/workers`: type `"100 * 1.15"` in `NumberBox` + press Enter → verify formatted commit; press `ArrowUp` / `PageUp` → verify clamping; filter Stock Counts with `AutoSuggestBox` / `TagPicker` (paste `"Short; Surplus"` → 2 chips; Backspace twice → last chip removed) and `RangeSliderI64` (`on_change_committed` fires once on release).
     - `examples/fluent`: exercise `FormField` (top & horizontal labels, 5-tone `Feedback`), `NumberBox`, async debounced `AutoSuggestBox` (verify rapid keystrokes cancel stale query and ArrowDown+Enter selects), `TagPicker`, `DateRangePicker`, `MaskedTextField` (type `"5551234567"` → `"(555) 123-4567"`, Backspace across `"-"` deletes digit), `RangeSliderF64` (`on_change_committed`), and `Wizard` (blocked Next → fix field → Next → Finish).
   - External UIA probe verifies `Spinner` (`RangeValue`), `ComboBox` (`ExpandCollapse` + `ControllerFor`), `Alert`, `IsRequiredForForm`, and `ActiveDescendant`.

### 12.5 Examples Suite Upgrades (Zero New Example Apps)

In keeping with the **Examples Suite Stewardship Policy**, this proposal adds **zero new directories under `examples/`**. Every enterprise `Forms` control and validation/history primitive is integrated into existing realistic showcase apps:

| Existing Example | Concrete Upgrades Grounded in Current App Code | Behavior Specs (`examples/*/tests/specs/`) |
|---|---|---|
| **`examples/todos`** (`src/main.roc`, `src/TaskList.roc`) | Wrap task creation (`"New to-do"`, `"New due date"`, `"New due time"` inside `design.entry_panel`) in `Forms.form_field` validated via `Forms.Check` record-builder accumulation (non-empty trimmed title, valid civil date, `and_then` cross-field check that due time requires due date, automatic focus jump to first invalid `ref`). Add `Forms.date_range_picker` (with quick presets: `Today`, `Next 7 days`, `This month`, `Overdue`) in `design.filter_panel` alongside `search_box` to filter `visible_todos` by due-date window. Upgrade `"New due date"` and per-row `"Due date for ..."` `Ui.date_field` popups with `CalendarZoom` month/year quick-jump and `Today`/`Clear` footer actions. Wire `Forms.UndoStack` + `Forms.undo_accelerators` (`Ctrl+Z` / `Ctrl+Y`) across add, toggle, notes edit, due-date edit, and remove. | Keep `demo.scm`, `due-date.scm`, `due-today.scm`, `complete-all.scm`, `notes.scm`, `calendar-bounds.scm`, `civil-entry.scm` green; add `form-validation.scm`, `date-range-filter.scm`, and `undo-redo.scm`. |
| **`examples/workers`** (`src/main.roc`, `src/Stock.roc`) | Upgrade Stock Counts editing & filtering (`cells.counts`, `Stock.Item`): use `Forms.number_box` (`Tabular` numerals, `Inline`/`Compact` steppers, locale grouping via `System.locale_info`, expression commit) for inline `Counted` editing and quick-adjust entry; add `Forms.auto_suggest_box` and `Forms.tag_picker` in `design.commands` to filter by product name (`"Paper"`, `"Labels"`, `"Folders"`, `"Notebooks"`) and variance status tags (`"Matched"`, `"Short"`, `"Surplus"`); and add `Forms.range_slider_i64` (with `on_change_committed` commit-on-release) to filter items by expected/variance quantity range. | Keep `demo.scm`, `edits.scm`, `export.scm`, `paste.scm`, `result.scm`, `row-identity.scm` green; add `number-box-filters.scm`. |
| **`examples/fluent`** (`src/main.roc`, `src/GalleryData.roc`) | Upgrade `basic_input_page` (`"Basic Input"`) and `text_pickers_page` (`"Text & Pickers"`) to showcase the complete `Forms` suite across Light, Dark, High Contrast, and all 6 `GalleryData.themes`: `Forms.form_field` (top & horizontal label placement, required indicator, all 5 `Feedback` tones: `Clear`, `Info`, `Positive`, `Warning`, `Invalid`), `Forms.number_box` (integer, currency, expression evaluation), upgraded `Forms.range_slider_i64` / `range_slider_f64` (live thumb tooltips, tick marks, commit-on-release, paired `NumberBox` inputs), `Forms.auto_suggest_box`, `Forms.searchable_combo_box`, `Forms.tag_picker`, `Forms.date_range_picker` (with presets & hover preview), upgraded `date_field` (month/year quick-jump + Today/Clear) & `time_field` (optional seconds), `Forms.masked_text_field` (phone/SKU/postal presets), and a 3-step `Forms.wizard` card with per-step `Check` gating and `UndoStack`. | Refresh `gallery.scm`, `gallery-light.scm`, `gallery-dark.scm`, `gallery-themes.scm` goldens; add `forms-controls.scm`. |

---

## 13. Phased Implementation Breakdown

```mermaid
flowchart LR
    P1["Phase 1<br/>Host Micro-Seam<br/>& LocaleInfo"]
    P2["Phase 2<br/>FormField, Check<br/>& Lifecycle"]
    P3["Phase 3<br/>NumberBox &<br/>TextField/Mask"]
    P4["Phase 4<br/>AutoSuggest, Combo<br/>& TagPicker"]
    P5["Phase 5<br/>Pickers Upgrade &<br/>DateRangePicker"]
    P6["Phase 6<br/>RangeSlider, Wizard,<br/>UndoStack & Examples"]

    P1 --> P3
    P1 --> P4
    P1 --> P5
    P2 --> P3
    P2 --> P4
    P2 --> P5
    P2 --> P6
    P3 --> P6
```

### Phase 1: Minimal Host Seam & `System.LocaleInfo` (~1–2 days)
- **Files:**
  - `host/crates/host-scene/src/{types,attrs,text_edit,scene}.rs` (`text-align`, `text-tabular`, `max-length`, `selection-range`/`selection-change`, `wheel-policy`/`wheel`, new `A11yRole`/`A11yProps` fields)
  - `host/crates/host-a11y/src/tree.rs` (`SpinButton`, `Alert`, `required`, `active-descendant`, `controls`)
  - `host/src/scene/mod.rs` (forward `SceneEvent::Wheel` and `SceneEvent::SelectionChange`)
  - `host/src/win32/locale.rs`, `host/src/effects/system.rs`, `host/src/spec/regional.rs`, `platform/System.roc` (`System.locale_info`)
  - `platform/Primitive.roc` (add typed fields to `TextEditStyle`, `TextEditProps`, `StaticTextEditProps`, `A11y`, `Role`, `Input`)
  - `models/scene_input.qnt` (IME + `max-length` / `selection-range` invariant)
- **Exit Criteria:** `blueprint run check` passes with zero Clippy/Roc warnings; Rust unit tests cover all 5 host additions.

### Phase 2: `FormField`, Validation Record Builders (`Check`) & Form Lifecycle (~2 days)
- **Files:**
  - `platform/FormsValidation.roc` (`Check(a)`, `FieldError`, `ValidationCode`, combinators, `FieldState`, `ValidationMode`, `FormMeta`, `focus_first_invalid`, `dirty_guard`, `unsaved_changes_dialog`)
  - `platform/Forms.roc` (`Feedback`, `FormFieldProps`, `field`, `section`, `form_grid`, initial exports)
  - `platform/main.roc`, `platform/Win.roc` (expose `Forms` and `Win.Forms`)
- **Exit Criteria:** Full pure-Roc `expect` suite for record-builder error accumulation, `FieldState`, and `FormField` a11y cross-reference encoding; `blueprint run check` green.

### Phase 3: `NumberBox`, `TextField` Adornments & `MaskedTextField` (~3 days)
- **Files:**
  - `platform/FormsNumber.roc` (`Decimal` `I128`, `LocaleNumberSpec`, formatter/parser, recursive-descent expression evaluator, `number_box` with `Inline`/`Compact`/`Hidden` steppers, hold-to-repeat, wheel stepping)
  - `platform/FormsMask.roc` (`MaskSlot`, `compile_mask`, presets, caret-preserving edit/paste engine, `masked_text_field`)
  - `platform/Forms.roc` & `platform/FluentControls.roc` (`Forms.text_field` with leading/trailing adornments, `PasswordRevealMode`, clear button, character counter, `on_blur`/`on_commit`)
- **Exit Criteria:** Exhaustive `expect` tests for decimal arithmetic, locale parsing, expression edge cases, and mask caret math; `blueprint run check` green.

### Phase 4: `AutoSuggestBox`, `SearchableComboBox` & `TagPicker` (~3 days)
- **Files:**
  - `platform/FormsChoice.roc` (`LookupOption`, local fuzzy/prefix/substring filter + match span highlighting, async `Engine.watch_latest` + debounce + shimmer skeleton, virtualized popup list, `auto_suggest_box`, `searchable_combo_box`, `tag_picker` with inline pills, Backspace chip selection/removal, and delimiter paste splitting)
  - `platform/Forms.roc` (re-export APIs)
- **Exit Criteria:** Pure `expect` tests for ranking, group rendering, disabled skipping, and `TokenizingTextBox` keyboard/paste transitions; Win32 specs verify popup keyboard navigation and async debounce cancellation.

### Phase 5: `FluentPickers` Upgrades, `DateTimePicker` & `DateRangePicker` (~3 days)
- **Files:**
  - `platform/FluentPickers.roc` (`CalendarZoom` `DayGrid`/`MonthGrid`/`YearGrid`, `Today`/`Clear` footer, `is_date_disabled` blackout styling & error, `first_day_of_week`, `CivilTime` seconds + `SecondColumn`, overlay flyout lift)
  - `platform/Ui.roc` (additive defaulted props on `DatePickerProps`/`TimePickerProps`)
  - `platform/FormsDateRange.roc` (`DateRange`, all 8 `DateRangePreset` calculators, dual/single-month range calendar with hover preview, `date_range_picker`, `date_time_picker`)
  - `platform/Forms.roc` (re-export APIs)
- **Exit Criteria:** Pure `expect` tests cover leap years, 1753/9999 boundaries, quarter/month/year presets, blackout rejections, and `CivilTime` seconds; Win32 specs confirm 4-click 1975 navigation and range hover preview.

### Phase 6: `RangeSlider` Upgrades, `Wizard` / `Stepper`, `UndoStack` & Examples Suite Upgrades (~2–3 days)
- **Files:**
  - `platform/FluentControls.roc` & `platform/Forms.roc` (`range_slider_f64`, `range_slider_i64`, `slider_f64`, `slider_i64`, `on_change_committed`, Escape drag cancel, live thumb value tooltips, `prim-shape` tick marks, paired `NumberBox` inputs)
  - `platform/FormsHistory.roc` (`UndoStack(s)` with coalescing & `saved_revision`, `undo_accelerators`, `wizard` / `stepper` with per-step validation gating)
  - Examples Suite Upgrades (Section 12.5): `examples/todos/`, `examples/workers/`, `examples/fluent/` and their `.scm` specs (`form-validation.scm`, `date-range-filter.scm`, `undo-redo.scm`, `number-box-filters.scm`, `forms-controls.scm`) plus UIA accessibility probe verification
- **Exit Criteria:** `blueprint run check`, `blueprint run test-native -- --target x64mingw`, and `blueprint run test-accessibility` all pass with zero warnings, zero new directories in `examples/`, and verified High Contrast / Narrator output.
