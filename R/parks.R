# Public green space from the OpenStreetMap extract, read with GDAL's OSM driver.

MIN_PARK_M2 <- 1000     # smaller parks are dropped entirely
GREEN_SPACE_M2 <- 10000 # "300" rule: nearest public green space of at least 1 ha (WHO 2017)
PARK_M <- 300           # "300" rule: no more than 300 m from home

read_osm_parks <- function(pbf) {
  q <- "SELECT osm_id, osm_way_id, name, leisure FROM multipolygons
        WHERE leisure IN ('park', 'garden', 'nature_reserve')"
  p <- sf::st_read(pbf, layer = "multipolygons", query = q, quiet = TRUE)
  p <- sf::st_transform(p, METRIC_CRS) |> sf::st_make_valid()
  p <- p[!sf::st_is_empty(p), ]
  p <- sf::st_collection_extract(p, "POLYGON")
  p$area_m2 <- as.numeric(sf::st_area(p))
  p$name[is.na(p$name) | p$name == ""] <- NA

  # OSM often maps one park as several touching polygons (e.g. sports fields within a
  # reserve). Merge pieces that touch or nearly touch (within 2 m) so size is judged on
  # the whole green space.
  merged <- sf::st_union(sf::st_buffer(p, 1)) |> sf::st_cast("POLYGON") |> sf::st_buffer(-1)
  merged <- sf::st_sf(geometry = merged) |> sf::st_make_valid()
  merged <- sf::st_collection_extract(merged, "POLYGON")
  merged$area_m2 <- as.numeric(sf::st_area(merged))
  merged <- merged[merged$area_m2 >= MIN_PARK_M2, ]

  # Name each merged space after its largest named piece
  hit <- sf::st_intersects(merged, p[!is.na(p$name), ])
  named <- p[!is.na(p$name), ]
  merged$name <- vapply(hit, function(ix) {
    if (!length(ix)) return("Unnamed park")
    named$name[ix][which.max(named$area_m2[ix])]
  }, character(1))
  merged$park_id <- sprintf("g%05d", seq_len(nrow(merged)))
  merged$is_1ha <- merged$area_m2 >= GREEN_SPACE_M2
  merged[, c("park_id", "name", "area_m2", "is_1ha")]
}
