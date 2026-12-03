# Suburb boundaries: Vicmap locality polygons (Victorian Government, CC BY 4.0),
# as downloaded by election-map/scripts/fetch-geo.mjs.

# Port of titleCase() in election-map/scripts/build-geo.mjs
title_case <- function(s) {
  s <- tolower(s)
  s <- gsub("(^|[[:space:]'(-])([a-z])", "\\1\\U\\2", s, perl = TRUE)
  gsub("\\bMc([a-z])", "Mc\\U\\1", s, perl = TRUE)
}

read_suburbs <- function(path, max_km = MAX_CBD_KM) {
  loc <- sf::st_read(path, quiet = TRUE) |> sf::st_make_valid()
  nm <- ifelse(is.na(loc$gazetted_locality_name) | loc$gazetted_locality_name == "",
               loc$locality_name, loc$gazetted_locality_name)
  sub <- sf::st_sf(
    suburb_id = as.character(loc$pfi),
    suburb_name = title_case(nm),
    geometry = sf::st_geometry(loc)
  ) |> sf::st_transform(METRIC_CRS)

  cbd <- sf::st_sfc(sf::st_point(CBD_LONLAT), crs = 4326) |> sf::st_transform(METRIC_CRS)
  pos <- suppressWarnings(sf::st_point_on_surface(sf::st_geometry(sub)))
  sub$cbd_km <- as.numeric(sf::st_distance(pos, cbd)) / 1000
  sub <- sub[sub$cbd_km <= max_km, ]
  sub$area_km2 <- as.numeric(sf::st_area(sub)) / 1e6
  sub[order(sub$suburb_name), ]
}

# Evenly spread sample points ("homes") inside each suburb: per_km2 x area, clamped to
# [min_n, max_n]. These are the sampling controls in R/config.R. Points come from a regular
# grid with a random offset (seeded), so the same settings always give the same points.
sample_suburb_points <- function(sub, per_km2 = HOMES_PER_KM2, min_n = MIN_HOMES,
                                 max_n = MAX_HOMES, seed = SAMPLE_SEED) {
  set.seed(seed)
  out <- lapply(seq_len(nrow(sub)), function(i) {
    target <- min(max(round(sub$area_km2[i] * per_km2), min_n), max_n)
    g <- sf::st_geometry(sub)[i]
    pts <- NULL
    # regular sampling can return fewer points than asked for odd shapes; ask for more until we have enough
    for (k in 0:6) {
      pts <- sf::st_sample(g, size = round(target * 1.3^k), type = "regular")
      if (length(pts) >= target) break
    }
    if (length(pts) < min_n) pts <- c(pts, sf::st_sample(g, size = min_n - length(pts)))
    if (length(pts) > max_n) pts <- pts[seq_len(max_n)]
    sf::st_sf(suburb_id = sub$suburb_id[i], pt = seq_along(pts),
              home_id = paste0(sub$suburb_id[i], "-", seq_along(pts)), geometry = pts)
  })
  do.call(rbind, out)
}
