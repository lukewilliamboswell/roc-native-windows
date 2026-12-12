# Operating Review

Run `blueprint run example -- operating-review` from the repository root. The four quarterly accounts are synthetic. The ledger stores integer tenths of a million USD.

## Test a freight recovery

1. Select **Freight** in the profit tree, the paired comparison or the ledger. In either chart, use the arrow keys to move focus and Enter to select. The **Source and calculation** panel identifies the forecast as F04.
2. Check **Largest impact first**. Move **Freight recovery** nine steps to the right. Freight moves below operations in the sorted comparison, and the selection stays on freight.
3. Check the revised forecast. Freight falls from $7.5m to $6.6m and still costs $0.6m more than planned. **Profit bridge** shows how the signed effects reconcile to $10.9m, leaving a $1.1m shortfall against plan. Recovering the whole freight overrun still leaves $0.5m to find.
4. Check **Selected driver only**, click **Freeze for export**, then click **Reset**. The frozen caption keeps the recovery amount and revision. **CSV** still contains the single freight row with 6.0, 6.6 and −0.6. Freeze again to replace the snapshot.

## Export the frozen review

- **Excel chart** plots plan, forecast and signed profit impact as editable series. Change a value on the Review sheet to update its column in Excel.
- **Excel diagram** connects a review card to the selected account cards. Move a card in Excel to see the connector follow it.
- Open the **Frozen** tab in the comparison panel and choose **Save Excel preview** for a static image beside the worksheet. The app captures the frozen comparison as PNG and embeds it alongside the SVG. If the mounted comparison changes during capture, the app discards the image. Widen a compact window to see this tab.
- **Word brief** and **PDF** include two tables with repeating headers and a source appendix. **Comparison SVG** keeps the paired marks and annotation. **CSV** contains just the visible rows.

### How the app assembles a report

[`Review.freeze`](src/Review.roc) creates one opaque value containing the report snapshot and comparison plan. Both use the same ordered accounts. The app opts into source metadata for this synthetic dataset. Review references, owners, dates and visible inputs before sharing your own data.

The app imports [roc-xlsx, roc-docx and roc-pdf directly](src/main.roc). [Spreadsheet](src/Spreadsheet.roc) hands the table, context and optional evidence to the app’s [Workbook](src/Workbook.roc) module. This temporary adapter calls `Xlsx.create` and uses roc-xml and roc-zip to attach the chosen drawing. This version keeps numeric cells editable and uses Excel’s default display format, so 6.0 may appear as 6. The CSV and briefs retain the decimal scale. The app can drop the adapter when roc-xlsx ships table authoring. An editable chart error never triggers an image export. [Word](src/Word.roc) and [PrintReview](src/PrintReview.roc) build native blocks and use [Brief](src/Brief.roc) to render the wide source records as paragraphs. The app only needs `Grants.files` for the save dialog. See [third-party licenses](THIRD_PARTY_LICENSES.md).

## Check incomplete accounts

With **Missing invoice**, the app shows the approved freight amount, flags F04 and withholds both the forecast total and the profit bridge. Excel leaves the numbers blank, omits the corresponding chart points and records both missing cells and their reasons on the Availability sheet. With **Unbalanced close**, the reported total exceeds the calculated profit by $0.2m. The warning shows both numbers and blocks a new snapshot. An earlier snapshot remains available.

## Verify

From this directory, run `roc ../../cli/windows.roc -- test --target x64mingw`. Three native scenarios cover selection, keyboard activation, reconciliation, reset and saving each format. The roc-star target in `tests/star/correctness.roc` varies the ledger inputs. It calls the same `Comparisons`, `Evidence` and `Reports` implementations as the app through `platform/FinanceTests.roc`. It checks stable ties, withheld values, invalid subtotals, exact scale alignment, estimate propagation, dependency cycles and half-even rounding against integer calculations. It also checks source redaction and rejects evidence whose amount disagrees with the cell.

Run `python tests/check_exports.py` after the native scenario to inspect the saved files with independent CSV, ZIP and XML readers. The check distinguishes the $0.6m rise in expenses shown in SVG from the $0.6m reduction in profit in the table. It checks the chart ranges and gaps, connector endpoints, preview media and frozen assumptions. It reads native Word tables and decodes the PDF body using the embedded Unicode map.
