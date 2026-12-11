import PlotFrame
import Viz
import PlotMap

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
	choropleth : PlotMap.ChoroplethProps -> Try(Viz.Plan, Error)
	choropleth = PlotMap.choropleth
}
