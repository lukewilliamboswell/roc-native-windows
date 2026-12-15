# Harbourline

You run three refrigerated depots for 13 weeks. Deliver **at least 95%** of ordered pallets, earn **at least 14%** operating margin and lose **at most 145 pallets** to spoilage. The board checks all three targets at quarter end. Your capital budget is **$120,000**. Every order, customer and incident is fictional.

From this directory on Windows, start the dashboard with the installed Windows tool.

```powershell
roc run windows dev
```

![Week seven showing orders, demand uncertainty, depot capacity and the response to a bridge restriction](../../docs/images/business-dashboard.png)

## Play the first week

1. **Inspect the bottleneck.** Scenario 2026 opens with bridge restrictions at Central Market. The depot has 337 spaces for 405 ordered pallets. Select its bar or choose it in **Inspect depot**. A black tick marks capacity. Green bars meet the service target.
2. **Try a different response.** Rerouting costs $2,200 and halves the disruption. Expediting costs $5,000 and eliminates the incident’s effect. Compare service, spoilage and margin before committing.
3. **Adjust capacity.** Prioritising one depot moves 12 spaces from each of the other two. An overtime shift costs $2,100 and adds 12 spaces at every depot. You can order up to three shifts.
4. **Invest or hold cash.** A purchase takes effect this week and lasts through the quarter. Spending above the available balance blocks **Advance week**. **Clear plan** restores the default operating policy while keeping earlier purchases.
5. **Advance week** commits those choices. The forecast gives way to actual demand. Overtime, response and priority carry forward. A capital purchase happens only once. Open **Quarter log** and select a week to review its incident, choices and financial result.

Select **New quarter** to replay the same events or draw another scenario. Both choices clear the current run and unsaved reports. Save anything you want to keep first.

## Read the forecast

The top cards show the week under review. The header and **Quarter targets** track closed weeks. Service is delivered pallets divided by demand. Margin is operating profit divided by revenue. Quarter totals weight weeks by demand and revenue respectively. Lost pallets consume capacity and handling expense, earn no revenue and cost $180 each to write off. Capital has its own budget.

The solid line shows actual orders and the dashed line shows bookings. The shaded area spans the 10th to 90th percentiles of 40 simulated demand outcomes. Select a week on the chart to see its figures. The red line extends this week’s available capacity across the chart for comparison. **Service risk** counts how many simulated outcomes miss 95% service. A forecast above 95% can still carry substantial risk.

[Harbourline.roc](logic/Harbourline.roc) uses separate seeded roc-random streams for disruptions, demand samples and actual orders. Changing a plan leaves the draws unchanged. A network-wide demand shock affects all three depots and a local shock affects each lane separately. Every week starts with nine more booked pallets across the network.

## Review the investments

In **Investment**, use **Evidence** to choose a subject and **Review lens** to choose one of 29 views. A chart and its table share selection. Select a row to see the full values or use **Export SVG** to save the current comparison.

![Project scorecard with revised impact weight, project selection and the funding action](../../docs/images/business-dashboard-investment.png)

- **Priorities** ranks the four projects. Raise **Impact weight** to 90% and refrigerated trailers move ahead of the cooling retrofit. The quadrant includes scores exactly on its threshold in the upper group. Compare the scorecard, sensitivity, rank-ordered ranges and cost per pallet. Select a proposal and choose **Add to weekly plan** to stage it for approval.
- **Funding** compares $205,000 in proposals with $120,000 available. Inspect workstream shares, first and revised bids, targets, break-even volume and diesel quotes. At $28 contribution per extra pallet, trailers need 2,500 incremental pallets to recover their cost. This is a separate annual investment estimate.
- **Customer demand**, **Pilot outcomes** and **Network** use a prior pilot for context. Follow 12,000 invitations through first and repeat deliveries, inspect retention cohorts and survey responses, then compare route durations, uncertainty bands, late arrivals and service percentiles. The Sankey, alluvial and route diagrams use the same 3,100 pallet movements. These historical figures stay fixed as the simulation advances.

## Investigate a dispatch

Open **Service operations** and select Picking in **Team hand-offs**. Trace dependencies, message exchanges, service ownership and topology. In **Timeline**, switch off **Recount stock** to move dispatch from 11:10 to 09:10 UTC. This recreates one order. Use **Weekly plan** to change the operating policy. **Region breakdown** uses that plan’s depot volumes.

Use arrow keys and Enter to select diagram items. F6 and Shift+F6 move between the diagram and its table. At narrow widths the table provides the same details.

## Reconcile and export

**Finance** compares this week’s policy with a baseline that keeps prior investments and takes no additional action. Select a driver in the profit tree, comparison or ledger. **Freight recovery** models a credit in $100 steps for reporting only. **Profit bridge** reconciles the signed effects.

Choose **Selected driver only** if needed, then **Freeze for export**. The snapshot retains its values, inputs and row order when you change the live plan. Export CSV, SVG, Word, PDF, an editable Excel chart or a connected Excel diagram. The **Frozen** tab also offers an Excel preview with embedded artwork.

Try **Missing invoice** to withhold freight and profit while keeping known values visible. **Unbalanced close** blocks a new freeze until the totals agree. You can still use an earlier frozen snapshot.

## Verify

Run the native scenarios from this directory. The Python check reads the exported files independently.

```powershell
roc run windows test --target x64mingw
python tests/check_exports.py
```

Native scenarios cover the weekly controls, budget rejection, a complete winning quarter, replay, all investment views, keyboard access, narrow layouts, service tracing and exports. The app uses local workers for diagram layout and files for user-directed saves. See [dependency notices](THIRD_PARTY_LICENSES.md).

## In the platform checkout

Run `roc test tests/star/correctness.roc` from this directory to check internal platform modules alongside the dashboard logic. Run `blueprint run test-star` from the repository root for the generated campaigns. See [performance probes](tests/README.md) for report preparation and diagram layout timings.
