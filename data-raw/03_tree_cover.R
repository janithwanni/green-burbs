# Tree canopy cover per suburb from sampled wedge-api tiles (300 m squares).
source("data-raw/_setup.R")

suburbs <- readRDS("data/suburbs.rds")
points <- readRDS("data/points.rds")
ll <- sf::st_coordinates(sf::st_transform(points, 4326))
points$tile <- file.path("cache/trees", paste0(points$suburb_id, "_", points$pt, ".tif"))

failed <- fetch_tree_tiles(ll[, 2], ll[, 1], points$tile)
if (length(failed)) warning(length(failed), " tiles failed; rerun the script to retry them")

tiles_by_suburb <- split(points$tile, points$suburb_id)
tree_cover <- lapply(seq_len(nrow(suburbs)), function(i) {
  id <- suburbs$suburb_id[i]
  tiles <- tiles_by_suburb[[id]]
  cbind(suburb_id = id, n_tiles = sum(file.exists(tiles)),
        canopy_cover_for_suburb(tiles, sf::st_geometry(suburbs)[i]))
}) |> bind_rows()

print(summary(tree_cover$tree_cover_pct))
saveRDS(tree_cover, "data/tree_cover.rds")

# 3-30-300 per sample point ("home"): trees >= 25 m2 crown within 30 m, and canopy
# share within 150 m. Each tile is centred on its point.
message("Counting trees around each point...")
point_trees <- lapply(seq_len(nrow(points)), function(i) {
  if (!file.exists(points$tile[i])) return(data.frame(trees_30m = NA_integer_, canopy_nbhd = NA_real_))
  home_tree_metrics(points$tile[i], ll[i, 1], ll[i, 2])
}) |> bind_rows()
point_trees <- cbind(sf::st_drop_geometry(points[, c("suburb_id", "pt")]), point_trees)
print(summary(point_trees[, c("trees_30m", "canopy_nbhd")]))
saveRDS(point_trees, "data/point_trees.rds")
