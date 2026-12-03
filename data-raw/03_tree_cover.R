# Tree canopy per home and per suburb, from one wedge-api tile (a 300 m square) centred
# on each sample home. Tiles are cached in cache/trees/ by location, so a rerun, or a
# rerun with more homes, only downloads tiles for homes that don't have one yet.
source("data-raw/_setup.R")

suburbs <- readRDS("data/suburbs.rds")
points <- readRDS("data/points.rds")
ll <- sf::st_coordinates(sf::st_transform(points, 4326))

# Reuse any cached tile centred on the home (also finds tiles saved under older names)
dir.create("cache/trees", showWarnings = FALSE, recursive = TRUE)
points$tile <- find_tiles(ll[, 1], ll[, 2], tile_index("cache/trees"))
need <- which(is.na(points$tile))
message(nrow(points) - length(need), " of ", nrow(points), " homes already have a tile")
if (length(need)) {
  new_paths <- tile_path(ll[need, 2], ll[need, 1])
  if (is.na(wedge_url())) {
    msg <- sprintf("%d homes need a canopy tile but WEDGE_API_URL is not set (see .Renviron.example).",
                   length(need))
    if (!cfg("ALLOW_MISSING_TREES", FALSE)) stop(msg, " Set GB_ALLOW_MISSING_TREES=1 to continue without them.")
    warning(msg, " Their 3 and 30 measures will be missing.")
  } else {
    failed <- fetch_tree_tiles(ll[need, 2], ll[need, 1], new_paths)
    if (length(failed)) warning(length(failed), " tiles failed; rerun the script to retry them")
  }
  points$tile[need] <- ifelse(file.exists(new_paths), new_paths, NA)
}

tiles_by_suburb <- split(points$tile, points$suburb_id)
tree_cover <- lapply(seq_len(nrow(suburbs)), function(i) {
  id <- suburbs$suburb_id[i]
  tiles <- stats::na.omit(tiles_by_suburb[[id]])
  cbind(suburb_id = id, n_tiles = length(tiles),
        canopy_cover_for_suburb(tiles, sf::st_geometry(suburbs)[i]))
}) |> bind_rows()

print(summary(tree_cover$tree_cover_pct))
saveRDS(tree_cover, "data/tree_cover.rds")

# 3-30-300 per home: trees >= MIN_CROWN_M2 crown within VIEW_M, and canopy share within
# NEIGHBOURHOOD_M. Each tile is centred on its home.
message("Counting trees around each home...")
point_trees <- lapply(seq_len(nrow(points)), function(i) {
  if (is.na(points$tile[i])) return(data.frame(trees_30m = NA_integer_, canopy_nbhd = NA_real_))
  home_tree_metrics(points$tile[i], ll[i, 1], ll[i, 2])
}) |> bind_rows()
point_trees <- cbind(sf::st_drop_geometry(points[, c("home_id", "suburb_id", "pt")]), point_trees)
attr(point_trees, "settings") <- pipeline_settings()[c("CANOPY_M", "VIEW_M", "MIN_CROWN_M2",
                                                       "NEIGHBOURHOOD_M", "TILE_RADIUS_M")]
print(summary(point_trees[, c("trees_30m", "canopy_nbhd")]))
saveRDS(point_trees, "data/point_trees.rds")
