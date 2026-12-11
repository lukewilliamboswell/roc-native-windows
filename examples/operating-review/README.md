# Operating Review

Run `blueprint run example -- operating-review` from the repository root. The four quarterly accounts are synthetic. The ledger stores integer tenths of a million USD.

## Test a freight recovery

1. Select **Freight** in the profit tree, the paired comparison or the ledger. In either chart, use the arrow keys to move focus and Enter to select. The **Source and calculation** panel identifies the forecast as F04.
2. Check **Largest impact first**. Move **Freight recovery** nine steps to the right. Freight moves below operations in the sorted comparison, and the selection stays on freight.
3. Check the revised forecast. Freight falls from $7.5m to $6.6m and still costs $0.6m more than planned. **Profit bridge** shows how the signed effects reconcile to $10.9m, leaving a $1.1m shortfall against plan. Recovering the whole freight overrun still leaves $0.5m to find.
4. Check **Selected driver only**, click **Freeze for export**, then click **Reset**. The frozen caption keeps the recovery amount and revision. **CSV** still contains the single freight row with 6.0, 6.6 and −0.6. Freeze again to replace the snapshot.

**Excel chart** creates an editable column chart for plan, forecast and signed profit impact with a backing table. **Word brief** and **PDF** include the assumptions and sources. **Comparison SVG** keeps the paired marks and annotation for the frozen rows. CSV contains the visible values. The app opts into source metadata for this synthetic dataset. The only grant is `Grants.files` for the save dialog.

## Check incomplete accounts

With **Missing invoice**, the app shows the approved freight amount, flags F04 and withholds both the forecast total and the profit bridge. Export keeps the gaps. With **Unbalanced close**, the reported total exceeds the calculated profit by $0.2m. The warning shows both numbers and blocks a new snapshot. An earlier snapshot remains available.

## Verify

From this directory, run `roc ../../cli/windows.roc -- test --target x64mingw`. Three native scenarios cover selection, keyboard activation, reconciliation, reset and saving each format. The roc-star target in `tests/star/correctness.roc` varies the ledger inputs. It calls the same `Comparisons` and `Evidence` implementations as the app through `platform/FinanceTests.roc`. It checks stable ties, withheld values, invalid subtotals, exact scale alignment, estimate propagation, dependency cycles and half-even rounding against integer calculations.

Run `python tests/check_exports.py` after the native scenario to inspect the saved files with independent CSV, ZIP and XML readers. The check distinguishes the $0.6m rise in expenses shown in SVG from the $0.6m reduction in profit in the table. It checks the editable chart references, frozen assumptions and PDF stream structure.
