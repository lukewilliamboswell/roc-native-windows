# Portfolio Review

Use a regional courier's investment review to compare six proposals against a quarter of synthetic pilot data. Start the app from the repository root.

```powershell
blueprint run example -- portfolio-review
```

## Work through the decision

1. In **Priorities**, select Parcel lockers in the diagram. Its business key selects the row and displays the project owner. At equal weights, the Route planner leads with 79 points.
2. Set **Impact weight** to 90. Parcel lockers now leads with 85.2 points. Selection follows the project through the reorder. Choose **Prepare first** to keep high-impact, low-readiness proposals. A value exactly on the threshold belongs to the upper group.
3. Open **Investment scorecard** to rank costs within the filtered proposals. The target stays outside the ranks. Bar widths show impact. Each quarter of the readiness symbol represents 25 points, rounded to the nearest level. The trend spans five weighting choices. Then open **Weight sensitivity**. The bars show the score change when the impact weight moves down or up by 20 percentage points, clamped to 0–100. The tornado sorts by absolute swing. **Alternatives in rank order** preserves committee order.
4. Choose **Cost per parcel**. Each proposal's width represents thousands of annual parcels. The signed height is its investment in thousands of dollars divided by this volume. A dashed reference marks $2 per parcel.
5. Switch to **Investment**. Compare the requested $2.03m by workstream using area and width. **Funding indicators** shows the request, first deliveries, repeat users and June fuel price against targets. A lower price improves the result. Choose **Funding variance** and click the lower Last mile bar. Its revised request leaves $20,000 available. Select the collection row to highlight both bids. Export this comparison at twice the display resolution with the full category names in SVG metadata. The locker project needs 134,000 paid collections to cover $670,000 in fixed costs at a $5 contribution margin. Fuel quotes use cents per litre.
6. In **Customer demand**, trace 12,000 invitations to 3,100 deliveries. Compare cohort retention, responses, support incidents and demand per 100 invitations. The four region outlines are schematic.
7. In **Pilot outcomes**, inspect the forecast bands, study intervals, previous and pilot route times, and daily late arrivals. **Weekly locker pickups** compares two depots on the same seven-week axis and parcel scale. The CDF and quantile views use observed pilot minutes. The calendar uses UTC days.
8. In **Network**, trace 3,100 parcels from intake through depots to home or locker delivery. Switch between shipment routing, rerouted volume and depot connections. The same edge table backs all three reports.

Every chart has a keyboard-accessible list of figures. Select a row for its full values. **Export SVG** freezes the current chart as a vector file using the Windows save dialog. The example requests only `Grants.files`.

## Verification

Run the scenarios from this directory after building the host.

```powershell
roc ../../cli/windows.roc -- test --target x64mingw
roc test tests/star/correctness.roc
```

The native scenarios exercise the pointer, sliders, filters, table, all report choices, SVG saving and window resize. A pure expectation checks that every default report keeps a backing table, fits its labels and exports SVG. The roc-star campaign generates committee weights and thresholds and checks score ordering, boundary membership and coverage against a separate integer calculation. It shuffles repeated and colliding business keys and checks that every mark ID still names the same entity. It also tests projection near large offsets, across extreme domains and on reversed axes.
