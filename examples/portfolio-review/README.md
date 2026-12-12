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
5. Switch to **Investment**. Compare the requested $2.03m by workstream using area and width. **Funding indicators** shows the request, first deliveries, repeat users and June fuel price against targets. A lower price improves the result. Choose **Funding variance** and click the lower Last mile bar. Its revised request leaves $20,000 available. Select Last mile in **Underlying figures** to highlight both bids for that workstream. Export this comparison at twice the display resolution with the full category names in SVG metadata. The locker project needs 134,000 paid collections to cover $670,000 in fixed costs at a $5 contribution margin. Fuel quotes use cents per litre.
6. In **Customer demand**, trace 12,000 invitations to 3,100 deliveries. Compare cohort retention, responses, support incidents and demand per 100 invitations. The four region outlines are schematic.
7. In **Pilot outcomes**, inspect the forecast bands, study intervals, previous and pilot route times, and daily late arrivals. **Weekly locker pickups** compares two depots on the same seven-week axis and parcel scale. The cumulative distribution and quantile views use observed pilot minutes. The calendar uses UTC days.
8. In **Network**, trace 3,100 parcels from intake through depots to home or locker delivery. Switch between shipment routing, rerouted volume and depot connections. The same edge table backs all three reports.

Every chart has a keyboard-accessible list of figures. Select a row for its full values. **Export SVG** freezes the current chart as a vector file using the Windows save dialog. The example requests only `Grants.files`.

## Verification

Run the scenarios from this directory after building the host.

```powershell
roc ../../cli/windows.roc -- test --target x64mingw
roc test tests/star/correctness.roc
```

Run `blueprint run test-star` from the repository root for the generated campaign. The commands above run native scenarios and fixed expectations.

The native scenarios exercise the pointer, sliders, filters, table, all report choices, SVG saving and window resize. A pure expectation checks that every default report keeps a backing table, fits its labels and exports SVG. The roc-star campaign generates committee weights and thresholds and checks score ordering, boundary membership and coverage against a separate integer calculation. It shuffles repeated and colliding business keys and checks that every mark ID still names the same entity. It also tests projection near large offsets, across extreme domains and on reversed axes.

## Cost of preparing each view

On Windows x64 with Roc 0.1.0 and the speed profile, travel time density had the highest warm p95 among the plans at 422 µs. Including SVG, the forecast took 471 µs at p95. The scorecard allocated the most memory at 399,334 bytes per plan. Adding SVG to the forecast increased median time from 90 to 330 µs.

Run `python examples/portfolio-review/tests/probe.py` from the repository root with the native host staged. Each button first prepares a single plan, then runs five warmup batches and 61 measured batches of 32 plans. The probe changes the revision and investment weight and consumes every result in a checksum. Event only follows the same path without building a plan.

The first timing includes one entire event. Warm times and allocated bytes are per plan, calculated from batch totals. These measurements include Roc event handling and exclude painting. They use the example data on a shared development machine. See [interactive chart measurements](../../bench/charts.md) for gesture and rendering costs.

| View | First (µs) | Median (µs) | p95 (µs) | Median bytes |
| --- | ---: | ---: | ---: | ---: |
| Event only | 260.2 | 4.9 | 7.6 | 3,444 |
| Impact and readiness | 208.2 | 22.1 | 30.3 | 24,457 |
| Investment scorecard | 534.2 | 333.4 | 413.2 | 399,334 |
| Weight sensitivity | 242.3 | 44.1 | 51.5 | 35,605 |
| Alternatives in rank order | 231.1 | 43.0 | 51.2 | 35,205 |
| Cost per parcel | 230.1 | 38.9 | 61.6 | 33,523 |
| Spend by workstream | 208.7 | 41.6 | 53.8 | 31,807 |
| Funding indicators | 263.2 | 27.1 | 39.6 | 24,733 |
| Funding variance | 215.8 | 33.0 | 55.1 | 27,567 |
| Allocation by project | 258.0 | 42.1 | 68.9 | 31,807 |
| Workstream shares | 275.1 | 41.7 | 60.6 | 31,777 |
| Locker break-even | 219.5 | 19.0 | 29.5 | 15,022 |
| Diesel contract prices | 313.1 | 36.5 | 55.0 | 29,023 |
| Pilot sign-ups | 200.2 | 18.4 | 23.3 | 15,941 |
| Repeat usage | 192.1 | 18.5 | 28.6 | 22,297 |
| Customer feedback | 188.0 | 23.6 | 35.7 | 25,228 |
| Sources of support tickets | 268.5 | 19.6 | 26.8 | 22,110 |
| Demand by territory | 249.2 | 40.2 | 54.0 | 30,789 |
| Delivery forecast | 330.1 | 90.3 | 131.1 | 82,016 |
| Weekly locker pickups | 237.1 | 48.0 | 74.1 | 43,767 |
| Pilot effects | 272.9 | 22.9 | 36.9 | 17,087 |
| Travel time density | 507.1 | 335.0 | 421.8 | 89,670 |
| Individual routes | 278.7 | 111.4 | 163.4 | 78,870 |
| Travel time clusters | 280.6 | 112.8 | 137.8 | 79,014 |
| Share delivered by time | 245.6 | 59.3 | 92.8 | 31,015 |
| Service time percentiles | 240.3 | 59.7 | 92.5 | 31,021 |
| Daily late arrivals | 297.3 | 84.1 | 128.8 | 101,048 |
| Shipment routing | 522.8 | 132.9 | 195.8 | 59,987 |
| Rerouted volume | 369.4 | 134.5 | 189.9 | 59,987 |
| Depot connections | 398.5 | 71.6 | 99.5 | 30,708 |
| Delivery forecast with SVG | 583.6 | 329.5 | 471.4 | 195,512 |
