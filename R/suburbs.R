# Suburb boundaries: Vicmap locality polygons (Victorian Government, CC BY 4.0), as
# downloaded by election-map/scripts/fetch-geo.mjs, or Queensland locality boundaries.

# Port of titleCase() in election-map/scripts/build-geo.mjs
title_case <- function(s) {
  s <- tolower(s)
  s <- gsub("(^|[[:space:]'(-])([a-z])", "\\1\\U\\2", s, perl = TRUE)
  gsub("\\bMc([a-z])", "Mc\\U\\1", s, perl = TRUE)
}

# Locality polygons of the region, as sf with suburb_id and suburb_name.
read_localities <- function() {
  switch(RG$localities, vicmap = vicmap_localities(), qld = qld_localities())
}

vicmap_localities <- function(path = "data-raw/localities.geojson") {
  if (!file.exists(path)) {
    file.copy("~/Documents/Web_projects/election-map/data/raw/localities.geojson", path)
  }
  loc <- sf::st_read(path, quiet = TRUE) |> sf::st_make_valid()
  nm <- ifelse(is.na(loc$gazetted_locality_name) | loc$gazetted_locality_name == "",
               loc$locality_name, loc$gazetted_locality_name)
  sf::st_sf(suburb_id = as.character(loc$pfi), suburb_name = title_case(nm),
            geometry = sf::st_geometry(loc))
}

# Queensland locality boundaries (Queensland Government, CC BY 4.0) near the CBD, from the
# Locality Boundaries layer of the QSCF land parcel property framework service. Cached in
# cache/<region>/localities.rds.
QLD_LOCALITY_URL <- paste0("https://spatial-gis.information.qld.gov.au/arcgis/rest/services/",
                           "PlanningCadastre/QSCF_LandParcelPropertyFramework/FeatureServer/410/query")
qld_localities <- function(path = cache_path("localities.rds"), reach_km = MAX_CBD_KM + 15) {
  if (file.exists(path)) return(readRDS(path))
  d <- reach_km / 111
  bb <- c(CBD_LONLAT[1] - d / cos(CBD_LONLAT[2] * pi / 180), CBD_LONLAT[2] - d,
          CBD_LONLAT[1] + d / cos(CBD_LONLAT[2] * pi / 180), CBD_LONLAT[2] + d)
  out <- list(); last <- 0
  repeat {
    resp <- httr2::request(QLD_LOCALITY_URL) |>
      httr2::req_url_query(where = sprintf("objectid > %.0f", last),
                           geometry = paste(sprintf("%.6f", bb), collapse = ","),
                           geometryType = "esriGeometryEnvelope", inSR = 4326,
                           spatialRel = "esriSpatialRelIntersects", outFields = "objectid,locality,loc_code,lga",
                           outSR = 4326, orderByFields = "objectid", resultRecordCount = 500, f = "geojson") |>
      httr2::req_retry(max_tries = 5, backoff = function(i) 3 * i) |>
      httr2::req_timeout(300) |>
      httr2::req_perform()
    page <- sf::st_read(httr2::resp_body_string(resp), quiet = TRUE)
    if (!nrow(page)) break
    out[[length(out) + 1]] <- page
    last <- max(page$objectid)
    if (nrow(page) < 500) break
  }
  loc <- do.call(rbind, out) |> sf::st_make_valid()
  loc <- sf::st_sf(suburb_id = paste0("qld", loc$loc_code), suburb_name = loc$locality,
                   geometry = sf::st_geometry(loc))
  saveRDS(loc, path)
  loc
}

# Localities whose centre is within `max_km` of the CBD, in METRIC_CRS.
read_suburbs <- function(loc = read_localities(), max_km = MAX_CBD_KM) {
  sub <- sf::st_transform(loc, METRIC_CRS)
  cbd <- sf::st_sfc(sf::st_point(CBD_LONLAT), crs = 4326) |> sf::st_transform(METRIC_CRS)
  pos <- suppressWarnings(sf::st_point_on_surface(sf::st_geometry(sub)))
  sub$cbd_km <- as.numeric(sf::st_distance(pos, cbd)) / 1000
  sub <- sub[sub$cbd_km <= max_km, ]
  sub$area_km2 <- as.numeric(sf::st_area(sub)) / 1e6
  sub[order(sub$suburb_name), ]
}
