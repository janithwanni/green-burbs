# How green-burbs measures 3-30-300: the choices made

This page records each choice behind the numbers in the app: what was chosen, the alternatives, and why. Every tunable value is in [`R/config.R`](../R/config.R). The pipeline saves the values it used to `data/settings.rds`, and the app lists them under **How it was measured**.

The rule (Konijnendijk 2023, [doi:10.1007/s11676-022-01523-z](https://doi.org/10.1007/s11676-022-01523-z)):

> at least 3 well-established trees in view from every home, school, and place of work, no less than a 30% tree canopy in every neighbourhood; and no more than 300 m to the nearest public green space from every residence.

---

## 1. Sample homes (the sampling control)

**Choice.** Homes are evenly spaced sample points: a regular grid laid over each suburb, with a seeded random offset. Each suburb gets `HOMES_PER_KM2 × area` points, kept between `MIN_HOMES` and `MAX_HOMES`.

| Control | Default | Original build | Why |
|---|---|---|---|
| `HOMES_PER_KM2` | 6 | 3 | 11,467 homes in total, against 3,914 before. The extra homes tighten each suburb's percentages. |
| `MIN_HOMES` | 20 | 5 | A suburb with 5 homes can only score 0, 20, 40, 60, 80 or 100%. With at least 20, each home is at most 5 percentage points. |
| `MAX_HOMES` | 400 | 25 | The old cap of 25 made a 60 km² suburb count the same as a 4 km² one, so large suburbs were sampled very thinly. A cap of 400 only binds for the largest, mostly non-residential suburbs. |
| `SAMPLE_SEED` | 42 | 42 | The same settings always give the same points, so cached tree tiles and routes can be reused. |

**How to change it.** Edit `R/config.R`, or override for one run without editing anything:

```sh
GB_HOMES_PER_KM2=8 GB_MIN_HOMES=30 Rscript data-raw/run_all.R
```

Running with `GB_HOMES_PER_KM2=3 GB_MIN_HOMES=5 GB_MAX_HOMES=25` reproduces the original 3,914 homes exactly.

With the defaults, suburbs get 20 to 391 homes (median 28).

**Cost.** Steps 1, 2, 4 and 5 run offline. Routing 11,467 homes takes about 2.5 minutes. Step 3 needs one 300 m canopy tile from wedge-api per *new* home location, which took about 1.4 s per tile the first time. Tiles are cached by location (`cache/trees/index.csv` records each tile's requested centre), so a rerun downloads only tiles for homes that don't have one yet.

**Alternatives considered.**
- *Real addresses* (Vicmap Address). This would be more faithful, but it is a far larger download, and the rule is about homes in general, not particular parcels.
- *Random points.* These would be uneven by chance; a grid spreads the homes evenly.
- *Quasi-random (Halton) points.* These would let a denser sample keep every existing point. They were not used because the regular grid reproduces the original sample, so the existing tile cache stays valid.

---

## 2. Green space for the "300" rule

**Choice.** OSM `leisure = park | garden | nature_reserve` polygons. Pieces within `PARK_MERGE_M` (2 m) of each other are merged into one space, and a space counts when it is at least `GREEN_SPACE_M2` (1 ha).

- **1 ha** follows the WHO (2017) guideline the paper cites.
- **Merging** is needed because OSM often maps one reserve as several touching polygons (ovals, playgrounds, garden beds). Judged piece by piece, a 3 ha reserve could fail the 1 ha test.
- Whether a garden or reserve is actually open to the public is not checked.

---

## 3. Where a walk ends: park entrances, not the nearest edge

### The problem with the edge

The original build ended each walk at the point on the park's edge closest to the home in a straight line. GraphHopper then snapped that point to the nearest road or path, and that road or path may not lead into the park. Common cases are a back fence, a creek, a railway line, or a park behind a row of houses.

An audit of the original 3,910 routes measured the gap between where GraphHopper's route actually ended and the park-edge point the map drew it to:

| Gap between route end and park edge | Routes |
|---|---|
| median | 3.6 m |
| more than 20 m | 614 (16%) |
| more than 50 m | 225 (6%) |
| 99th percentile | 192 m |
| worst | 1,109 m |

The distance in these gaps was never counted. The map hid them by drawing a straight line from the route's end to the edge. 115 homes had a walk of 200–400 m together with a gap over 20 m, so the gap could have decided whether they met the 300 m rule.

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

**Why paths count as entrances.** A path that reaches the edge of a park is how people get in. Because the entrance point lies on the path itself, GraphHopper snaps it onto that path and not onto some other road nearby. If a path only touches the outline from inside (a loop inside a fence, say), the route still has to reach it through real connections, so a false entrance can only make that walk longer. It can never create a shortcut.

**Why street frontage is only a fallback.** Most Melbourne reserves are unfenced, so for many parks anywhere along the street is a way in. Treating all frontage as entrances would bring back the edge problem for fenced parks, sports grounds and gardens with gates. The default is conservative: when OSM maps a gate or path into a park, walks end there. This may slightly overstate walks to unfenced parks with few mapped paths. To treat all street frontage as open, set `GB_ALWAYS_USE_FRONTAGE=1`.

---

## 4. Choosing the closest green space: route first, then pick the shortest

### The problem with choosing by straight line first

The original build picked the 5 parks nearest in a straight line within 2.5 km, routed to one edge point on each, and kept the shortest. A park that is close in a straight line can be a long walk away, across a railway, freeway or creek, while a park further away may have a direct path. Choosing candidates by straight line can miss the true nearest walk.

### Choice: route to every entrance within the search radius

`walk_to_entrances()` in [`R/walk.R`](../R/walk.R) works in three steps:

1. **Inside a park?** A home inside a 1 ha+ green space walks 0 m, and nothing is routed.
2. **Route every entrance in range.** Each home is routed on foot (GraphHopper `foot` profile on the OSM path network) to **every entrance of every 1 ha+ green space** within 1 km in a straight line. Only after all of them are routed is the shortest walk chosen.
3. **Prove it, or widen the search.** A walk is never shorter than the straight line between its ends. So an entrance more than *r* away cannot beat a walk of *r* − (the home's gap to the network) − `FRONTAGE_M`. If the shortest walk found is no longer than that, it is provably the shortest to *any* entrance. Homes where that doesn't hold are searched again at 2.5 km, then 6 km (`SEARCH_RADII_M`). The app flags any home still unproven after 6 km.

The **300 m test** uses this shortest walk: `walk_m ≤ 300`.

Routing results for this build are listed under **How it was measured** in the app, and summarised in [§6](#6-checks).

### What the walk distance includes

- GraphHopper measures from where the home joins the path network to where the entrance joins it. The short legs off the network, from the sample point to the nearest street and from the network to the entrance, are not counted. The app draws them dashed. Sample points are grid points, so many fall in back yards or the middle of blocks; counting those legs would penalise the sampling, not the suburb.
- For path and gate entrances the network end lies on the entrance itself.

### What the app shows for each home

Click a home on the map to see:
- the search radius (dotted circle)
- every green space that was routed, with its entrances coloured by type
- the walks to the 3 closest green spaces, with the winner in bold
- a table of the 8 closest green spaces by walk, each with its best entrance, walk, straight-line distance and the number of entrances routed. It marks the straight-line-nearest park whenever routing chose a different one.

---

## 5. Trees: "3" and "30"

These choices are unchanged from the original build (see the README):

- **Canopy:** pixels of the Meta canopy height map (about 1 m) at least `CANOPY_M` (3 m) tall.
- **3 trees:** treetops found as local height peaks; a tree counts when its crown is at least `MIN_CROWN_M2` (25 m²) and its top is within `VIEW_M` (30 m) of the home. This follows the Dutch method the paper cites.
- **30% canopy:** canopy share within `NEIGHBOURHOOD_M` (150 m) of each home, and across each whole suburb.

The tile cache changed. Tiles are now keyed by location instead of by sample number, so changing the sampling controls can never pair a tile with the wrong home. Rebuilding with the original settings reproduces the original tree counts and canopy shares exactly.

---

## 6. Checks

Each build runs these checks. The results are printed by `04_park_walk.R`, stored in `data/settings.rds`, and shown in the app.

| Check | Where |
|---|---|
| Every entrance lies within 10 m of its park's outline | `02_osm.R` |
| Distance from the route's end to its entrance; walks ending more than `SNAP_WARN_M` (25 m) away are flagged in the app | `04_park_walk.R` |
| Share of homes where the shortest walk is proven (step 3 above) | `04_park_walk.R` |
| Share of homes where routing chose a different park than the straight line would have | `04_park_walk.R` |
| Every step was run on the same sample of homes | `05_combine.R` |

### Results for the original 3,914 homes (rebuilt with the original sampling settings)

| | Original method | New method |
|---|---|---|
| Where a walk ends | nearest point on the park edge | park entrance |
| Parks considered | 5 nearest by straight line | every 1 ha+ green space with an entrance in range |
| Routes calculated | about 19,500 | 243,599 (median 41 entrances of 5 green spaces per home) |
| Route ends more than 20 m from its target | 614 (16%) | 30 (0.8%); 23 of them at "edge" points of parks no path reaches |
| … more than 50 m | 225 (5.8%) | 23 (0.6%) |
| Homes scored 0 m without being inside a park | 65 | 0 |
| Shortest walk proven (no entrance further out can beat it) | not checked | 99.9% (2 homes unproven after 6 km) |
| Homes within 300 m | 39.2% | 38.3% |

- **339 homes (8.7%) changed their 300 m result:** 152 now pass and 187 now fail.
- **1,204 homes have a walk more than 20 m shorter.** They were routed to more parks and entrances, and some found a park the straight-line shortlist never tried.
- **917 have a walk more than 20 m longer.** Their walks now go to a real way in, where before they stopped at an edge point snapped onto a road that doesn't enter the park.
- **For 17% of homes, the closest green space by walk is not the closest in a straight line.**

The tree measures were unchanged by the rebuild (identical tree counts and canopy shares).

### Results at the default sampling (11,467 homes)

874,791 home → entrance routes in 2.3 minutes. The shortest walk is proven for 99.6% of homes, and 38.7% of homes are within 300 m.

---

## 7. Known limits

- **Homes are sample points**, not addresses; some fall in parks or industrial land.
- **"In view" means nearby:** the 3-tree count does not check line of sight from windows.
- **OSM completeness:** a missing path or gate in OSM means a missing entrance. A park with no mapped access falls back to street frontage, or failing that to edge points (13 parks).
- **Public access** of gardens and reserves is not checked.
- **The OSM extract ends at 144.68° E**, so suburbs on the western edge may be missing a few parks.
- **Partial canopy tiles:** wedge-api fills only the first Meta source tile when a square crosses a tile border, and those homes are left out of the measures they can't support.
