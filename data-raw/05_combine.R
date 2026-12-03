# Score every home and suburb against the 3-30-300 rule (Konijnendijk 2023) and write the
# files the app reads.
#   3   : at least 3 trees (crown >= 25 m2) within 30 m of the home
#   30  : at least 30% tree canopy in the neighbourhood
#         - per home: canopy within 150 m
#         - per suburb: canopy across the suburb
#   300 : no more than 300 m walk to an entrance of a public green space of at least 1 ha
# Measures are computed once per point; homes at the same point (units in one building)
# share them, and suburb percentages count every home.
source("data-raw/_setup.R")

suburbs <- readRDS(data_path("suburbs.rds"))
tree_cover <- readRDS(data_path("tree_cover.rds"))
point_trees <- readRDS(cache_path("point_trees.rds"))
walk <- readRDS(cache_path("walk_homes.rds"))
parks <- readRDS(data_path("parks.rds"))
entrances <- readRDS(data_path("entrances.rds"))
points <- readRDS(cache_path("points.rds"))

# Every step must have been run on the same homes
for (x in list(list("03_tree_cover.R", point_trees$point_id), list("04_park_walk.R", walk$point_id))) {
  if (!identical(x[[2]], points$point_id))
    stop(cache_path("points.rds"), " has changed since ", x[[1]], " was run; rerun it first.")
}

homes <- sf::st_drop_geometry(points)
homes <- cbind(homes, point_trees[, c("trees_30m", "canopy_nbhd")],
               walk[, c("walk_m", "walk_s", "park_id", "park_name", "entrance_id", "entrance_type",
                        "straight_m", "home_snap_m", "entrance_snap_m", "inside_park", "seg", "t")])
homes$meets_3 <- homes$trees_30m >= 3
homes$meets_30 <- homes$canopy_nbhd >= 30
homes$meets_300 <- homes$walk_m <= PARK_M
homes$rules_met <- rowSums(cbind(homes$meets_3, homes$meets_30, homes$meets_300))
homes$meets_all <- homes$meets_3 & homes$meets_30 & homes$meets_300

# share of homes (not points) meeting a rule; points with the measure missing are left out
pct <- function(ok, n) 100 * sum(n[!is.na(ok)] * ok[!is.na(ok)]) / sum(n[!is.na(ok)])
wmedian <- function(x, n) {
  o <- order(x); x <- x[o]; n <- n[o]
  keep <- !is.na(x); x <- x[keep]; n <- n[keep]
  if (!length(x)) return(NA_real_)
  x[which(cumsum(n) >= sum(n) / 2)[1]]
}
by_suburb <- do.call(rbind, lapply(split(homes, homes$suburb_id), function(h) {
  data.frame(
    suburb_id = h$suburb_id[1],
    n_points = nrow(h),
    n_homes_trees = sum(h$n_homes[!is.na(h$trees_30m)]),
    median_trees = wmedian(h$trees_30m, h$n_homes),
    pct_3 = pct(h$meets_3, h$n_homes),
    pct_30 = pct(h$meets_30, h$n_homes),
    pct_300 = pct(h$meets_300, h$n_homes),
    pct_all = pct(h$meets_all, h$n_homes),
    walk_median_m = wmedian(h$walk_m, h$n_homes),
    nearest_park = h$park_name[which.min(h$walk_m)],
    nearest_park_walk_m = suppressWarnings(min(h$walk_m, na.rm = TRUE))
  )
}))
# A suburb whose tree measures are missing for more than 5% of its homes (canopy tiles not
# downloaded yet; see GB_ALLOW_MISSING_TREES in 03_tree_cover.R) gets no tree percentages,
# so a partly covered suburb never shows a figure from a corner of it.
share <- function(x) tapply(homes$n_homes * !is.na(x), homes$suburb_id, sum) / tapply(homes$n_homes, homes$suburb_id, sum)
low3 <- by_suburb$suburb_id %in% names(which(share(homes$trees_30m) < 0.95))
low30 <- by_suburb$suburb_id %in% names(which(share(homes$canopy_nbhd) < 0.95))
by_suburb$pct_3[low3] <- NA; by_suburb$median_trees[low3] <- NA
by_suburb$pct_30[low30] <- NA
by_suburb$pct_all[low3 | low30] <- NA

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
parks_ll$n_entrances <- as.integer(table(factor(entrances$park_id, levels = parks_ll$park_id)))

# Entrances keep their METRIC_CRS coordinates for the app's on-demand routing
exy <- sf::st_coordinates(entrances)
entrances$x <- exy[, 1]
entrances$y <- exy[, 2]

# Settings each step was run with, and the checks, for the app's "How" section
settings <- list(
  homes = attr(points, "settings"),
  home_steps = attr(points, "home_steps"),
  green_space = attr(entrances, "settings"),
  routing = attr(walk, "settings"),
  trees = attr(point_trees, "settings"),
  n_trees = attr(point_trees, "n_trees"),
  canopy_tiles = attr(point_trees, "canopy_tiles"),
  checks = attr(walk, "checks"),
  n_homes = sum(homes$n_homes),
  n_points = nrow(homes),
  n_suburbs = nrow(green),
  census_dwellings = sum(suburbs$census_dwellings),
  n_homes_trees = sum(homes$n_homes[!is.na(homes$trees_30m)]),
  entrance_types = table(entrances$type),
  built = Sys.time()
)

# The app reads homes as a compact plain data frame (about 1 million rows): ids as
# factors, values rounded, and nothing it can work out itself (whether each rule is met,
# park names, Web Mercator / MGA coordinates). A home's row number is its id in the app.
app_homes <- data.frame(
  suburb_id = factor(homes$suburb_id), n_homes = homes$n_homes, label = homes$label,
  lon = round(homes$lon, 6), lat = round(homes$lat, 6),
  trees_30m = homes$trees_30m, canopy_nbhd = round(homes$canopy_nbhd, 1),
  walk_m = round(homes$walk_m, 1), park_id = factor(homes$park_id),
  entrance_id = factor(homes$entrance_id), inside_park = homes$inside_park,
  home_snap_m = round(homes$home_snap_m, 1), entrance_snap_m = round(homes$entrance_snap_m, 1),
  seg = homes$seg, t = round(homes$t, 4)
)
saveRDS(green, data_path("green_suburbs.rds"))
saveRDS(parks_ll, data_path("parks_ll.rds"))
saveRDS(app_homes, data_path("homes.rds"), compress = "xz")
saveRDS(sf::st_transform(entrances, 4326), data_path("entrances_ll.rds"))
saveRDS(settings, data_path("settings.rds"))

d <- sf::st_drop_geometry(green)
message("Wrote data/green_suburbs.rds (", nrow(green), " suburbs, ", format(sum(homes$n_homes), big.mark = ","),
        " homes at ", format(nrow(homes), big.mark = ","), " points)")
n <- homes$n_homes
message(sprintf("Homes meeting 3: %.0f%%, 30: %.0f%%, 300: %.0f%%, all three: %.0f%%",
                pct(homes$meets_3, n), pct(homes$meets_30, n), pct(homes$meets_300, n), pct(homes$meets_all, n)))
message("Suburbs meeting all three as a whole: ", sum(d$suburb_3 & d$suburb_30 & d$suburb_300, na.rm = TRUE))
