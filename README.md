# green-burbs

A Shiny app that checks Melbourne's inner and middle suburbs against the **3-30-300 rule**. It covers the 260 localities within 25 km of the CBD. The rule comes from Konijnendijk C.C. (2023), *J For Res* 34(3):821–830, [doi:10.1007/s11676-022-01523-z](https://doi.org/10.1007/s11676-022-01523-z).

> at least 3 well-established trees in view from every home, school, and place of work, no less than a 30% tree canopy in every neighbourhood; and no more than 300 m to the nearest public green space from every residence.

## How each rule is measured

Homes are approximated by evenly spaced sample points. The number is a **sampling control** in [`R/config.R`](R/config.R) (`HOMES_PER_KM2`, `MIN_HOMES`, `MAX_HOMES`). The defaults (6 per km², 20–400 per suburb) give 11,467 homes; the original build used 3 per km², 5–25 per suburb, which gave 3,914 homes.

**Every choice behind the numbers (what was chosen, the alternatives, and why) is documented in [docs/METHODS.md](docs/METHODS.md).**

| Rule | Measured as | Source |
|---|---|---|
| **3** trees | Trees with a crown of at least 25 m² whose top lies within 30 m of the home. This follows the Dutch method the paper cites: a 30 m buffer and a 25 m² minimum canopy area. | Meta canopy height map (about 1 m pixels), via wedge-api `/tiff/trees` |
| **30**% canopy | Share of ground under canopy at least 3 m tall, measured two ways: within 150 m of each home, and across the whole suburb | as above |
| **300** m | Walking distance on the street and path network to the nearest **entrance** of a public green space of at least 1 ha. The paper cites the WHO 1 ha guideline. Each home is routed to every entrance within 1 km (widened to 2.5 km, then 6 km, if needed), and the shortest walk wins. | OpenStreetMap parks, gardens, nature reserves, gates and paths; walks routed with [ghroute](https://github.com/janithwanni/ghroute) (GraphHopper, `foot` profile) |

How trees are found: the canopy-height tile around each home is smoothed, local height peaks of at least 3 m become treetops, and each canopy pixel is assigned to the nearest treetop in the same canopy patch to give crown sizes.

Green spaces: OSM polygons that touch (within 2 m) are merged before sizing, because OSM often splits one park into several pieces.

Park entrances are mapped gates or entrance nodes on the park's edge, and points where a footpath, track or street crosses or ends at the edge. A park with neither falls back to open street frontage, or to points on its edge if no path or street reaches it. Walks end at entrances because the nearest point on a park's edge is often behind a fence, creek or row of houses; in the original build, 16% of routes stopped more than 20 m from the edge point they were drawn to. See [docs/METHODS.md](docs/METHODS.md#3-where-a-walk-ends-park-entrances-not-the-nearest-edge).

The app shows:

- **3-30-300:** % of homes meeting all three rules. A home meets the 30 rule when canopy within 150 m of it is 30% or more.
- **3 trees:** % of homes with 3 or more qualifying trees within 30 m.
- **30% canopy:** canopy across the whole suburb, with the 30% target marked on the legend.
- **300 m park:** % of homes within a 300 m walk of an entrance to a green space of 1 ha or more.

All green spaces are always drawn on the map; darker green means 1 ha or more. Selecting a suburb shows each sample home, coloured by how many rules it meets (hover for details), the walking route to its nearest 1 ha+ green space entrance, and the entrances of those parks.

**Showing the choices.** Click a home to see how its walk was chosen: the search radius, every green space it was routed to with their entrances (coloured by type), the walks to its 3 closest parks, and a table ranking the candidates by walk and straight-line distance. The front panel's **How it was measured** section lists the settings the data was built with, and the routing checks.

## Running the app

```r
shiny::runApp()
```

The app reads only `data/*.rds`, so it needs no Java or API access.

## Rebuilding the data

Run everything from the project root with `Rscript data-raw/run_all.R`, or run the scripts one at a time, in order. Any setting marked `[env]` in `R/config.R` can be overridden for one run, e.g. `GB_HOMES_PER_KM2=8 Rscript data-raw/run_all.R`.

| Script | Output | Notes |
|---|---|---|
| `data-raw/01_suburbs.R` | `data/suburbs.rds`, `data/points.rds` | Reads Vicmap localities from `election-map/data/raw/localities.geojson` and places the sample homes, using the sampling controls. |
| `data-raw/02_osm.R` | `data/parks.rds`, `data/entrances.rds`, `cache/gh-melbourne/` | Downloads the BBBike Melbourne OSM extract (about 90 MB), merges green spaces, finds their entrances (about 1 minute), and builds the walking graph. |
| `data-raw/03_tree_cover.R` | `data/tree_cover.rds`, `data/point_trees.rds` | Fetches one 300 m tile per home (about 1.4 s each the first time; about 4.5 hours for 11,467 homes). Tiles are cached in `cache/trees/` by location, so a rerun, or a rerun with more homes, only fetches the missing ones. Tree detection then takes a few minutes. |
| `data-raw/04_park_walk.R` | `data/walk_homes.rds`, `data/walk_choices.rds`, `data/walk_routes.rds` | Routes each home to every 1 ha+ green space entrance in range, keeps the shortest walk, and records the alternatives (about 1 minute for 3,914 homes, 2.5 for 11,467). |
| `data-raw/05_combine.R` | `data/green_suburbs.rds`, `data/homes.rds`, `data/parks_ll.rds`, `data/entrances_ll.rds`, `data/settings.rds` | Scores each home and suburb against the three rules and records the settings used. |

Step 3 needs the canopy API for homes that don't have a cached tile yet: set `WEDGE_API_URL` (see `.Renviron.example`). Without it, step 3 stops and reports how many homes need a tile; set `GB_ALLOW_MISSING_TREES=1` to continue with those homes' 3 and 30 measures missing.

## Caveats

- **Homes are sample points.** They are evenly spaced, not real addresses, so some fall in parks or industrial land.
- **Trees "in view" means trees nearby.** "3 trees" counts trees within 30 m; it does not check line of sight from windows. The paper notes this part is the hardest to measure. Detecting trees from a 1 m canopy model can merge crowns that touch, or split one wide crown in two.
- **Partial tiles.** wedge-api only fills the first Meta source tile when a square crosses a tile border. This affects 52 tiles along 144.84375° E. Those homes are excluded from the "3" count (64 homes) and the local "30" measure (52 homes).
- **Walks start at the street network.** Each walk is measured from where a home snaps onto the network to the park entrance. A home inside a green space counts as 0 m. The off-network legs are drawn dashed and not counted.
- **Entrances depend on OSM.** A missing path or gate in OSM is a missing entrance. Street frontage counts only for parks with no mapped gate or path (set `GB_ALWAYS_USE_FRONTAGE=1` to count it everywhere).
- **Edge of the OSM extract.** The extract ends at 144.68° E, so Hoppers Crossing and Truganina may be missing a few parks near their western edges.
- **OSM park data.** Many parks have no name and appear as "Unnamed park". Whether a garden or reserve is actually public isn't checked.
- **ghroute bug.** `ghroute::route()` fails the whole batch if any single route fails ("Connection between locations not found"), because `getAllPoints()`, `getDistances()` and `getTimes()` throw on errored responses. `route_batch()` in `R/walk.R` avoids this by reading each successful route directly from the Java router.
