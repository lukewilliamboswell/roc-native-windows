app [target] {
	logic: "../../logic/main.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.9.0/H3eSzfPVYWLuu72sYBELu47Au5orUA34FBPBfeW88qaX.tar.zst",
}
import logic.Ledger
import star.Fuzz

verify : U64 -> Fuzz.Outcome
verify = |seed| {
	recovery = (seed % 40).to_i32_wrap() - 12
	source = match (seed // 40) % 3 {
		0 => Posted
		1 => MissingFreight
		_ => BadTotal
	}
	settings = Ledger.Scenario.{ recovery, source, revision: seed }
	original = Ledger.review(settings)
	sorted = Ledger.review({ ..settings, order: ImpactOrder })
	pick = (seed // 120) % 4
	key = (original.rows.get(pick) ?? crash "missing driver").key
	if Ledger.visible(original, Only(key)) != Ledger.visible(sorted, Only(key)) or sorted.profit != original.profit {
		crash "Sorting moved a selection or changed profit"
	}
	cut = recovery.to_i64().max(0).min(15)
	if source == MissingFreight {
		if original.profit != NotReceived or original.reported != NotReceived {
			crash "A missing freight charge became zero"
		}
	} else {
		var $bridge = 120.I64
		for row in sorted.rows {
			match Ledger.impact(row) {
				Known(amount) => {
					$bridge = $bridge + amount
				}
				NotReceived => crash "Unexpected gap"
			}
		}
		if $bridge != 100 + cut or sorted.profit != Known($bridge) or (sorted.profit == sorted.reported) != (source == Posted) {
			crash "Signed contributions did not reconcile"
		}
	}
	Fuzz.keep
}

target = Fuzz.target_with({
	name: "operating-review",
	generator: Fuzz.u64,
	test: verify,
	show: U64.to_str,
	examples: [
		Fuzz.example({ name: "negative proposal", revision: "1", make: || 0 }),
		Fuzz.example({ name: "recover nine tenths", revision: "1", make: || 21 }),
		Fuzz.example({ name: "missing invoice", revision: "1", make: || 52 }),
		Fuzz.example({ name: "overstated close", revision: "1", make: || 92 }),
		Fuzz.example({ name: "maximum", revision: "1", make: || U64.highest }),
	],
})
