import PlotFrame
import Viz
import PlotMap
import PlotRisk
import PlotLifecycle

## Quantitative plans for Viz.view, table inspection and vector export.
## Pass each constructor a frame and keyed observations. All dimensions use DIPs.
## The plan contains semantic rows even when labels do not fit.
Plots := [].{

	## A plot problem names the affected observation or field.
	Error : PlotFrame.Error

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
}
