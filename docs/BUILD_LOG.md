# Build log: from sample points to real addresses

This log records how the move from sample points to real home addresses was made: what was tried, what was found along the way, and what was decided. It is in the order the work was done. The resulting method is described in [METHODS.md](METHODS.md). This log explains how that method came about.

## Starting point

Homes were evenly spaced sample points: a grid over each suburb, 3,914 points in the build in `data/` and 11,467 with the newer defaults. Each point had:

- one 300 m canopy tile from wedge-api, for its trees and neighbourhood canopy (about 1.4 s per tile)
- GraphHopper walks to every 1 ha+ green space entrance within 1 km, widened to 2.5 km or 6 km if needed (median 41 routes per point)

The task was to use the actual homes, from [Vicmap Address](https://www.land.vic.gov.au/maps-and-spatial/spatial-data/vicmap-catalogue/vicmap-address), instead.

## 1. Getting Vicmap Address

**Source.** Vicmap Address is published as a public ArcGIS feature service ([item 944561c665db48a8b0df5ca0d965d3fd](https://vicmap-data.maps.arcgis.com/home/item.html?id=944561c665db48a8b0df5ca0d965d3fd)) with 4,235,885 address points for Victoria. The service returns at most 2,000 records per request. It was chosen over the Vicmap data portal download, which needs an order and an email address, so the pipeline can fetch the data itself.

**Problems found, and what was done:**

| Problem | What was done |
|---|---|
| A query over the whole study area timed out (no response after 55 s). A count over one 2 km box returned in 2 s. | Download in a grid of 0.02° cells (467 cells). Each cell is cached in `cache/vicmap_address/`, so an interrupted download resumes. |
| Filtering on `locality_name` took about 40 s per query, so the field is probably not indexed. | Query by location (envelope) instead of by suburb name. |
| Paging with `resultOffset` failed at offsets of 50,000 or more, and one CBD cell holds 52,450 addresses. | Page on `OBJECTID > last seen`, ordered by `OBJECTID`. This never needs an offset. |
| Downloading cells in forked R workers (`parallel::mclapply`) crashed: the forked processes segfaulted when loading curl. | Run requests concurrently with `httr2::req_perform_parallel()`, with several cells active at once, each one page per round. |
| The service handles concurrent requests one after another (6 at once took 16 s; one alone took 1 s), so concurrency helps little. | Accepted. The first full download takes about 45 minutes, and reruns use the cache. |

## 2. Which addresses are homes

Looking at the first 710,000 addresses downloaded showed what an address is in Vicmap:

- **Every unit is an address.** One CBD cell had 52,450 addresses at only 3,438 distinct points: apartments share their building's point.
- **Not every address is a dwelling.** That CBD cell held 6,106 car spaces, 1,743 storage cages, 1,733 suites (offices) and 1,337 shops, alongside 28,809 units.
- **A unit development also has a base address.** For example, `427 BEACH ROAD BEAUMARIS` sits alongside `1/427` to `6/427`. Counting it would add a home that doesn't exist.
- **Some addresses appear twice.** There were 73,375 repeated address strings, each with two property records, usually at the same point or a few metres apart.
- **Some are not addresses of a building.** Class `MISCELLANEOUS` points are mostly bare road names (`BEACH ROAD BEAUMARIS`) for reserves and foreshores. Status `PROPOSED` addresses are not built yet.
- **The `mesh_block` attribute is not reliable for 2021.** 15% of the codes are not 2021 ABS mesh block codes.

Decisions (details and the counts removed at each step are in [METHODS.md §1](METHODS.md#1-homes-every-address)):

1. Keep approved addresses with a house number and road name (`property_status = A`, `address_class = S`).
2. Drop unit types that are never a dwelling (shop, office, suite, car space, store, factory, warehouse, …; the list is `NON_DWELLING_UNITS` in `R/config.R`).
3. Keep addresses inside a 2021 mesh block where the 2021 Census counted at least one dwelling. This excludes schools, parks, shopping centres and industrial estates. Addresses are matched to mesh blocks **by location**, using the ABS mesh block polygons (ABS feature service), because of the code problem above. Dwelling counts come from the ABS *Mesh Block Counts, 2021*. (A fourth rule for mainly non-residential mesh blocks was added after the first full run; see section 6.)
4. Keep one point per address string, and drop the base address of a unit development.
5. Compute the measures once per distinct point, and weight suburb percentages by the number of homes at each point. A tower with 300 apartments counts as 300 homes, but its trees and walk are worked out once.

**Alternatives considered:**

- *Planning zones (Vicmap Planning) to find residential land.* Rejected because apartments in commercial and mixed-use zones (the CBD, Southbank, Docklands, shopping strips) would be lost, or else non-residential addresses in those zones would all be kept.
- *Mesh block category "Residential" only.* Rejected for the same reason: many CBD apartments are in "Commercial" mesh blocks. A dwelling count above zero catches them.
- *A sample of real addresses.* This would keep the old run times, but the step 3 and step 4 redesigns below made it unnecessary.

## 3. Canopy for a million homes: a mosaic instead of one tile per home

One 300 m tile per home would have meant roughly 0.5 to 1 million requests at about 1.4 s each, which is weeks. Probing wedge-api showed three things:

- **Size.** `radius` can be up to 1,000 m. A 2 km tile took 3.4 s against 1.9 s for a 300 m tile: 44 times the area for under twice the time.
- **Pixel grid.** Every tile is on the same Web Mercator pixel grid (1.194 m, zoom 17 × 256 pixels), so tiles can be stitched together exactly.
- **Provider.** The default provider is `metav2`. A cached tile was refetched with `meta` and `metav2`, and was identical to `metav2` (it differed from `meta` in 19% of pixels). So the earlier builds used Meta v2, and the provider is now pinned (`TREE_PROVIDER`).

**Choice.** The canopy is a mosaic of Web Mercator **zoom-14 tiles** (2,048 × 2,048 pixels, about 1.9 km across), covering every suburb plus 200 m: 505 tiles.

**Source-tile borders.** wedge-api fills only the first Meta source tile when a request crosses a source-tile border; this was the old "partial tiles" caveat. Meta's source tiles are zoom-9 tiles, and zoom-14 tiles nest inside them, so a mosaic tile never needs to cross one. Two details were needed to make the returned square exactly the tile:

- Centred on the tile's Web Mercator centre, the response had one extra pixel row at the bottom. Where that bottom edge is a source border (37.71859° S), wedge-api returned *only* that one row. This crashed the first download run.
- wedge-api measures the half-width along the meridian in ground metres. So the request is now centred on the tile's **middle latitude**, with the half-width 1 mm short. Tiles then come back as exactly 2,048 × 2,048 pixels, including on the border.

## 4. Trees from the mosaic

Trees are found once per mosaic tile, with a 40 m halo from the neighbouring tiles, using the original method: 3 × 3 smoothing, 5 × 5 local maxima of at least 3 m, one top per 3 m on flat crowns, and each canopy pixel assigned to the nearest treetop in its canopy patch.

- `terra::patches()` took 33 of the 44 s per tile. It was replaced by connected components in igraph (same result), bringing a tile to about 4 s.
- Assigning crowns uses a 3-D nearest-neighbour search (`spatstat.geom::nncross`) with the patch number as a widely spaced third coordinate, so every match stays inside its patch.
- **Check against the original per-home method.** For the 12 old sample homes inside the first test tile, the tree counts were identical (12 of 12). The 150 m canopy shares were within 0.4 percentage points; the small difference comes from summing on a 7.5 m grid.

**Showing the trees in the app.** The first app build showed only the rule values and the walk. The home panel now has a **Show trees & canopy** view: it takes tree positions from the full-build `cache/treetops.rds`, crops a 300 m square around the clicked home (`HOME_DETAIL_M`) from `cache/canopy/mosaic.vrt` (or fetches one wedge-api `/tiff/trees` tile when the mosaic is absent), and matches each top to the local `find_trees()` crown through `home_tree_detail()`. The map draws light-green canopy, dark-green counted crowns, grey sub-25 m² crowns, the 30 m and 150 m circles, and numbers the first three counted trees. The panel lists every top within 30 m and explains that the 30% value is the canopy share of the 150 m circle, not the 30 m tree-search circle.

**Two fixes found when checking the tree view.** Without `cache/treetops.rds`, `home_tree_detail()` took every tree detected in the 600 m crop, not just those within 30 m, so the panel reported hundreds of "extra" trees and the map drew them all in grey. It now keeps only tops within 30 m; on 40 random homes the local count then matched the rule for 39, and the cap absorbs the one that was off by one. Separately, a wedge-api request that crosses a Meta source-tile border (144.84375° E, 37.71859° S) came back cut at the border (279 m wide instead of 600 m). A home on the far side would then have had no trees and a wrong canopy share. Near a border, `canopy_around()` now fetches the aligned 2 km mosaic tiles instead (6 to 7 s instead of 2 s), which returned the full square in both test cases.

- **Check against the full-tile build.** At 60 homes with exactly three qualifying trees, using the full-build treetop cache reproduced the pipeline's 3-tree count exactly (60 of 60). The crown polygons still come from the 300 m crop, so their edges can differ slightly. The build values remain authoritative; without the treetop cache the view falls back to local detection and the panel says when the count differs. The caches stay out of git, so deployment needs them uploaded or `WEDGE_API_URL` set for the fallback.

## 5. Walks for a million homes: one search from every entrance

GraphHopper routed every home to every entrance within range: about 76 routes per home. For a million homes that is roughly 75 million routes (3 to 4 hours at the measured rate). The app could also no longer store the walks per home.

**Choice.** The walking network is built from the same OSM ways as the entrances, split into straight segments, and searched with igraph:

- **One search.** A single shortest-path search starts from a source joined to every entrance, so every node's distance is its walk to the nearest entrance. Nothing is shortlisted by straight-line distance, and no search radius or "proof" step is needed.
- **Snapping.** Homes and entrances snap to the nearest point on the network, as GraphHopper does.
- **Speed.** The search over 2.3 million nodes takes a few seconds.

**Problems found, and what was done:**

- **Isolated path fragments.** 86 old sample homes got no walk at first, because they snapped onto bits of footpath connected to nothing. Pieces under 200 nodes are now dropped, as GraphHopper does (`MIN_NETWORK_NODES`).
- **Entrances far from any path.** Some "edge" entrances are up to 3.6 km from any path, because their park is not reached by any mapped way. Their gap to the network is now **counted** in the walk. Before, GraphHopper's walk stopped at the network and the gap was only flagged.
- **Trunk roads.** GraphHopper's foot profile walks along trunk roads, but the entrance way list excludes them. Adding `trunk` and `trunk_link` to the routing network (not to entrances) cut the 99th-percentile difference from GraphHopper from 250 m to 160 m.
- **Incomplete predecessor tree.** `igraph::shortest_paths(predecessors = TRUE)` stops its search early unless every vertex is a destination, so many homes came back with a walk but no park. The tree is now rebuilt from the distances: an edge is on it when `dist[u] + length = dist[v]`.

**Check against GraphHopper**, on the 3,914 old sample homes (their walks from the GraphHopper build in `data/`):

| | |
|---|---|
| median absolute difference | 0.5 m |
| 90th percentile | 12 m |
| 99th percentile | 160 m |
| same green space chosen | 98.2% |
| same 300 m result | 99.7% |

The largest differences are at old grid points 250 m or more from any path (in industrial land or open space), where the two engines snap to different ways. Real addresses are almost always near a street.

**App routing.** The app no longer stores walks per home. When a home is clicked, it searches the network within 3 km of the home (`R/route_app.R`), using only igraph, about 40 ms per click. On 200 test homes the nearest walk it found matched the pipeline's to within 6 cm, which is the 0.1 m rounding of the network saved for the app.

## 6. Full build

**First run of step 1.** 1,509,321 homes against 1,336,404 Census dwellings (1.13 per dwelling). The suburbs furthest over were airports and industrial areas: Moorabbin Airport had 161 homes against 3 dwellings, and Essendon Fields, Melbourne Airport and Ravenhall were similar. Their mesh blocks held a handful of dwellings, so every business address in them passed. By category, non-residential mesh blocks held 91,000 homes against 39,000 dwellings, while residential ones were close (1.09).

**Added filter.** In mesh blocks that are mainly not housing (commercial, industrial, education, hospital, transport, parkland, other), only unit addresses are kept. Primary Production blocks are exempt, because the highest remaining ratios are new estates that were farmland in 2021 (Deanside, Truganina). The result is 1,479,801 homes at 1,065,027 points, 1.11 per Census dwelling (median suburb 1.07). Moorabbin Airport went from 161 homes to 13.

**Run times** (canopy tiles, addresses and mesh blocks already cached):

| Step | Time |
|---|---|
| 1. homes | 2 min |
| 2. OSM, entrances, network | 1.5 min |
| 3. trees and canopy | 13 min to find trees (once, then cached); 2.5 min after |
| 4. walks, with the GraphHopper check | 1 min |
| 5. combine | 20 s |
| all five (`run_all.R`), with everything cached | 7.7 min |

**Data size.** The first combined output was 108 MB for `data/homes.rds`, over GitHub's 100 MB file limit, plus 115 MB of per-point step files. The step files (`points`, `point_trees`, `walk_homes`) now go to `cache/`, since the app doesn't read them. `homes.rds` keeps only what the app can't work out itself, with values rounded and `xz` compression, which gives 19.6 MB. The network saved for the app stores whole decimetres and centimetres as integers, giving 14.6 MB. `data/` is about 49 MB in all.

**App.** The app loads in about 6 s and holds about 460 MB in memory. A click on a home is routed in about 0.2 s, including drawing the walks. On 300 random homes, the app's closest walk matched the pipeline's to within 7 cm.

All results and checks of this build are in [METHODS.md §6](METHODS.md#6-checks).

## 7. Map colours

The first version coloured every suburb map with the same smooth blue gradient. The 3-trees, 30%-canopy and 300 m maps looked alike, and nothing showed whether a suburb passed. The maps now use stepped classes split at each rule's pass line (red misses the rule, blue meets it), following the reference palette's diverging rule: two hues, equal lightness steps per arm. Home dots follow the selected rule. The choices and their reasons are in [METHODS.md](METHODS.md#how-the-map-is-coloured).

- **Where the line goes.** For 3 trees and 300 m, the pass line is 50% of homes, because the suburb tick is "the typical (median) home meets the rule". That is the same thing as half the homes meeting it.
- **The 3-30-300 map** keeps one sequential blue scale: no suburb reaches 50%, so a line there would paint every suburb red.

## 8. Adding Brisbane

**Making the pipeline take a city.** `GB_REGION` picks a city from `REGIONS` in `R/config.R`, which holds its CBD point, MGA zone, OSM extract and data sources. Each city writes `data/<city>/` and `cache/<city>/`, and Melbourne's existing files were moved there. Shared caches stay shared: the canopy tiles and the tree cache are keyed by tile, and the ABS Census counts file is national. Each city's mosaic VRT stays beside the tiles (`cache/canopy/mosaic_<city>.vrt`), because a VRT refers to its tiles by relative path. Melbourne was rebuilt after the change and reproduced every number exactly.

**Finding the Queensland equivalents:**

| Need | Victoria | Queensland | Notes |
|---|---|---|---|
| Suburbs | Vicmap localities (file) | Locality Boundaries layer of the Queensland QSCF land parcel property framework service | 256 localities within 25 km of the Brisbane CBD, 1,700 km² |
| Addresses | Vicmap Address service | Addresses layer of the same service (`Property address Queensland`) | 4,000 records per page, and fast: one dense CBD cell (20,663 addresses) took 6 s. The whole download took about 10 minutes against 45 for Vicmap. |
| Mesh blocks | ABS service, state 2 | ABS service, state 3 | |
| Census dwellings | Mesh Block Counts Tables 2, 2.1 | Tables 3, 3.1 | |
| OSM | BBBike Melbourne | BBBike Brisbane (50 MB) | Covers 151.9–153.4° E, 28.0–26.1° S, all of the suburbs. |

**Mapping the address fields.** Queensland's address codes turned out close to Vicmap's:

- **Unit types:** the same codes (U, APT, SHOP, OFFC, …).
- **Status:** `address_status` is P (primary) or A (alias: another address for the same property), so keeping primaries plays the role of Vicmap's approved status.
- **Unit addresses:** written `U4/450 Main Street`, so the base-address rule works unchanged.

Both sources are now mapped onto one schema in `ADDRESS_SOURCES` (`R/addresses.R`), and `select_homes()` works on that.

**First result:**

- **Homes.** 922,799 addresses were downloaded, leaving 755,154 homes at 605,136 points. The 2021 Census counted 699,614 dwellings in the same suburbs, so there are 1.08 homes per Census dwelling (median suburb 1.07, 10th to 90th percentile 0.95 to 1.19). Melbourne's figure is 1.11.
- **Green space.** 1,910 green spaces of 1 ha or more, with 20,591 entrances. More of these are edge points (2,596) than in Melbourne, because Brisbane has many bushland reserves with no mapped path to them.

**Canopy tiles rejected.** The first Brisbane canopy download failed on all 444 zoom-14 tiles at once, with HTTP 422. wedge-api caps the request half-width at 1,000 m, and a zoom-14 tile's half-width at Brisbane's latitude is 1,085 ground metres (966 m in Melbourne). The tile zoom is now chosen per latitude (`canopy_zoom_for()`): zoom 15 in Brisbane, 1,651 tiles of about 1.1 km. The app's fallback request near a source-tile border uses the same rule.

**Four parallel requests overloaded wedge-api.** The download stalled at about 430 of 1,651 tiles. Single requests that took 2 s were taking 80 to 90 s, some returned HTTP 500, and httr2 kept waiting on rate-limit responses. With the download stopped, the same request took 2 s again. Tiles are now fetched one at a time (`max_active = 1` by default in `fetch_canopy_tiles()`), which ran at about 40 tiles a minute against roughly 2 a minute in parallel at the end.

**Showing Brisbane before its canopy is complete.** `GB_ALLOW_MISSING_TREES=1` lets step 3 build from the tiles already downloaded. Homes and suburbs without full tree data are left blank, never estimated from part of their area:

- **Homes.** A home gets its tree count only when every tile under its 30 m window, and those tiles' neighbours, is downloaded. It gets its 150 m canopy share only when every tile under that circle is downloaded.
- **Cached trees.** A tile's trees are found and cached only once all its neighbours are there, since detection reads a 40 m halo from them. A partial run therefore never leaves edge-truncated trees in the cache for the full run to reuse.
- **Suburbs.** A suburb gets its whole-suburb canopy only when it is fully covered. Its tree percentages are blank if more than 5% of its homes lack the measure.
- **In the app.** It names the missing tiles at the top of the city panel, and shows those suburbs grey.

Brisbane was first shown this way from 431 tiles, then rebuilt in full once the download finished. The last 1,220 tiles took 46 minutes, the 1,266 remaining tiles' trees 17 minutes, and every home then had both tree measures.

**Final Brisbane build.**

- **Trees.** 8.08 million treetops, about 4,150 per km² against Melbourne's 1,830, consistent with its suburb canopy (median 26% against 17.5%).
- **Rules met.** 65% of homes meet the 3 rule, 17% the 30 rule, 37% the 300 rule and 7% all three; 15 suburbs meet all three as a whole.
- **Unscored suburbs.** Nine have no homes left after the filters: the airport, the port, industrial estates and reservoir land.

All figures are in [METHODS.md §6](METHODS.md#brisbane-results-3-december-2026).

**Walks.** All 605,136 points took 20 s. The GraphHopper check on 2,000 random homes agreed on the 300 m result for 99.8%, with a median difference of 0.5 m (within 10 m for 90.5%). Brisbane homes are further from the path network than Melbourne's: median 23 m against 10 m, and 41% of points more than 25 m away. Queensland address points are lot centroids, the lots are often larger, and fewer footpaths are mapped in Brisbane's OSM. That leg is not counted in the walk, as in Melbourne.

**App.** A switch above the search box picks the city; each city's data loads the first time it is chosen and is then shared by every session. Every map, panel and tree view works on the chosen city.

## 9. Trees for the whole suburb, and icons

**Request.** Show trees and houses with their own icons, and draw all of a suburb's tree polygons when the suburb is selected, not only around a clicked home.

**Sizes measured first.** A suburb's canopy is cropped from the mosaic, polygonised (pixels at least 3 m tall, dissolved), and simplified by a pixel:

| Suburb | Area | Canopy polygons | Map data | Counted trees | Map data |
|---|---|---|---|---|---|
| Fitzroy | 1.4 km² | 906 | 0.4 MB | 1,990 | 0.3 MB |
| Eltham | 16.6 km² | 3,939 | 4.5 MB | 67,564 | 8.7 MB |
| Point Cook | 38.9 km² | 13,151 | 4.0 MB | 16,438 | 2.1 MB |
| Kenmore Hills (Brisbane) | 4.7 km² | 737 | 0.8 MB | 23,700 | 3.1 MB |

**Decisions:**

- **Canopy, not crowns.** The suburb shows the canopy as polygons. Splitting it into one polygon per crown would multiply the data for the largest suburbs. Each counted tree still gets its own icon, so individual trees stay visible.
- **Trees by tile.** Treetops are read only from the tree-cache tiles under the suburb (`cache/treetops/`), not from the whole city's file. Brisbane's 8 million treetops took 7 s to read in full and would hold about 260 MB in memory.
- **Cached per suburb.** Each suburb's layers are built once (2 to 12 s) and kept in memory for every session.
- **Icons.** House icons (one per colour, swapped by a match expression) and tree icons (counted / not counted) are drawn in R at app start as PNGs at twice their display size. The house icons change with the rule shown.
- **Home tree view.** It keeps its 30 m and 150 m circles, numbered trees and crown outlines, now with tree icons: it explains a single home's 3 and 30. The canopy itself is already on the map.

**Checked.** Rendered in headless Chrome with software WebGL. At street level, canopy polygons, tree icons and house icons all draw. At suburb zoom, software rendering left some icon tiles undrawn at capture time, but the data for them was complete (2,617 trees across all four tree tiles of Abbotsford). Sessions in both cities still pass, with the tree view counting the same trees as the rule.
