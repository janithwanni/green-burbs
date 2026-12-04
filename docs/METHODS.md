# How green-burbs measures 3-30-300: the choices made

This page records each choice behind the numbers in the app, for both cities (Melbourne and Brisbane): what was chosen, the alternatives, and why. Every tunable value is in [`R/config.R`](../R/config.R). The pipeline saves the values it used to `data/settings.rds`, and the app lists them under **How it was measured**. [BUILD_LOG.md](BUILD_LOG.md) records how the current method came about, including the problems found along the way.

The rule (Konijnendijk 2023, [doi:10.1007/s11676-022-01523-z](https://doi.org/10.1007/s11676-022-01523-z)):

> at least 3 well-established trees in view from every home, school, and place of work, no less than a 30% tree canopy in every neighbourhood; and no more than 300 m to the nearest public green space from every residence.

---

## 0. Cities

The app covers two cities, each built separately with the same method: the localities whose centre is within 25 km (`MAX_CBD_KM`) of the CBD. A city is chosen for a build with `GB_REGION`; its settings are in `REGIONS` in [`R/config.R`](../R/config.R).

| | Melbourne | Brisbane |
|---|---|---|
| CBD point | 144.9631° E, 37.8136° S | 153.0260° E, 27.4705° S |
| Metric grid | GDA2020 / MGA zone 55 (EPSG:7855) | GDA2020 / MGA zone 56 (EPSG:7856) |
| Suburbs | Vicmap localities (Victorian Government) | Queensland locality boundaries (Queensland Government) |
| Addresses | Vicmap Address | Property address Queensland (QSCF land parcel property framework, Addresses layer) |
| Mesh blocks and Census dwellings | ABS 2021, Victoria (Mesh Block Counts Tables 2 and 2.1) | ABS 2021, Queensland (Tables 3 and 3.1) |
| OSM extract | BBBike Melbourne | BBBike Brisbane |
| Canopy tiles | zoom 14 (505 tiles) | zoom 15 (1,651 tiles; see §5) |

All data sources are CC BY 4.0 (OpenStreetMap: ODbL). Each city writes `data/<city>/` and `cache/<city>/`. Canopy tiles and the per-tile tree cache are keyed by tile and shared.

---

## 1. Homes: every address

**Choice.** Every home is a real address point: **Vicmap Address** in Victoria and **Property address Queensland** in Queensland (both CC BY 4.0), each state's authoritative geocoded list of property addresses. Earlier builds used evenly spaced sample points; real addresses put homes where people live, and count every one of them.

**Download.** The public ArcGIS feature service ([item](https://vicmap-data.maps.arcgis.com/home/item.html?id=944561c665db48a8b0df5ca0d965d3fd)) is queried in 0.02° cells (`ADDRESS_CELL_DEG`), paging on `OBJECTID`. Each cell is cached in `cache/vicmap_address/`. The first download takes about 45 minutes; reruns use the cache. Delete the folder to refresh the addresses.

### Which addresses count as homes

An address in Vicmap is not always a dwelling. Every unit has its own address, but so does every shop, office, car space and storage cage, and a unit block also has a base address for the whole lot. The filters, in order (counts for this build are in [§6](#6-checks)):

| Step | Keeps | Why |
|---|---|---|
| 1 | Points inside one of the 260 suburbs | The study area. |
| 2 | `property_status` = approved | Proposed addresses are not built yet. |
| 3 | `address_class` = STANDARD (has a house number and road name) | The MISCELLANEOUS class is mostly bare road names, such as reserves and foreshores. |
| 4 | Unit type that can be a dwelling | Drops shops, offices, suites, car spaces, stores, factories, warehouses and similar (`NON_DWELLING_UNITS`). Keeps units, apartments, flats, townhouses, studios, rooms and addresses with no unit type. |
| 5 | Inside a 2021 mesh block where the 2021 Census counted at least one dwelling | Drops addresses in schools, parks, shopping centres, hospitals and industrial estates with no housing. |
| 6 | In a mesh block that is mainly not housing (commercial, industrial, education, hospital, transport, parkland, other), only unit addresses | The few dwellings in such a block are flats and apartments; its plain street addresses are mostly the businesses. Residential and Primary Production blocks keep every address (`HOUSING_MB_CATEGORIES`), since many Primary Production blocks were farmland in 2021 and are housing estates now. |
| 7 | One point per address | Some addresses have two property records, and so two points. |
| 8 | Not the base address of a unit development | `12 Smith St` is the lot when `1/12 Smith St`, `2/12 Smith St`, … exist. |

**The same filters in Queensland.** The two states' address data are mapped onto one schema (`ADDRESS_SOURCES` in [`R/addresses.R`](../R/addresses.R)), so every filter means the same thing:

| Filter | Vicmap Address | Property address Queensland |
|---|---|---|
| current, primary address (step 2) | `property_status` = approved (drops proposed) | `address_status` = primary (drops aliases, which are other addresses for the same property) |
| house number and road (step 3) | `address_class` = STANDARD | `street_number` and `street_name` present |
| unit type (step 4) | `blg_unit_type` | `unit_type` (the same codes) |
| preferred point when an address has two (step 7) | the virtual point (`geocode_feature` V) | the property centroid (`geocode_type` PC) |
| unit addresses (steps 6 and 8) | `1/12 SMITH STREET` | `U1/12 Smith Street` |

Queensland's address points are property (lot) centroids, so on deep or large lots they sit further from the street than Vicmap's (median distance to the path network 23 m in Brisbane against 10 m in Melbourne). That leg is not counted in the walk (§4).

**Mesh blocks.** Addresses are matched to the ABS 2021 mesh block polygons (ABS ASGS Edition 3 feature service) **by location**. Vicmap Address carries a `mesh_block` code, but about 15% of those codes are not 2021 codes. Dwelling counts per mesh block come from the ABS *Census Mesh Block Counts, 2021*.

**Homes at the same point.** The units in an apartment building usually share one address point. Measures are computed once per distinct point, and every suburb percentage counts **homes**, not points: a building with 120 apartments that meets the 300 m rule adds 120 homes. Clicking a home in the app shows how many homes share its point.

**Check against the Census.** Each suburb's home count is compared with the dwellings the 2021 Census counted in that suburb (mesh blocks assigned by their centre). Both totals are in the app's **How it was measured** section, and each suburb panel shows its own.

**Alternatives considered.**
- *Sample points (earlier builds).* These were cheap, but evenly spaced, so they fell in parks, factories and back yards as often as in homes. Every suburb's score also rested on a few dozen points.
- *Planning zones (Vicmap Planning) to find residential land.* This would lose apartments in commercial and mixed-use zones (the CBD, Southbank, Docklands, shopping strips), or else keep every shop in them.
- *Mesh block category "Residential" only.* Many CBD and Southbank apartments are in "Commercial" mesh blocks. Requiring at least one dwelling keeps them.
- *A sample of real addresses.* This was not needed once trees and walks were redesigned to scale (sections 4 and 5).

**What remains imperfect.** Plain street addresses in residential mesh blocks are kept even when they are a shop or a corner business, and unit addresses in commercial blocks are kept even when they are offices labelled "unit". A boarding house's rooms each count as a home. A dwelling with no address in Vicmap is missed. Mesh block dwelling counts are from 2021, so housing built since then is only kept if its 2021 mesh block was Residential or Primary Production, or already had dwellings.

---

## 2. Green space for the "300" rule

**Choice.** OSM `leisure = park | garden | nature_reserve` polygons. Pieces within `PARK_MERGE_M` (2 m) of each other are merged into one space, and a space counts when it is at least `GREEN_SPACE_M2` (1 ha).

- **1 ha** follows the WHO (2017) guideline the paper cites.
- **Merging** is needed because OSM often maps one reserve as several touching polygons (ovals, playgrounds, garden beds). Judged piece by piece, a 3 ha reserve could fail the 1 ha test.
- Whether a garden or reserve is actually open to the public is not checked.

---

## 3. Where a walk ends: park entrances, not the nearest edge

### The problem with the edge

An early build ended each walk at the point on the park's edge closest to the home in a straight line. That point is often behind a back fence, a creek, a railway line or a row of houses, so the walk ended on a road that doesn't lead into the park. An audit of 3,910 of those walks found 16% stopped more than 20 m from the edge point they were drawn to, and 1% more than 190 m.

### Choice: entrances from OSM

For each 1 ha+ green space, `park_entrances()` in [`R/parks.R`](../R/parks.R) finds entrances on its outer outline. Holes are left out, because a building or pond inside a park is not a way in. There are four types, in order of preference:

| Type | What it is | Rule |
|---|---|---|
| **gate** | An OSM node tagged `barrier = gate / entrance / kissing_gate / bollard / …` or `entrance = *` | within `ENTRANCE_NODE_M` (10 m) of the outline. Private or `access = no` nodes are skipped, as are entrances tagged garage, home, shop, staircase, service or emergency. |
| **path** | A walkable way (footway, path, steps, track, cycleway, pedestrian, street) that crosses the outline, or ends within `PATH_END_M` (5 m) of it | Motorways, trunk roads and ways tagged `foot = no` or private are not walkable. |
| **street** | Open street frontage: points every 25 m along the outline that are within `FRONTAGE_M` (20 m) of a walkable way | **Only for parks with no gate or path.** |
| **edge** | Points every 25 m along the outline | **Last resort, for parks that no walkable way comes near.** |

Entrances of the same park closer than `ENTRANCE_MERGE_M` (10 m) are merged, keeping the most specific type.

Result for the 2,168 green spaces of 1 ha or more:

| | Entrances | Parks whose best entrance is this type |
|---|---|---|
| gate | 916 | 437 |
| path | 25,224 | 1,639 |
| street | 1,133 | 79 |
| edge | 921 | 13 |
| **total** | **28,194** | **2,168** |

Every entrance is checked to lie within 10 m of its park's outline (median 0 m, maximum 9.9 m). `02_osm.R` warns if one doesn't.

**Why paths count as entrances.** A path that reaches the edge of a park is how people get in. Because the entrance point lies on the path itself, it joins the network on that path and not on some other road nearby. If a path only touches the outline from inside (a loop inside a fence, say), the walk still has to reach it through real connections, so a false entrance can only make that walk longer. It can never create a shortcut.

**Why street frontage is only a fallback.** Most Melbourne reserves are unfenced, so for many parks anywhere along the street is a way in. Treating all frontage as entrances would bring back the edge problem for fenced parks, sports grounds and gardens with gates. The default is conservative: when OSM maps a gate or path into a park, walks end there. This may slightly overstate walks to unfenced parks with few mapped paths. To treat all street frontage as open, set `GB_ALWAYS_USE_FRONTAGE=1`.

**The last stretch to an entrance counts.** An entrance's own distance to the walking network is added to the walk. This is 0 m for gates and paths (they are on the network), at most 20 m for street frontage, and the walk across open ground for edge points of parks no path reaches. Earlier builds stopped the walk at the network and only flagged the gap.

---

## 4. Finding the closest green space: one search from every entrance

### The walking network

The network is built in `02_osm.R` from the OSM ways people can walk on (`ROUTE_HIGHWAYS`): the walkable ways used for entrances, plus trunk roads, which GraphHopper's foot profile also allows. Motorways and ways tagged `foot = no` or private are excluded. Each way is split at every vertex into straight segments. Ways that share an OSM node share a network node, and ways that only cross (bridges, tunnels) don't. One-way tags are ignored, as they are for walking. Pieces with fewer than `MIN_NETWORK_NODES` (200) nodes that connect to nothing else are dropped, as GraphHopper does, so no home or entrance joins the network on an isolated footpath. The network reaches `NETWORK_BUFFER_M` (3 km) beyond the suburbs, so walks can leave them.

### Choice: every home's shortest walk, in one search

`nearest_target_walk()` in [`R/network.R`](../R/network.R):

1. **Join the network.** Each home and each entrance joins the network at the nearest point on the nearest segment (GraphHopper does the same).
2. **Search from every entrance at once.** A single shortest-path (Dijkstra) search starts from a source joined to every entrance of every 1 ha+ green space, with each link as long as that entrance's distance to its two segment ends, plus its own gap to the network. The distance this search gives each network node is its walk to the nearest entrance, and the search tree says which entrance that is.
3. **Each home's walk** is the shorter way off its own segment: the distance at one end plus the stretch along the segment. An entrance on the home's own segment is checked directly.
4. **Inside a park.** A home inside a 1 ha+ green space walks 0 m.

The **300 m test** uses this walk: `walk_m ≤ 300`.

Because the search reaches every entrance, the walk is the shortest on the network to *any* entrance of *any* 1 ha+ green space. Nothing is shortlisted by straight-line distance, and no search radius has to be proved large enough.

### Why not GraphHopper, as before

Earlier builds routed each sample home with GraphHopper to every entrance within 1 km (median 41 routes per home), widened the search when the shortest walk couldn't be proven, and stored three routes per home for the map. For about a million homes that would be roughly 75 million routes (3 to 4 hours), and far more stored routes than the app can carry. A single search gives the same answer for every home in seconds.

GraphHopper is kept as a **check**: `04_park_walk.R` routes a random sample of homes (`GH_CHECK_HOMES`, default 2,000) with GraphHopper to the entrance this search chose, and records how closely the two agree ([§6](#6-checks)). Set `GB_GH_CHECK_HOMES=0` to skip it, or to run without Java.

### What the walk distance includes

- **The home end is not counted.** The walk starts where the home joins the network, not at the address point. Address points are usually near the middle of the lot; the short leg to the footpath is drawn dashed and not counted, as before.
- **The entrance end is counted** (see [§3](#3-where-a-walk-ends-park-entrances-not-the-nearest-edge)).
- **Minutes** assume `WALK_KMH` (5 km/h), GraphHopper's foot speed.

### What the app shows for each home

The app does not store walks per home. When a home is clicked, `home_choices()` in [`R/route_app.R`](../R/route_app.R) searches the same network outward from that home, within 3 km of it (further for homes with longer walks), using only igraph (about 40 ms). It shows:

- every green space reached within that distance, with its entrances coloured by type
- the walks to the 3 closest green spaces, with the winner in bold
- a table of the 8 closest green spaces by walk, each with its best entrance, walk, straight-line distance and the number of its entrances reached. It marks the park with the straight-line-nearest entrance whenever the walk chose a different one.

Its closest walk matches the pipeline's to within a few centimetres; the network saved for the app is rounded to 0.1 m.

---

### How the map is coloured

Each rule's suburb map is coloured in **steps**, not a smooth gradient, and **split at the rule's pass line**: red suburbs miss the rule, blue ones meet it, and the shade says how far from the line. A smooth single-hue gradient, as in earlier versions, made every map look alike and gave no way to tell a passing suburb from a failing one without reading the legend's ends.

| Map | Steps (%) | Pass line | Why there |
|---|---|---|---|
| 3 trees | 20, 35, **50**, 65, 80 | 50% of homes | A suburb gets its tick when its typical (median) home has 3 trees, which is the same as half its homes having them. |
| 30% canopy | 10, 20, **30**, 40, 50 | 30% | The rule's own target. |
| 300 m park | 20, 35, **50**, 65, 80 | 50% of homes | As for 3 trees: the typical home is within 300 m. |
| 3-30-300 | 5, 10, 20, 30 | none | Only two suburbs in either city have half their homes meeting all three (Brisbane's Mount Coot-tha, 2 homes, and Ransome, 148 homes; Melbourne's best is Kooyong at 56%). A pass line at 50% would paint nearly the whole map red, so one blue scale shows the range instead. |

- **Colours.** The red and blue arms have three steps each at matching lightness (OKLCH L about 0.42, 0.59 and 0.77), so equally far from the line looks equally strong on either side. The blue steps are the reference sequential ramp, and the red steps are the reference red at the same lightness.
- **Home dots.** On a single rule's map, a home is blue if it meets that rule and red if not. On the 3-30-300 map it shows how many rules it meets, from dark red (0) to dark blue (3).
- **Not colour alone.** The legend labels every step, marks the pass line, and spells out which side is which; the suburb and home panels show ✓ and ✗.

## 5. Trees: "3" and "30"

### The canopy mosaic

Canopy heights come from the **Meta global canopy height map v2** (about 1 m pixels), via wedge-api `/tiff/trees` with `provider = metav2` (`TREE_PROVIDER`; the earlier builds' tiles were checked to be v2).

Earlier builds fetched one 300 m tile around each sample home, about 1.4 s each. For about a million homes that would take weeks. Instead, the canopy is fetched once as a **mosaic** of Web Mercator tiles (`CANOPY_TILE_ZOOM`). In Melbourne these are zoom-14 tiles: 2,048 × 2,048 pixels, about 1.9 km across, about 3 s each; 505 tiles cover every suburb plus 200 m. wedge-api caps a request's half-width at 1,000 ground metres, and a zoom-14 tile's half-width grows towards the equator (966 m in Melbourne, 1,085 m in Brisbane). So the zoom is the coarsest one whose tiles fit under the cap at the city's latitude (`canopy_zoom_for()`): zoom 15 in Brisbane, 1,024 × 1,024 pixels, about 1.1 km across, 1,651 tiles. Zoom-15 tiles nest inside Meta's source tiles just as zoom-14 tiles do. Tiles are cached in `cache/canopy/`.

**No more partial tiles.** wedge-api fills only the first Meta source tile when a request crosses a source-tile border. Meta's source tiles are zoom-9 tiles, and zoom-14 tiles nest inside them, so no mosaic tile crosses a border. Each request is centred on its tile's middle latitude, because wedge-api measures the half-width north and south in ground metres; that makes the returned square exactly the tile. The partial-tile caveat of earlier builds (52 tiles, 64 homes left out) no longer applies.

### The measures

- **Canopy:** pixels at least `CANOPY_M` (3 m) tall.
- **Trees:** found once across the whole mosaic, tile by tile, each with a 40 m halo (`TREE_HALO_M`) from its neighbours, using the method of earlier builds: smooth the heights with a 3 × 3 mean; a treetop is a smoothed pixel of at least 3 m that is the highest in its 5 × 5 neighbourhood (of equal tops closer than 3 m, the first is kept); each canopy pixel belongs to the nearest treetop in its canopy patch, which gives each tree's crown area.
- **3 trees:** treetops with a crown of at least `MIN_CROWN_M2` (25 m²) within `VIEW_M` (30 m) of the home. This follows the Dutch method the paper cites.
- **30% canopy, per home:** canopy share within `NEIGHBOURHOOD_M` (150 m) of the home. Canopy and valid pixels are first counted on a grid of 8 × 8 pixels (about 7.5 m; `CANOPY_AGG`), and the circle is summed over that grid with each cell weighted by its share inside the circle. At least half the circle must have data (`MIN_VALID_SHARE`).
- **30% canopy, per suburb:** canopy share across the **whole suburb**: every grid cell whose centre is in the suburb. Earlier builds could only measure the parts of a suburb near its sample homes.

### What the suburb view shows

Selecting a suburb draws every home as a house icon and all of the suburb's trees:

- **Canopy.** Every pixel of the canopy-height raster at least `CANOPY_M` (3 m) tall inside the suburb, drawn as polygons and simplified by about one pixel; specks under 4 m² are dropped. This is the same raster, downloaded from wedge-api, that the 30% canopy figures are measured on.
- **Trees.** A tree icon at every treetop with a crown of at least `MIN_CROWN_M2` (25 m²): the trees the 3-tree rule counts. They come from the pipeline's per-tile tree cache (`cache/treetops/`), so they are exactly the trees behind the numbers. Without that cache, trees are found in the suburb's raster, which can differ slightly at the suburb's edge. Tree icons appear from zoom 14, where they can be told apart.
- **Where the canopy comes from.** The suburb's canopy is cropped from the local mosaic. Without it, the app fetches the mosaic tiles covering the suburb from wedge-api (2 to 12 of them; seconds each).
- **How long it takes.** The first view of a suburb takes 2 to 12 s to build (Point Cook, 39 km², is the slowest), and it is then kept in memory for every session.
- **Icons, not dots.** Houses and trees have their own icons so they never look alike. Each house colour is a separate icon, drawn by the app at start.

### What the home tree view shows

The app keeps the existing **300 m walk** as the first view for a clicked home. A **Show trees & canopy** link switches to the trees behind the other two rules. The tree view reads the full-build treetop cache (`cache/treetops.rds`) for tree positions and the rule count, and a 300 m square around the home (`HOME_DETAIL_M`; the 150 m canopy circle plus room for crowns and the 30 m search) for the crown polygons, either from `cache/canopy/mosaic.vrt` or, when that is absent, from one wedge-api `/tiff/trees` request. `canopy_around()` does the crop or request, and `home_tree_detail()` in [`R/trees.R`](../R/trees.R) matches each full-build top to the local detection that owns its crown.

For that home it draws and lists:

- **Tree tops within 30 m**, with distance, height and crown area. A top counts when its crown is at least `MIN_CROWN_M2` and its top is within `VIEW_M`.
- **Crown polygons.** Every canopy pixel is assigned to its treetop, so each crown is a dissolvable canopy patch. Counted crowns are dark green; crowns under 25 m² are grey. The first three counted trees are numbered; other counted crowns stay dark green without a number.
- **The blue 30 m circle**, the tree-search area, and **the amber 150 m circle**, the area whose canopy share is the 30% value. These are different areas on purpose: the 3 rule looks at tops within 30 m, while the 30 rule measures canopy over 150 m.
- **Light green canopy**, every pixel at least `CANOPY_M` tall inside the crop, and a panel explanation of the count and canopy share.

The pipeline's full-tile values remain authoritative. The app's local crop is a 300 m window used for the crown polygons, so a crown near its edge can differ slightly; the count comes from the full-build treetop cache. A check of 60 homes with exactly three trees matched the pipeline count exactly (60 of 60) when the treetop cache was present. Without `cache/treetops.rds`, `home_tree_detail()` falls back to local detection and the panel says when the count differs from the rule. The caches are not committed, so a deployment either uploads `cache/canopy/mosaic.vrt` and `cache/treetops.rds` or sets `WEDGE_API_URL` for the fallback request (the fallback has no treetop cache and uses local detection).

**Check against the per-home method of earlier builds.** At the previous build's 3,914 sample homes, tree counts were identical for 96.8% (99.8% within one tree) and the 3-tree result agreed for 99.7%. The 150 m canopy shares were within 0.1 percentage points at the median, and the 30% result agreed for 99.8%. The full comparison is in [§6](#6-checks).

---

## 6. Checks

Each build runs these checks. The results are printed by the scripts, stored in `data/settings.rds`, and shown in the app.

| Check | Where |
|---|---|
| Homes left after each filter, and homes against 2021 Census dwellings per suburb | `01_homes.R` |
| Every entrance lies within 10 m of its park's outline | `02_osm.R` |
| Every mosaic tile is exactly 2,048 × 2,048 pixels | `03_tree_cover.R` (`fetch_canopy_tiles()`) |
| Distance from homes and from chosen entrances to the network; those over `SNAP_WARN_M` (25 m) are counted, and flagged in the app | `04_park_walk.R` |
| Share of homes where the closest park by walk is not the one with the nearest entrance in a straight line | `04_park_walk.R` |
| A random sample of homes routed with GraphHopper as well | `04_park_walk.R` |
| Every step was run on the same homes | `05_combine.R` |

### Melbourne results (3 December 2026)

**Homes** (`01_homes.R`)

| Step | Addresses left |
|---|---|
| Vicmap Address points in the download cells | 2,055,939 |
| in one of the suburbs | 1,933,956 |
| approved (not proposed) | 1,892,928 |
| has a house number and road (class STANDARD) | 1,768,609 |
| unit type can be a dwelling | 1,713,773 |
| in a mesh block with dwellings (2021 Census) | 1,617,152 |
| in a mainly non-residential mesh block, only units | 1,578,955 |
| one point per address | 1,536,255 |
| not the base address of a unit development | **1,479,801 homes** |

- **Points.** The 1,479,801 homes are at 1,065,027 distinct points. 34,028 points hold more than one home, 448,802 homes in all; the most at one point is 1,162.
- **Census.** The 2021 Census counted 1,336,404 dwellings in the same suburbs, so there are 1.11 homes per Census dwelling (median suburb 1.07; 10th to 90th percentile 1.03 to 1.19). Some of the excess is homes built since 2021: new estates such as Deanside (14 times its 2021 count) and Truganina (1.7 times) have the highest ratios among suburbs with many homes. Somerton and Ravenhall have a few hundred addresses against fewer than 10 Census dwellings.
- **Suburbs with no score.** Keilor North, Melbourne Airport and Tottenham have no homes left after the filters, so they have no score.
- **The extra filter.** Step 6 (only units in mainly non-residential mesh blocks) was added after the first run. Without it, there were 91,000 homes in commercial, industrial and other mesh blocks against 39,000 Census dwellings there. Moorabbin Airport, for example, had 161 homes against 3 dwellings.

**Trees and canopy** (`03_tree_cover.R`)

- **Trees.** 3,455,563 treetops were found across 505 mosaic tiles (12.8 minutes with 4 workers); 3,148,786 have a crown of 25 m² or more.
- **Coverage.** Every home point has both tree measures. There are no partial tiles.
- **Against the per-home method of the previous build**, at its 3,914 sample homes:

| | |
|---|---|
| tree count identical | 96.8% (within 1 tree: 99.8%; most differences are one *more* tree, because the old 75 m window around each home cut off crowns at its edge, so some fell under 25 m²) |
| same 3-tree result | 99.7% |
| 150 m canopy, absolute difference | median 0.09, 99th percentile 0.84, largest 5.0 percentage points |
| same 30% result | 99.8% |
| homes the previous build couldn't measure (partial tiles) | 64, all measured now |

**Walks** (`04_park_walk.R`)

| | |
|---|---|
| walking network | 2,265,187 nodes, 2,610,845 segments, 50,823 km |
| time for all 1,065,027 points | 0.5 minutes |
| points with a walk | 1,065,022 (5 join only a piece of network with no entrance) |
| homes inside a 1 ha+ green space | 2,699 |
| walks ending at a gate / path / street frontage / edge point | 49,472 / 1,004,880 / 8,693 / 180 points |
| distance from home to the network | median 9.6 m, 90th percentile 21 m, 99th percentile 58 m |
| chosen entrance's distance to the network | 0 m for 90%, 99th percentile 7 m, largest 285 m |
| closest park by walk is not the one with the straight-line nearest entrance | 14% of homes |
| **GraphHopper check** (2,000 random homes, same entrance): absolute difference | median 0.5 m, 90th percentile 5 m, 99th percentile 43 m; within 10 m for 93.9% |
| … same 300 m result | 99.7% |

**Results**

- **Rules met.** 65% of homes meet the 3 rule, 16% meet the 30 rule (150 m), 37% meet the 300 rule, and 6% meet all three. 9 suburbs meet all three as a whole (the previous build had 11).
- **Against the previous build's 3,914 sample points** (a median of 13 per suburb), suburb results correlate:

| Measure | Correlation | Median change | 90th percentile change |
|---|---|---|---|
| suburb canopy | 0.99 | 0.8 pp | 2.8 pp |
| % of homes with 30% canopy within 150 m | 0.94 | 3.3 pp | 17 pp |
| % of homes with 3 trees | 0.81 | 9.0 pp | 26 pp |
| % of homes within 300 m | 0.72 | 7.9 pp | 25 pp |
| % meeting all three | 0.80 | 1.5 pp | 15 pp |

Suburb canopy hardly moves, since it was always measured over the suburb. The per-home shares move more, because 13 points per suburb gave a noisy estimate, and they were evenly spaced, not where people live.

---

### Brisbane results (3 December 2026)

**Homes** (`01_homes.R`)

| Step | Addresses left |
|---|---|
| Property address Queensland points in the download cells | 922,799 |
| in one of the 256 suburbs | 876,525 |
| current primary address (not an alias) | 825,997 |
| has a house number and road | 822,596 |
| unit type can be a dwelling | 822,381 |
| in a mesh block with dwellings (2021 Census) | 783,754 |
| in a mainly non-residential mesh block, only units | 775,002 |
| one point per address | 768,764 |
| not the base address of a unit development | **755,154 homes** |

- **Points.** The 755,154 homes are at 605,136 distinct points.
- **Census.** The 2021 Census counted 699,614 dwellings in the same suburbs: 1.08 homes per Census dwelling (median suburb 1.07; 10th to 90th percentile 0.95 to 1.19).
- **Suburbs with no score.** Nine have no homes left after the filters, so they have no score: Brisbane Airport, Carole Park, Eagle Farm, Enoggera Reservoir, Lake Manchester, Larapinta, New Chum, Port of Brisbane and Priestdale.

**Trees and canopy** (`03_tree_cover.R`)

- **Tiles.** 1,651 zoom-15 tiles, all downloaded; every home point has both tree measures.
- **Trees.** 8,083,641 treetops, of which 7,494,374 have a crown of 25 m² or more: about 4,150 per km² of mosaic, against 1,830 in Melbourne.
- **Canopy.** Suburb canopy has a median of 26% (Melbourne 17.5%). Brisbane's subtropical suburbs and bushland reserves are much leafier.

**Walks** (`04_park_walk.R`)

| | |
|---|---|
| walking network | 1,363,506 nodes, 1,492,178 segments, 28,521 km |
| green spaces of 1 ha or more / entrances | 1,910 / 20,591 (gate 1,232, path 14,265, street 2,498, edge 2,596) |
| time for all 605,136 points | 0.3 minutes |
| points with a walk | 605,123 |
| homes inside a 1 ha+ green space | 3,026 points |
| distance from home to the network | median 23 m, 90th percentile 38 m, 99th percentile 106 m (Queensland address points are lot centroids) |
| closest park by walk is not the one with the straight-line nearest entrance | 18% of homes |
| **GraphHopper check** (2,000 random homes): absolute difference | median 0.5 m, 90th percentile 9 m, 99th percentile 63 m; within 10 m for 90.5% |
| … same 300 m result | 99.8% |

**Results.** 65% of homes meet the 3 rule, 17% the 30 rule (150 m), 37% the 300 rule, and 7% all three. 15 suburbs meet all three as a whole (Melbourne: 9).

---

## 7. Known limits

- **Not every address is a home, and not every home has an address.** The filters in §1 remove most non-dwellings, but base addresses in mixed-use mesh blocks are kept, and a home missing from Vicmap is missed.
- **"In view" means nearby:** the 3-tree count does not check line of sight from windows. Detecting trees from a 1 m canopy model can merge crowns that touch, or split one wide crown in two.
- **OSM completeness:** a missing path or gate in OSM means a missing entrance. A park with no mapped access falls back to street frontage, or failing that to edge points (13 parks).
- **Public access** of gardens and reserves is not checked.
- **The OSM extract ends at 144.68° E**, so suburbs on the western edge may be missing a few parks.
- **Walks start at the network.** The leg from the address point to the nearest path is not counted.
