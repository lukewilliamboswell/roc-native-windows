import PlotFrame
import Signals
import TeaUi
import Viz
import PlotMap
import PlotRisk
import PlotLifecycle
import PlotMarket
import PlotDistribution
import PlotTrend
import PlotFlow
import Scorecards

## Quantitative plans for Viz.view, table inspection and vector export.
##
## **When to use:** Compare scenarios, distributions, time series or market shares.
## **Where to start:** Choose a constructor such as `Plots.tornado` and pass a
## frame and keyed observations. All dimensions use DIPs.
## The plan contains semantic rows even when labels do not fit.
Plots := [].{

	## A plot problem names the affected observation or field.
	Error : PlotFrame.Error

	## Signal-context display properties for [Plots.signals_view].
	Props(ctx) : Viz.Props(ctx)

	## TEA display properties for [Plots.tea_view].
	TeaProps(msg) : Viz.TeaProps(msg)

	## Render a quantitative plot plan inside a Signals UI view.
	signals_view : Props(ctx) -> Signals.Elem(ctx)
	signals_view = Viz.signals_view

	## Render a quantitative plot plan inside a TEA `view`.
	tea_view : Viz.Plan, TeaProps(msg) -> TeaUi.View(msg)
	tea_view = Viz.tea_view

	## Title, dimensions, locale and snapshot revision for all plot families.
	Frame : PlotFrame.Frame

	## One simple polygon and an observation in a shared, downward-positive coordinate system.
	Region : PlotMap.Region

	## Up to four ascending inclusive cut points, labels, insets in DIPs and optional per-capita rates.
	ChoroplethProps : PlotMap.ChoroplethProps

	## Shade supplied polygons by class. Include a population to compare rates and scale optional symbols by area.
	choropleth : ChoroplethProps -> Try(Viz.Plan, Error)
	choropleth = PlotMap.choropleth

	## Options used by tornado and scenario_ranges.
	SensitivityProps : PlotRisk.SensitivityProps

	## Options used by forest.
	ForestProps : PlotRisk.ForestProps

	## Options used by break_even.
	BreakEvenProps : PlotRisk.BreakEvenProps

	## Options used by candles.
	CandleProps : PlotRisk.CandleProps

	## Results of changing one driver to its low and high input.
	Scenario : PlotRisk.Scenario

	## Rank scenarios by absolute swing around the baseline. Supply one changed input per scenario.
	tornado : SensitivityProps -> Try(Viz.Plan, Error)
	tornado = PlotRisk.tornado

	## Show the same low and high alternatives in presentation order.
	scenario_ranges : SensitivityProps -> Try(Viz.Plan, Error)
	scenario_ranges = PlotRisk.scenario_ranges

	## Display confidence intervals around estimates. Marker area represents sample size.
	forest : ForestProps -> Try(Viz.Plan, Error)
	forest = PlotRisk.forest

	## Find where sales cover fixed and unit costs within the available capacity.
	break_even : BreakEvenProps -> Try(Viz.Plan, Error)
	break_even = PlotRisk.break_even

	## Plot ordered trading sessions with open and close ticks on each candle.
	candles : CandleProps -> Try(Viz.Plan, Error)
	candles = PlotRisk.candles

	## Options used by funnel.
	FunnelProps : PlotLifecycle.FunnelProps

	## Options used by retention.
	RetentionProps : PlotLifecycle.RetentionProps

	## Options used by survey.
	SurveyProps : PlotLifecycle.SurveyProps

	## Options used by pareto.
	ParetoProps : PlotLifecycle.ParetoProps

	## A keyed stage, or a category in a Pareto plot.
	Stage : PlotLifecycle.Stage

	## A cohort has its own denominator.
	Cohort : PlotLifecycle.Cohort

	## Observed count, missing value, withheld result or future period.
	Retained : PlotLifecycle.Retained

	## Counts in this question belong to disjoint response groups.
	SurveyQuestion : PlotLifecycle.SurveyQuestion

	## Compare nested stage counts with the starting population and previous stage.
	funnel : FunnelProps -> Try(Viz.Plan, Error)
	funnel = PlotLifecycle.funnel

	## Show return rates by cohort, including censored future periods and suppressed observations.
	retention : RetentionProps -> Try(Viz.Plan, Error)
	retention = PlotLifecycle.retention

	## Diverging bars centered on neutral answers. The denominator excludes nonresponses.
	survey : SurveyProps -> Try(Viz.Plan, Error)
	survey = PlotLifecycle.survey

	## Rank causes by count and track their cumulative share.
	pareto : ParetoProps -> Try(Viz.Plan, Error)
	pareto = PlotLifecycle.pareto

	## Options used by marimekko and treemap and nested_shares.
	MixProps : PlotMarket.MixProps

	## Options used by cost_curve.
	CostCurveProps : PlotMarket.CostCurveProps

	## Parts have stable keys and nonnegative volumes.
	Share : PlotMarket.Share

	## Each segment has an independent volume. The parts must reconcile to that volume.
	Segment : PlotMarket.Segment

	## The area under a cost block equals its total cost.
	Cost : PlotMarket.Cost

	## Encode segment volume as width and part volume as area.
	marimekko : MixProps -> Try(Viz.Plan, Error)
	marimekko = PlotMarket.marimekko

	## Partition the chart into nested rectangular territories in input order.
	treemap : MixProps -> Try(Viz.Plan, Error)
	treemap = PlotMarket.treemap

	## Compare the width of each parent with its constituent parts.
	nested_shares : MixProps -> Try(Viz.Plan, Error)
	nested_shares = PlotMarket.nested_shares

	## Order by signed unit cost. Use volume on the x axis, including an optional price line.
	cost_curve : CostCurveProps -> Try(Viz.Plan, Error)
	cost_curve = PlotMarket.cost_curve

	## Options used by violin and strip and beeswarm.
	SampleProps : PlotDistribution.SampleProps

	## Options used by cumulative and quantile.
	EmpiricalProps : PlotDistribution.EmpiricalProps

	## Options used by calendar.
	CalendarProps : PlotDistribution.CalendarProps

	## One measured value with an ID unique across groups.
	Observation : PlotDistribution.Observation

	## Observations on a common scale.
	Sample : PlotDistribution.Sample

	## Days since 1970-01-01 UTC, from year 1 to 9999 inclusive.
	CalendarDay : PlotDistribution.CalendarDay

	## Show density computed from a compact kernel at 65 positions and centered on each group.
	violin : SampleProps -> Try(Viz.Plan, Error)
	violin = PlotDistribution.violin

	## Stagger observations within their group.
	strip : SampleProps -> Try(Viz.Plan, Error)
	strip = PlotDistribution.strip

	## Keep observations disjoint. Crowded points stay available in the table.
	beeswarm : SampleProps -> Try(Viz.Plan, Error)
	beeswarm = PlotDistribution.beeswarm

	## Draw the empirical CDF, counting ties together.
	cumulative : EmpiricalProps -> Try(Viz.Plan, Error)
	cumulative = PlotDistribution.cumulative

	## Draw empirical quantiles with equal probability per observation.
	quantile : EmpiricalProps -> Try(Viz.Plan, Error)
	quantile = PlotDistribution.quantile

	## Arrange observations by UTC week and weekday.
	calendar : CalendarProps -> Try(Viz.Plan, Error)
	calendar = PlotDistribution.calendar

	## Options used by trend.
	TrendProps : PlotTrend.TrendProps

	## A pair of numeric limits with low no greater than high.
	Interval : PlotTrend.Interval

	## Numeric position, display label and observed, projected or unavailable amount.
	Period : PlotTrend.Period

	## One panel with periods in strictly increasing order.
	Series : PlotTrend.Series

	## Show actuals, interval fans, control limits, reference windows and events. Multiple panels share domains.
	trend : TrendProps -> Try(Viz.Plan, Error)
	trend = PlotTrend.trend

	## Options used by sankey and alluvial.
	FlowProps : PlotFlow.FlowProps

	## Options used by flow_map.
	FlowMapProps : PlotFlow.FlowMapProps

	## An endpoint or transfer at an ordinal stage, numbered from zero.
	Junction : PlotFlow.Junction

	## A directed edge with a positive amount in the chosen base unit.
	Transfer : PlotFlow.Transfer

	## Draw adjacent-stage flows. Use gain, loss or residual nodes to account for differences.
	sankey : FlowProps -> Try(Viz.Plan, Error)
	sankey = PlotFlow.sankey

	## Compare adjacent categorical strata with the same total population.
	alluvial : FlowProps -> Try(Viz.Plan, Error)
	alluvial = PlotFlow.alluvial

	## Plot a directed supply or transfer network at projected coordinates.
	flow_map : FlowMapProps -> Try(Viz.Plan, Error)
	flow_map = PlotFlow.flow_map

	## Options used by scorecard.
	ScorecardProps : Scorecards.ScorecardProps

	## Options used by kpi_strip.
	KpiProps : Scorecards.KpiProps

	## Options used by small_multiples.
	MultipleProps : Scorecards.MultipleProps

	## A measurement, reason for absence or a suppressed value.
	Amount : Scorecards.Amount

	## Whether a higher or lower value is preferable.
	Direction : Scorecards.Direction

	## Each independently scaled column has a unit and display convention.
	Measure : Scorecards.Measure

	## One value or ordered history identified by measure key.
	Reading : Scorecards.Reading

	## A peer or benchmark with one reading for each column.
	Participant : Scorecards.Participant

	## An indicator and its reference value.
	Kpi : Scorecards.Kpi

	## Series with explicit dimension and calendar identifiers.
	Panel : Scorecards.Panel

	## Align magnitudes, peer ranks, ratings and gaps in trends with fixed benchmark rows.
	scorecard : ScorecardProps -> Try(Viz.Plan, Error)
	scorecard = Scorecards.scorecard

	## Compare current values with targets using each measure’s direction and units.
	kpi_strip : KpiProps -> Try(Viz.Plan, Error)
	kpi_strip = Scorecards.kpi_strip

	## Validate unit and calendar compatibility before sharing domains across panels.
	small_multiples : MultipleProps -> Try(Viz.Plan, Error)
	small_multiples = Scorecards.small_multiples
}
