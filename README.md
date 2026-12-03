# green-burbs

A Shiny app that checks the inner and middle suburbs of **Melbourne** and **Brisbane** against the **3-30-300 rule**. Each city covers the localities within 25 km of its CBD: 260 in Melbourne and 256 in Brisbane. A switch at the top of the panel picks the city. The rule comes from Konijnendijk C.C. (2023), *J For Res* 34(3):821–830, [doi:10.1007/s11676-022-01523-z](https://doi.org/10.1007/s11676-022-01523-z).

> at least 3 well-established trees in view from every home, school, and place of work, no less than a 30% tree canopy in every neighbourhood; and no more than 300 m to the nearest public green space from every residence.

## How each rule is measured

**Homes are real addresses.** Every home is an address point (Vicmap Address in Victoria, Property address Queensland in Queensland): current and primary, with a house number, a unit type that can be a dwelling, and inside a 2021 mesh block where the Census counted dwellings. Shops, offices, car spaces, schools and parks are left out, and so are duplicate addresses and the base address of a unit block. Homes that share a point (units in one building) share their measures, and every suburb percentage counts homes, not points.

**Every choice behind the numbers (what was chosen, the alternatives, and why) is documented in [docs/METHODS.md](docs/METHODS.md). How the move from sample points to real addresses was made, step by step, is in [docs/BUILD_LOG.md](docs/BUILD_LOG.md).**

| Rule | Measured as | Source |
|---|---|---|
| **3** trees | Trees with a crown of at least 25 m² whose top lies within 30 m of the home. This follows the Dutch method the paper cites: a 30 m buffer and a 25 m² minimum canopy area. | Meta canopy height map v2 (about 1 m pixels), via wedge-api `/tiff/trees`, fetched once per city as a mosaic of tiles (505 in Melbourne, 1,651 smaller ones in Brisbane) |
| **30**% canopy | Share of ground under canopy at least 3 m tall, measured two ways: within 150 m of each home, and across the whole suburb | as above |
| **300** m | Walking distance on the street and path network to the nearest **entrance** of a public green space of at least 1 ha. The paper cites the WHO 1 ha guideline. One shortest-path search, started from every entrance at once, gives every home its shortest walk to any entrance. | OpenStreetMap parks, gardens, nature reserves, gates, paths and streets; searched with igraph, and checked against GraphHopper ([ghroute](https://github.com/janithwanni/ghroute)) on a sample |

How trees are found: the canopy heights are smoothed, local height peaks of at least 3 m become treetops, and each canopy pixel is assigned to the nearest treetop in the same canopy patch to give crown sizes.

Green spaces: OSM polygons that touch (within 2 m) are merged before sizing, because OSM often splits one park into several pieces.

Park entrances are mapped gates or entrance nodes on the park's edge, and points where a footpath, track or street crosses or ends at the edge. A park with neither falls back to open street frontage, or to points on its edge if no path or street reaches it. Walks end at entrances because the nearest point on a park's edge is often behind a fence, creek or row of houses. See [docs/METHODS.md](docs/METHODS.md#3-where-a-walk-ends-park-entrances-not-the-nearest-edge).

The app shows:

- **3-30-300:** % of homes meeting all three rules. A home meets the 30 rule when canopy within 150 m of it is 30% or more.
- **3 trees:** % of homes with 3 or more qualifying trees within 30 m.
- **30% canopy:** canopy across the whole suburb.
- **300 m park:** % of homes within a 300 m walk of an entrance to a green space of 1 ha or more.

**Colours.** Suburbs are coloured in steps, not a smooth gradient, and each rule's map is split at its pass line: **red** suburbs miss the rule, **blue** ones meet it, and darker is further from the line. The line is 30% for canopy, and 50% of homes for 3 trees and 300 m, because a suburb gets its tick when the typical home meets the rule. The 3-30-300 map has no pass line (few suburbs come close), so it uses one blue scale. The legend labels every step and marks the line.

All green spaces are always drawn on the map; darker green means 1 ha or more. Selecting a suburb shows:

- **Every home as a house icon.** On the 3-30-300 map, its colour is how many rules the home meets (red 0 to blue 3); on a single rule's map, blue if it meets that rule and red if not. Hover a home for details.
- **All of the suburb's trees.** The canopy at least 3 m tall is drawn as green polygons, outlined from the canopy-height raster downloaded from wedge-api. Every tree with a crown of 25 m² or more gets a tree icon from zoom 14 (street level).
- **When it's ready.** A suburb's trees take 2 to 12 s to build the first time it is opened, and are then kept for every session. Parks fade while a suburb is selected, so the canopy inside them shows.

**Showing the choices.** Click a home to see how its walk was chosen: every green space within reach with its entrances (coloured by type), the walks to its 3 closest parks, and a table ranking the candidates by walk and straight-line distance. A **Show trees & canopy** link switches the same panel and map to the actual canopy polygons: light green is every canopy pixel at least 3 m tall, dark green is a counted crown (25 m² or more), grey is a smaller crown that did not count, and the first 3 counted trees are numbered. The blue circle is the 30 m tree-search area; the amber circle is the 150 m area behind the 30% canopy value. The tree table lists distance, height and crown area for each top within 30 m, and the panel explains how the count and the canopy share are measured. The front panel's **How it was measured** section lists the settings the data was built with, how many addresses each home filter kept, and the routing checks.

## Running the app

```r
shiny::runApp()
```

The app reads `data/<city>/*.rds` for every city that has been built, plus `R/route_app.R`, `R/config.R` and `R/trees.R`. A city's data is loaded the first time it is chosen (about 6 s for Melbourne) and then shared by every session. It needs `igraph` to route a clicked home, and `terra`, `httr2` and `spatstat.geom` to draw its trees. The tree view reads the city's cached canopy mosaic (`cache/canopy/mosaic_<city>.vrt`) when it exists; otherwise it fetches one 300 m tile from wedge-api (or, within 300 m of a Meta source-tile border, the 2 km mosaic tiles around the home, since wedge-api fills only one source tile per request), which needs `WEDGE_API_URL` set (see `.Renviron.example`). It also reads `cache/<city>/treetops.rds` (26 MB for Melbourne) for the full-build tree positions, which keeps its count identical to the rule value; without that cache it falls back to detecting trees in the local crop, which can differ by one. Without a mosaic or API URL, the rule values still load, but the tree view shows a warning instead of polygons. Both caches are not committed, so a deployment needs them uploaded or the API URL set.

## Rebuilding the data

Each city is built separately. Run everything from the project root, choosing the city with `GB_REGION` (default `melbourne`):

```sh
GB_REGION=melbourne Rscript data-raw/run_all.R
GB_REGION=brisbane Rscript data-raw/run_all.R
```

Or run the scripts one at a time, in order. Each city writes `data/<city>/` and `cache/<city>/`; the canopy tiles (`cache/canopy/`), the tree cache per tile (`cache/treetops/`) and the ABS Census counts (`cache/abs/`) are shared. The cities are defined in `REGIONS` in `R/config.R`. Any setting marked `[env]` in `R/config.R` can be overridden for one run, e.g. `GB_ALWAYS_USE_FRONTAGE=1 Rscript data-raw/run_all.R`.

The table gives Melbourne's numbers; Brisbane's are in [docs/METHODS.md §6](docs/METHODS.md#6-checks).

| Script | Output | Notes |
|---|---|---|
| `data-raw/01_homes.R` | `data/<city>/suburbs.rds`, `cache/<city>/points.rds`, `cache/<city>/home_addresses.rds` | Melbourne reads Vicmap localities from `election-map/data/raw/localities.geojson`; Brisbane downloads Queensland locality boundaries. Downloads the addresses in small cells (Melbourne: Vicmap Address, 467 cells, about 45 minutes the first time; Brisbane: Property address Queensland, 461 cells, about 10 minutes; cached in `cache/<city>/addresses/`), and the ABS 2021 mesh blocks and Census dwelling counts. It keeps the addresses that are homes (1,479,801) and groups homes at the same point (1,065,027 points). About 2 minutes once downloaded. |
| `data-raw/02_osm.R` | `data/<city>/parks.rds`, `data/<city>/entrances.rds`, `cache/<city>/walk_network.rds` | Downloads the city's BBBike OSM extract (Melbourne about 90 MB, Brisbane about 50 MB), merges green spaces, finds their entrances (about 1 minute), and builds the walking network (about 30 s). |
| `data-raw/03_tree_cover.R` | `cache/<city>/point_trees.rds`, `data/<city>/tree_cover.rds` | Fetches the canopy mosaic tiles (Melbourne: 505 zoom-14 tiles; Brisbane: 1,651 zoom-15 tiles, because wedge-api caps a request's half-width at 1 km; cached in `cache/canopy/`). wedge-api rate-limits requests, so a first download can take an hour or more. It then finds every tree in every tile (about 13 minutes with 4 workers; cached in `cache/treetops/`), and measures trees and canopy for every home and suburb (about 2.5 minutes). |
| `data-raw/04_park_walk.R` | `cache/<city>/walk_homes.rds`, `data/<city>/entrances.rds`, `data/<city>/walk_network.rds` | Finds every home's walk to the nearest 1 ha+ green space entrance in one search (30 s). If ghroute is installed, it routes 2,000 random homes with GraphHopper as a check (its graph is built in `cache/<city>/gh/` the first time). It saves the network for the app. |
| `data-raw/05_combine.R` | `data/<city>/green_suburbs.rds`, `homes.rds`, `parks_ll.rds`, `entrances_ll.rds`, `settings.rds` | Scores each home and suburb against the three rules and records the settings used. |

Step 3 needs the canopy API for tiles that aren't cached yet: set `WEDGE_API_URL` (see `.Renviron.example`). Without it, step 3 stops and reports how many tiles are missing. Tiles are fetched one request at a time, because wedge-api slows sharply under parallel requests. To see a city before its canopy download finishes, run step 3 with `GB_ALLOW_MISSING_TREES=1`. It uses only the tiles already downloaded, leaves homes and suburbs without full tree data blank (grey in the app, with a notice), and is rerun without the flag once the download is complete.

## Caveats

- **Addresses are not all homes.** The filters remove shops, offices, car spaces and non-residential mesh blocks, but a base address in a mixed-use block (a shop with flats above, say) is kept, and a dwelling with no address in the state's address data is missed. Each suburb's home count is shown next to the 2021 Census dwelling count.
- **Trees "in view" means trees nearby.** "3 trees" counts trees within 30 m; it does not check line of sight from windows. The paper notes this part is the hardest to measure. Detecting trees from a 1 m canopy model can merge crowns that touch, or split one wide crown in two. The home tree view takes its tree positions from the full-build treetop cache, so its count matches the rule; the crown polygons are cut from a 300 m canopy crop, so a polygon edge near the crop boundary can differ slightly from the full-tile crown. Without the treetop cache the view falls back to local detection and the panel says when the count differs.
- **Walks start at the street network.** Each walk is measured from where a home joins the path network to the park entrance; that first leg is drawn dashed and not counted. The leg from the network to an entrance is counted. A home inside a green space counts as 0 m.
- **Entrances depend on OSM.** A missing path or gate in OSM is a missing entrance. Street frontage counts only for parks with no mapped gate or path (set `GB_ALWAYS_USE_FRONTAGE=1` to count it everywhere).
- **Edge of the OSM extract (Melbourne).** The Melbourne extract ends at 144.68° E, so Hoppers Crossing and Truganina may be missing a few parks near their western edges. The Brisbane extract covers all its suburbs.
- **OSM park data.** Many parks have no name and appear as "Unnamed park". Whether a garden or reserve is actually public isn't checked.
- **ghroute bug.** `ghroute::route()` fails the whole batch if any single route fails ("Connection between locations not found"), because `getAllPoints()`, `getDistances()` and `getTimes()` throw on errored responses. `route_batch()` in `R/walk.R`, used for the GraphHopper check, avoids this by reading each successful route directly from the Java router.
