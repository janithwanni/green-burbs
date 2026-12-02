# green-burbs

A Shiny app that checks Melbourne's inner and middle suburbs against the **3-30-300 rule**. It covers the 260 localities within 25 km of the CBD. The rule comes from Konijnendijk C.C. (2023), *J For Res* 34(3):821–830, [doi:10.1007/s11676-022-01523-z](https://doi.org/10.1007/s11676-022-01523-z).

> at least 3 well-established trees in view from every home, school, and place of work, no less than a 30% tree canopy in every neighbourhood; and no more than 300 m to the nearest public green space from every residence.

## How each rule is measured

Homes are approximated by evenly spaced sample points: 5–25 per suburb, 3,914 in total.

| Rule | Measured as | Source |
|---|---|---|
| **3** trees | Trees with a crown of at least 25 m² whose top lies within 30 m of the home. This follows the Dutch method the paper cites: a 30 m buffer and a 25 m² minimum canopy area. | Meta canopy height map (about 1 m pixels), via wedge-api `/tiff/trees` |
| **30**% canopy | Share of ground under canopy at least 3 m tall, measured two ways: within 150 m of each home, and across the whole suburb | as above |
| **300** m | Walking distance on the street and path network to the nearest public green space of at least 1 ha. The paper cites the WHO 1 ha guideline. | OpenStreetMap parks, gardens and nature reserves; walks routed with [ghroute](https://github.com/janithwanni/ghroute) (GraphHopper, `foot` profile) |

How trees are found: the canopy-height tile around each home is smoothed, local height peaks of at least 3 m become treetops, and each canopy pixel is assigned to the nearest treetop in the same canopy patch to give crown sizes.

Green spaces: OSM polygons that touch (within 2 m) are merged before sizing, because OSM often splits one park into several pieces.

The app shows:

- **3-30-300:** % of homes meeting all three rules. A home meets the 30 rule when canopy within 150 m of it is 30% or more.
- **3 trees:** % of homes with 3 or more qualifying trees within 30 m.
- **30% canopy:** canopy across the whole suburb, with the 30% target marked on the legend.
- **300 m park:** % of homes within a 300 m walk of a green space of 1 ha or more.

All green spaces are always drawn on the map; darker green means 1 ha or more. Selecting a suburb shows each sample home, coloured by how many rules it meets (hover for details), and the walking route to its nearest 1 ha+ green space.

## Running the app

```r
shiny::runApp()
```

The app reads only `data/*.rds`, so it needs no Java or API access.

## Rebuilding the data

Run these scripts from the project root, in order:

| Script | Output | Notes |
|---|---|---|
| `data-raw/01_suburbs.R` | `data/suburbs.rds`, `data/points.rds` | Reads Vicmap localities from `election-map/data/raw/localities.geojson` and places the sample homes. |
| `data-raw/02_osm.R` | `data/parks.rds`, `cache/gh-melbourne/` | Downloads the BBBike Melbourne OSM extract (about 90 MB), merges green spaces, and builds the walking graph (about 1 minute). |
| `data-raw/03_tree_cover.R` | `data/tree_cover.rds`, `data/point_trees.rds` | Fetches one 300 m tile per home (about 3,900 requests, roughly 1.5 hours the first time). Tiles are cached in `cache/trees/`; if a run stops, rerun to resume. Tree detection then takes about 2 minutes. |
| `data-raw/04_park_walk.R` | `data/park_walk.rds`, `data/park_routes.rds` | Routes each home to its 5 nearest 1 ha+ green spaces and keeps the shortest walk (about 2 minutes). |
| `data-raw/05_combine.R` | `data/green_suburbs.rds`, `data/homes.rds`, `data/parks_ll.rds` | Scores each home and suburb against the three rules. |

To use the data collection API, set `WEDGE_API_URL` (see `.Renviron.example`).

## Caveats

- **Homes are sample points.** They are evenly spaced, not real addresses, so some fall in parks or industrial land.
- **Trees "in view" means trees nearby.** "3 trees" counts trees within 30 m; it does not check line of sight from windows. The paper notes this part is the hardest to measure. Detecting trees from a 1 m canopy model can merge crowns that touch, or split one wide crown in two.
- **Partial tiles.** wedge-api only fills the first Meta source tile when a square crosses a tile border. This affects 52 tiles along 144.84375° E. Those homes are excluded from the "3" count (64 homes) and the local "30" measure (52 homes).
- **Walks start at the street network.** Each walk is measured from where a home snaps onto the network to the edge of the green space. A home inside a green space counts as 0 m.
- **Edge of the OSM extract.** The extract ends at 144.68° E, so Hoppers Crossing and Truganina may be missing a few parks near their western edges.
- **OSM park data.** Many parks have no name and appear as "Unnamed park". Whether a garden or reserve is actually public isn't checked.
- **ghroute bug.** `ghroute::route()` fails the whole batch if any single route fails ("Connection between locations not found"), because `getAllPoints()`, `getDistances()` and `getTimes()` throw on errored responses. `route_batch()` in `R/walk.R` avoids this by reading each successful route directly from the Java router.
