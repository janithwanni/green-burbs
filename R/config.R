# Every tunable choice in the pipeline, in one place. docs/METHODS.md explains why each
# value was chosen. The scripts in data-raw/ save the values they used to
# data/settings.rds, and the app shows them.
#
# Any value marked [env] can be overridden for one run without editing this file, e.g.
#   GB_HOMES_PER_KM2=3 GB_MIN_HOMES=5 GB_MAX_HOMES=25 Rscript data-raw/run_all.R

.cfg_env <- environment()

cfg <- function(name, default) {
  v <- Sys.getenv(paste0("GB_", name), "")
  if (!nzchar(v)) return(default)
  if (is.logical(default)) return(toupper(v) %in% c("TRUE", "T", "1", "YES"))
  as.numeric(v)
}

# ---- Study area -------------------------------------------------------------------
CBD_LONLAT <- c(144.9631, -37.8136)
METRIC_CRS <- 7855              # GDA2020 / MGA zone 55, metres
MAX_CBD_KM <- 25                # suburbs whose centre is within this of the CBD

# ---- Sampling control: sample homes per suburb ---------------------------------------
# Homes are evenly spaced sample points. Each suburb gets HOMES_PER_KM2 x its area,
# clamped to [MIN_HOMES, MAX_HOMES]. The defaults give about 10,000 homes.
# The original build used 3 / 5 / 25, which gave 3,914 homes.
HOMES_PER_KM2 <- cfg("HOMES_PER_KM2", 6)   # [env] density of sample homes
MIN_HOMES <- cfg("MIN_HOMES", 20)          # [env] floor, so small suburbs still get a usable sample
MAX_HOMES <- cfg("MAX_HOMES", 400)         # [env] cap for very large, mostly non-residential suburbs
SAMPLE_SEED <- cfg("SAMPLE_SEED", 42)      # [env] fixes the grid offset, so a rebuild gives the same points

# ---- Green space ("300") ------------------------------------------------------------
MIN_PARK_M2 <- 1000             # smaller parks are dropped entirely
GREEN_SPACE_M2 <- 10000         # target green space: at least 1 ha (WHO 2017)
PARK_M <- 300                   # rule: no more than 300 m walk from home
PARK_MERGE_M <- 2               # OSM pieces closer than this are one green space

# ---- Park entrances ---------------------------------------------------------------
# A walk ends at a park entrance, not at the nearest point on the park's edge.
# Entrance types, in order of preference:
#   gate   - an OSM gate / entrance node on the park edge
#   path   - a footpath, track or street that crosses or ends at the park edge
#   street - (fallback) open street frontage, only for parks with no gate or path
#   edge   - (last resort) points on the edge, only for parks no path or street reaches
WALK_HIGHWAYS <- c("footway", "path", "pedestrian", "steps", "track", "cycleway", "bridleway",
                   "living_street", "residential", "service", "unclassified", "road",
                   "tertiary", "tertiary_link", "secondary", "secondary_link",
                   "primary", "primary_link")      # motorways and trunk roads are excluded
ENTRANCE_BARRIERS <- c("gate", "entrance", "kissing_gate", "swing_gate", "turnstile",
                       "full-height_turnstile", "lift_gate", "bollard", "cycle_barrier",
                       "stile", "chain", "block", "motorcycle_barrier")
ENTRANCE_TAG_EXCLUDE <- c("garage", "home", "shop", "staircase", "service", "emergency")
ENTRANCE_NODE_M <- 10           # a gate / entrance node counts when this close to the edge
PATH_END_M <- 5                 # a path ending this close to the edge reaches it
FRONTAGE_M <- 20                # an edge point this close to a street is open street frontage
FRONTAGE_SPACING_M <- 25        # spacing of street and edge points along the park outline
ENTRANCE_MERGE_M <- 10          # entrances of one park closer than this are one entrance
ALWAYS_USE_FRONTAGE <- cfg("ALWAYS_USE_FRONTAGE", FALSE) # [env] add street frontage to every park

# ---- Routing ----------------------------------------------------------------------
# Every home is routed to every entrance of every 1 ha+ green space within the first
# radius, and the shortest walk wins. A walk is never shorter than the straight line,
# so if the shortest walk is no longer than the radius, no entrance further out could
# beat it. Homes whose shortest walk is longer get the next radius.
SEARCH_RADII_M <- c(1000, 2500, 6000)
ROUTE_THREADS <- cfg("ROUTE_THREADS", 4)   # [env]
ROUTE_CHUNK <- 50000            # routes per call into GraphHopper (bounds Java memory)
SNAP_WARN_M <- 25               # flag walks whose ends snap further than this onto the network
APP_ROUTES_PER_HOME <- 3        # routes kept per home for the map: the best walk to each of the 3 closest parks
APP_CHOICES_PER_HOME <- 8       # parks listed per home in the app's "choices" table

# ---- Trees ("3" and "30") -------------------------------------------------------------
CANOPY_M <- 3                   # a pixel counts as tree canopy when canopy height >= this (m)
VIEW_M <- 30                    # buffer around the home for the "3 trees" rule
MIN_CROWN_M2 <- 25              # a tree counts when its crown is at least this large
NEIGHBOURHOOD_M <- 150          # radius used for the home's neighbourhood canopy
TILE_RADIUS_M <- 150            # canopy tiles are 300 m squares centred on each home

# Named list of the settings above, saved with the data so the app can show them.
pipeline_settings <- function() {
  nm <- c("MAX_CBD_KM", "HOMES_PER_KM2", "MIN_HOMES", "MAX_HOMES", "SAMPLE_SEED",
          "MIN_PARK_M2", "GREEN_SPACE_M2", "PARK_M", "PARK_MERGE_M",
          "ENTRANCE_NODE_M", "PATH_END_M", "FRONTAGE_M", "FRONTAGE_SPACING_M",
          "ENTRANCE_MERGE_M", "ALWAYS_USE_FRONTAGE", "SEARCH_RADII_M", "SNAP_WARN_M",
          "CANOPY_M", "VIEW_M", "MIN_CROWN_M2", "NEIGHBOURHOOD_M", "TILE_RADIUS_M")
  mget(nm, envir = .cfg_env)
}
