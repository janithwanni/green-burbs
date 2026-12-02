# Score every sample point ("home") and suburb against the 3-30-300 rule
# (Konijnendijk 2023) and write the files the app reads.
#   3   : at least 3 trees (crown >= 25 m2) within 30 m of the home
#   30  : at least 30% tree canopy in the neighbourhood
#         - per home: canopy within 150 m
#         - per suburb: canopy across the suburb
#   300 : no more than 300 m walk to a public green space of at least 1 ha
source("data-raw/_setup.R")

suburbs <- readRDS("data/suburbs.rds")
tree_cover <- readRDS("data/tree_cover.rds")
point_trees <- readRDS("data/point_trees.rds")
routes <- readRDS("data/park_routes.rds")
parks <- readRDS("data/parks.rds")
points <- readRDS("data/points.rds")

homes <- points |>
  left_join(point_trees, by = c("suburb_id", "pt")) |>
  left_join(sf::st_drop_geometry(routes)[, c("suburb_id", "pt", "walk_m", "park_name")],
            by = c("suburb_id", "pt")) |>
  mutate(
    meets_3 = trees_30m >= 3,
    meets_30 = canopy_nbhd >= 30,
    meets_300 = walk_m <= PARK_M,
    rules_met = rowSums(cbind(meets_3, meets_30, meets_300)),
    meets_all = meets_3 & meets_30 & meets_300
  )

by_suburb <- homes |>
  sf::st_drop_geometry() |>
  group_by(suburb_id) |>
  summarise(
    n_homes = n(),
    median_trees = median(trees_30m, na.rm = TRUE),
    pct_3 = 100 * mean(meets_3, na.rm = TRUE),
    pct_30 = 100 * mean(meets_30, na.rm = TRUE),
    pct_300 = 100 * mean(meets_300, na.rm = TRUE),
    pct_all = 100 * mean(meets_all, na.rm = TRUE),
    walk_median_m = median(walk_m, na.rm = TRUE),
    nearest_park = park_name[which.min(walk_m)]
  )

green <- suburbs |>
  left_join(tree_cover[, c("suburb_id", "tree_cover_pct")], by = "suburb_id") |>
  left_join(by_suburb, by = "suburb_id") |>
  mutate(
    # the suburb as a whole: typical home sees 3 trees, suburb canopy >= 30%,
    # typical home within 300 m of 1 ha green space
    suburb_3 = median_trees >= 3,
    suburb_30 = tree_cover_pct >= 30,
    suburb_300 = walk_median_m <= PARK_M
  ) |>
  sf::st_simplify(dTolerance = 10, preserveTopology = TRUE) |>
  sf::st_transform(4326)

missing <- green$suburb_name[is.na(green$pct_all)]
if (length(missing)) warning("No 3-30-300 score for: ", paste(missing, collapse = ", "))

# All green spaces, shown on the map; 1 ha+ ones are the "300" targets
parks_ll <- parks |>
  sf::st_simplify(dTolerance = 3, preserveTopology = TRUE) |>
  sf::st_transform(4326)
parks_ll$size <- ifelse(parks_ll$area_m2 >= 1e4, sprintf("%.1f ha", parks_ll$area_m2 / 1e4),
                        sprintf("%.0f m²", round(parks_ll$area_m2, -1)))

saveRDS(green, "data/green_suburbs.rds")
saveRDS(parks_ll, "data/parks_ll.rds")
saveRDS(sf::st_transform(homes, 4326), "data/homes.rds")

d <- sf::st_drop_geometry(green)
message("Wrote data/green_suburbs.rds (", nrow(green), " suburbs)")
message(sprintf("Homes meeting 3: %.0f%%, 30: %.0f%%, 300: %.0f%%, all three: %.0f%%",
                100 * mean(homes$meets_3, na.rm = TRUE), 100 * mean(homes$meets_30, na.rm = TRUE),
                100 * mean(homes$meets_300, na.rm = TRUE), 100 * mean(homes$meets_all, na.rm = TRUE)))
message("Suburbs meeting all three as a whole: ", sum(d$suburb_3 & d$suburb_30 & d$suburb_300, na.rm = TRUE))
