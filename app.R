# How green is my suburb? Melbourne and Brisbane suburbs against the 3-30-300 rule
# (Konijnendijk 2023, doi:10.1007/s11676-022-01523-z):
#   3 trees in view of every home, 30% canopy in every neighbourhood,
#   no more than 300 m to a public green space.
# Reads data/<region>/*.rds, built by data-raw/01..05 (one run per region, GB_REGION), and
# R/route_app.R (routes a clicked home on the walking network; needs igraph, not Java).

library(shiny)
library(bslib)
library(mapgl)
library(sf)
sf_use_s2(FALSE)

source("R/route_app.R")
source("R/config.R")
source("R/trees.R")
terra::terraOptions(progress = 0)

APP_SEARCH_M <- 3000      # a clicked home is routed over the network within this distance
APP_CHOICES <- 8          # green spaces listed per home
APP_ROUTES <- 3           # walks drawn per home

# Regions with data built (data/<region>/homes.rds)
APP_REGIONS <- names(REGIONS)[file.exists(file.path("data", names(REGIONS), "homes.rds"))]
if (!length(APP_REGIONS)) stop("No region data in data/<region>/; run data-raw/run_all.R first")

# ---- Colours -----------------------------------------------------------------------
# Suburb maps are stepped, not a smooth gradient, and split at each rule's pass line:
# red below, blue above. The blue arm is the reference sequential ramp; the red arm is the
# reference red hue at the same lightness steps, so both sides step evenly.
RED <- c("#90121b", "#da3a3d", "#f6978f")          # far below .. just below the line
BLUE <- c("#84b9f3", "#257de0", "#0f4a96")         # just above .. far above the line
SEQ_BLUE <- c("#b6d5f8", "#6aabf1", "#257de0", "#1757ac", "#0e3d7e")
NA_FILL <- "#e5e5e5"
CANOPY_FILL <- "#4d9a3a"  # tree canopy (at least 3 m tall) drawn over a selected suburb
CANOPY_EDGE <- "#2f6b22"
PARK_BIG <- "#2e9a47"   # green space >= 1 ha (counts for the 300 m rule)
PARK_SMALL <- "#9fd8a8" # smaller parks
ACCENT <- "#2e7d32"
MEETS <- "#1b64be"      # home meets the rule shown
FAILS <- "#b8262c"      # home doesn't
RULE_COLS <- c(RED[1], RED[3], BLUE[1], BLUE[3]) # homes meeting 0..3 rules

# One entry per colour-by option. `breaks` are the class boundaries; `pass` is the rule's
# line (for 3 trees and 300 m a suburb gets its tick when half its homes meet the rule,
# i.e. the typical home does). `home_rule` colours the home dots.
METRICS <- list(
  pct_all = list(label = "3-30-300", legend = "Homes meeting all three rules",
                 breaks = c(5, 10, 20, 30), cols = SEQ_BLUE, pass = NULL, home_rule = "rules_met"),
  pct_3 = list(label = "3 trees", legend = "Homes with 3+ trees within 30 m",
               breaks = c(20, 35, 50, 65, 80), cols = c(RED, BLUE), pass = 50, home_rule = "meets_3",
               pass_why = "from here half the homes, so the typical home, have 3+ trees within 30 m"),
  tree_cover_pct = list(label = "30% canopy", legend = "Suburb tree canopy",
                        breaks = c(10, 20, 30, 40, 50), cols = c(RED, BLUE), pass = 30, home_rule = "meets_30",
                        pass_why = "the 30% canopy target"),
  pct_300 = list(label = "300 m park", legend = "Homes within a 300 m walk of a 1 ha+ green space",
                 breaks = c(20, 35, 50, 65, 80), cols = c(RED, BLUE), pass = 50, home_rule = "meets_300",
                 pass_why = "from here half the homes, so the typical home, are within a 300 m walk")
)

fill_color <- function(k) {
  m <- METRICS[[k]]
  step_expr(column = k, base = m$cols[1], values = m$breaks, stops = m$cols[-1], na_color = NA_FILL)
}

# ---- Map icons ----------------------------------------------------------------------
# Homes are drawn as houses and trees as trees, so the two never look alike. Each colour of
# house is its own icon (the map picks one per home with a match expression). Icons are
# drawn here at 2x and shown at half size, so they stay sharp.
TREE_COLS <- c(yes = "#15803d", no = "#94a3b8")   # tree that counts (crown 25 m2+) / doesn't
HOUSE_COLS <- c(`0` = RULE_COLS[1], `1` = RULE_COLS[2], `2` = RULE_COLS[3], `3` = RULE_COLS[4],
                yes = MEETS, no = FAILS, na = "#9e9e9e")
ICON_DIR <- file.path(tempdir(), "gb_icons")
dir.create(ICON_DIR, showWarnings = FALSE)
draw_icon <- function(file, shape, fill, px = 40) {
  grDevices::png(file, width = px, height = px, bg = "transparent")
  grid::grid.newpage()
  edge <- grid::gpar(fill = fill, col = "white", lwd = 2.5, linejoin = "round")
  if (shape == "house") {
    grid::grid.polygon(x = c(.14, .14, .5, .86, .86), y = c(.1, .55, .9, .55, .1), gp = edge)
    grid::grid.rect(x = .5, y = .22, width = .16, height = .24, gp = grid::gpar(fill = "white", col = NA))
  } else {
    grid::grid.rect(x = .5, y = .2, width = .14, height = .32, gp = grid::gpar(fill = "#6b4423", col = "white", lwd = 1.5))
    grid::grid.circle(x = .5, y = .6, r = .36, gp = edge)
  }
  grDevices::dev.off()
  file
}
ICONS <- c(
  stats::setNames(vapply(names(HOUSE_COLS), function(k) draw_icon(file.path(ICON_DIR, paste0("house-", k, ".png")), "house", HOUSE_COLS[[k]]), ""),
                  paste0("house-", names(HOUSE_COLS))),
  stats::setNames(vapply(names(TREE_COLS), function(k) draw_icon(file.path(ICON_DIR, paste0("tree-", k, ".png")), "tree", TREE_COLS[[k]]), ""),
                  paste0("tree-", names(TREE_COLS)))
)
icon_img <- function(id, h = 14) tags$img(src = base64enc::dataURI(file = ICONS[[id]], mime = "image/png"),
                                          height = h, style = "vertical-align:-2px")

# House icon per home: how many rules it meets (3-30-300), or whether it meets the rule shown
home_icon <- function(k) {
  r <- METRICS[[k]]$home_rule
  if (r == "rules_met") return(match_expr("rules_met", values = 0:3, stops = paste0("house-", 0:3)))
  match_expr(r, values = c("yes", "no"), stops = c("house-yes", "house-no"), default = "house-na")
}
ICON_SIZE <- interpolate(property = "zoom", values = c(12, 15, 18), stops = c(0.25, 0.45, 0.8))

# Suburb trees (canopy polygons and treetops), built on first view and kept for every session
.suburb_trees <- new.env()
suburb_trees <- function(g, id) {
  key <- paste(g$id, id)
  if (!is.null(.suburb_trees[[key]])) return(.suburb_trees[[key]])
  poly <- sf::st_transform(g$suburbs[g$suburbs$suburb_id == id, ], 3857)
  r <- tryCatch(canopy_over(poly, g$mosaic), error = function(e) { message("canopy_over: ", conditionMessage(e)); NULL })
  if (is.null(r)) return(NULL)
  out <- tryCatch(suburb_tree_layers(poly, r$r, file.path("cache", "treetops")),
                  error = function(e) { message("suburb_tree_layers: ", conditionMessage(e)); NULL })
  if (!is.null(out)) { out$source <- r$source; assign(key, out, envir = .suburb_trees) }
  out
}

# ---- Region data --------------------------------------------------------------------
# Each region is loaded once, on first use, and shared by every session.
.regions <- new.env()
get_region <- function(id) {
  if (!is.null(.regions[[id]])) return(.regions[[id]])
  dir <- file.path("data", id)
  g <- list(id = id, name = REGIONS[[id]]$name, state = REGIONS[[id]]$state)
  g$suburbs <- readRDS(file.path(dir, "green_suburbs.rds"))
  g$parks <- readRDS(file.path(dir, "parks_ll.rds"))
  g$entrances <- readRDS(file.path(dir, "entrances_ll.rds"))
  g$settings <- readRDS(file.path(dir, "settings.rds"))
  g$anet <- read_app_network(file.path(dir, "walk_network.rds"))
  g$graph <- walk_graph(g$anet)
  g$mosaic <- mosaic_path(id)

  # What homes.rds leaves out to stay small: the row number is the home's id
  h <- readRDS(file.path(dir, "homes.rds"))
  h$point_id <- seq_len(nrow(h))
  h$suburb_id <- as.character(h$suburb_id)
  h$park_id <- as.character(h$park_id)
  h$entrance_id <- as.character(h$entrance_id)
  xy <- sf_project("EPSG:4326", sprintf("EPSG:%d", g$anet$crs), cbind(h$lon, h$lat))
  h$x <- xy[, 1]
  h$y <- xy[, 2]
  h$park_name <- g$parks$name[match(h$park_id, g$parks$park_id)]
  h$entrance_type <- ifelse(h$inside_park, "inside", g$entrances$type[match(h$entrance_id, g$entrances$entrance_id)])
  h$meets_3 <- h$trees_30m >= 3
  h$meets_30 <- h$canopy_nbhd >= 30
  h$meets_300 <- h$walk_m <= g$settings$routing$PARK_M
  h$rules_met <- rowSums(cbind(h$meets_3, h$meets_30, h$meets_300), na.rm = TRUE)
  g$homes <- h
  g$homes_by_suburb <- split(seq_len(nrow(h)), h$suburb_id)
  g$ents <- st_drop_geometry(g$entrances)[, c("entrance_id", "park_id", "type", "seg", "t", "snap_m", "x", "y")]

  # The full-build treetops are loaded on the first tree click, not at start. They keep the
  # app's tree count aligned with the rule value; the local crop supplies the actual crown
  # polygons. Without the cache the tree view falls back to the local detector.
  g$tree_tops <- local({
    tops <- NULL; loaded <- FALSE
    f <- file.path("cache", id, "treetops.rds")
    function() {
      if (!loaded) { loaded <<- TRUE; tops <<- if (file.exists(f)) readRDS(f) else NULL }
      tops
    }
  })

  s <- g$suburbs
  for (k in names(METRICS)) {
    s[[paste0("rank_", k)]] <- rank(-s[[k]], ties.method = "min", na.last = "keep")
    s[[paste0("tip_", k)]] <- sprintf("<b>%s</b><br>%s", s$suburb_name, fmt_pct(s[[k]]))
  }
  g$suburbs <- s
  g$N <- nrow(s)
  g$bounds <- unname(st_bbox(s))

  g$parks$kind <- ifelse(g$parks$is_1ha, "1 ha or more", "Under 1 ha")
  g$parks$tip <- sprintf("<b>%s</b><br>%s%s", g$parks$name, g$parks$size,
                         ifelse(g$parks$is_1ha, " · counts for the 300 m rule", ""))
  g$entrances$tip <- sprintf("<b>Entrance: %s</b><br>%s<br>%s", tolower(ENTRANCE_TYPES[g$entrances$type]),
                             g$entrances$detail, g$parks$name[match(g$entrances$park_id, g$parks$park_id)])
  assign(id, g, envir = .regions)
  g
}

# How a walk's end point was found; see docs/METHODS.md
ENTRANCE_TYPES <- c(gate = "Mapped gate or entrance", path = "Path or street meets the park edge",
                    street = "Open street frontage", edge = "Park edge (no path reaches it)",
                    inside = "Home is inside the green space")
# the same, as a phrase: "ending at ..."
ENTRANCE_PHRASE <- c(gate = "a mapped gate or entrance", path = "a point where a path or street meets the park edge",
                     street = "open street frontage (no path into this park is mapped)",
                     edge = "a point on the park edge (no path or street reaches this park)",
                     inside = "the green space itself")
ENTRANCE_SHORT <- c(gate = "via a gate", path = "via a path", street = "via street frontage",
                    edge = "via an edge point", inside = "inside")
ENTRANCE_COLS <- c(gate = "#7c3aed", path = "#0f766e", street = "#d97706", edge = "#6b7280")

fmt_m <- function(m) ifelse(m >= 1000, sprintf("%.1f km", m / 1000), sprintf("%.0f m", round(m, -1)))
fmt_min <- function(s) sprintf("%.0f min", pmax(1, round(s / 60)))
fmt_walk <- function(m, s) ifelse(m == 0, "Inside the green space", sprintf("%s walk · %s", fmt_m(m), fmt_min(s)))
fmt_pct <- function(x) sprintf("%.0f%%", x)
tick <- function(ok) if (isTRUE(ok)) "✓" else "✗"

# Homes of one suburb as sf, for the map
suburb_homes <- function(g, id) {
  h <- g$homes[g$homes_by_suburb[[id]], ]
  h$tip <- sprintf(
    "<b>%s</b><br>%d of 3 rules met: %s %s trees · %s %s canopy · %s %s walk<br><i>Click for its 3 trees, 30%% canopy circle and 300 m walk</i>",
    htmltools::htmlEscape(h$label), h$rules_met,
    vapply(h$meets_3, tick, ""), ifelse(is.na(h$trees_30m), "?", h$trees_30m),
    vapply(h$meets_30, tick, ""), ifelse(is.na(h$canopy_nbhd), "?", fmt_pct(h$canopy_nbhd)),
    vapply(h$meets_300, tick, ""), ifelse(is.na(h$walk_m), "?", fmt_m(h$walk_m))
  )
  yn <- function(x) ifelse(is.na(x), "na", ifelse(x, "yes", "no"))
  h$meets_3 <- yn(h$meets_3); h$meets_30 <- yn(h$meets_30); h$meets_300 <- yn(h$meets_300)
  st_as_sf(h[, c("point_id", "rules_met", "meets_3", "meets_30", "meets_300", "tip", "lon", "lat")],
           coords = c("lon", "lat"), crs = 4326)
}

# Walks from one home, routed on demand over the network: the best entrance of each green
# space reached, and the walks to the closest few
home_walk <- function(g, h) {
  radius <- max(APP_SEARCH_M, 1.5 * h$walk_m + 500, na.rm = TRUE)
  ch <- home_choices(g$graph, g$anet, list(seg = h$seg, t = h$t, x = h$x, y = h$y), g$ents, radius,
                     n_choices = APP_CHOICES, n_routes = APP_ROUTES)
  ch$choices$park_name <- g$parks$name[match(ch$choices$park_id, g$parks$park_id)]
  r <- ch$routes
  if (nrow(r)) {
    r$park_name <- g$parks$name[match(r$park_id, g$parks$park_id)]
    r$walk_s <- r$walk_m / (g$settings$routing$WALK_KMH / 3.6)
    r$tip <- sprintf("<b>%s</b><br>%s<br>to: %s<br>choice %d for this home",
                     htmltools::htmlEscape(r$park_name), fmt_walk(r$walk_m, r$walk_s),
                     tolower(ENTRANCE_TYPES[r$type]), r$rank)
    conn <- st_sf(rank = r$rank, geometry = st_transform(r$connectors, 4326))
    r$connectors <- NULL
    ch$routes <- st_transform(r, 4326)
    ch$connectors <- conn[!st_is_empty(conn), ]
  }
  ch$radius <- radius
  ch
}

# ---- UI ---------------------------------------------------------------------

css <- "
html, body { height: 100%; }
.app { display: flex; height: 100vh; }
.map-wrap { position: relative; flex: 1; min-width: 0; }
.panel { width: 360px; flex: none; border-left: 1px solid #e6e6e6; background: #fff;
         display: flex; flex-direction: column; overflow: hidden; }
.panel-head { padding: 20px 20px 8px; }
.panel-head h1 { font-size: 1.15rem; font-weight: 600; margin: 0 0 2px; }
.panel-head .sub { color: #777; font-size: .85rem; margin-bottom: 14px; }
.panel-body { padding: 4px 20px 20px; overflow-y: auto; flex: 1; }
.panel .selectize-input { border-radius: 8px; padding: 8px 12px; box-shadow: none; }
.muted { color: #777; font-size: .8rem; }
.section-label { color: #777; font-size: .72rem; text-transform: uppercase; letter-spacing: .06em;
                 margin: 18px 0 6px; }
.rank-list { list-style: none; padding: 0; margin: 0; }
.rank-list li { display: flex; justify-content: space-between; padding: 6px 8px; border-radius: 6px;
                cursor: pointer; font-size: .9rem; }
.rank-list li:hover { background: #f1f5fb; }
.rank-list .n { color: #999; width: 2.2em; display: inline-block; }
.rank-list .v { color: #444; font-variant-numeric: tabular-nums; }
.suburb-name { font-size: 1.5rem; font-weight: 600; margin: 8px 0 0; }
.headline { margin: 6px 0 16px; color: #444; }
.headline b { font-size: 1.6rem; color: #1f4a80; margin-right: 4px; }
.rule { display: grid; grid-template-columns: 26px 1fr auto; gap: 2px 8px; padding: 12px 0;
        border-bottom: 1px solid #f0f0f0; align-items: baseline; }
.rule .tick { font-weight: 700; font-size: 1rem; }
.rule .tick.ok { color: #15803d; } .rule .tick.no { color: #c2410c; }
.rule .k { font-weight: 600; }
.rule .v { font-weight: 600; font-variant-numeric: tabular-nums; white-space: nowrap; }
.rule .d { grid-column: 2 / 4; color: #777; font-size: .82rem; }
.park { padding: 12px 0; border-bottom: 1px solid #f0f0f0; }
.park .k { color: #555; font-size: .85rem; }
.park .name { font-weight: 600; margin-top: 2px; }
.park .d { color: #777; font-size: .85rem; }
.back { display: inline-block; margin-top: 4px; color: ACCENT; text-decoration: none; font-size: .9rem; }
.note { margin-top: 18px; }
.metric-toggle { position: absolute; top: 12px; left: 12px; z-index: 5; background: #fff;
                 border-radius: 10px; padding: 4px; box-shadow: 0 1px 4px rgba(0,0,0,.15); }
.metric-toggle .shiny-input-container { margin: 0; width: auto; }
.metric-toggle .control-label { display: none; }
.metric-toggle .shiny-options-group { display: flex; gap: 2px; }
.metric-toggle .radio-inline { margin: 0 !important; padding: 0 !important; }
.metric-toggle input { display: none; }
.metric-toggle .radio-inline span { display: block; padding: 6px 12px; border-radius: 7px; cursor: pointer;
                                    font-size: .85rem; color: #444; white-space: nowrap; }
.metric-toggle input:checked + span { background: #1f4a80; color: #fff; }
.legend-box { position: absolute; top: 60px; left: 12px; z-index: 5; background: #fff; border-radius: 8px;
              padding: 8px 10px; box-shadow: 0 1px 4px rgba(0,0,0,.15); font-size: .75rem; color: #555; width: 250px; }
.steps { display: flex; gap: 2px; margin: 6px 0 2px; }
.steps .st { flex: 1; height: 10px; }
.steps .st:first-child { border-radius: 3px 0 0 3px; } .steps .st:last-child { border-radius: 0 3px 3px 0; }
.steps .st.pass { box-shadow: -2px 0 0 #111; }
.step-labels { position: relative; height: 13px; font-size: .68rem; color: #666; font-variant-numeric: tabular-nums; }
.step-labels span { position: absolute; top: 0; transform: translateX(-50%); white-space: nowrap; }
.step-labels span.pass { color: #111; font-weight: 600; }
.pass-note { display: flex; justify-content: space-between; font-size: .7rem; margin-top: 3px; }
.pass-note .no { color: #b8262c; } .pass-note .ok { color: #1b64be; }
.region-toggle .shiny-options-group { display: flex; gap: 4px; }
.region-toggle .radio-inline { margin: 0 !important; padding: 0 !important; }
.region-toggle input { display: none; }
.region-toggle .radio-inline span { display: block; padding: 4px 12px; border-radius: 7px; cursor: pointer;
                                    font-size: .85rem; color: #444; border: 1px solid #e3e3e3; }
.region-toggle input:checked + span { background: #1f4a80; color: #fff; border-color: #1f4a80; }
.region-toggle .shiny-input-container { margin: 0 0 10px; }
.key { margin-top: 6px; display: flex; align-items: center; gap: 6px; }
.key .sw { display: inline-block; width: 14px; height: 10px; border-radius: 2px; }
.key .ln { display: inline-block; width: 18px; height: 3px; background: #1b3a1f; border-radius: 2px; }
.key .dot { display: inline-block; width: 10px; height: 10px; border-radius: 50%; border: 1.5px solid #fff;
            box-shadow: 0 0 0 1px #999; }
.dots { display: flex; gap: 8px; flex-wrap: wrap; }
.key .dash { display: inline-block; width: 18px; border-top: 2px dashed #1b3a1f; }
.key .ent { display: inline-block; width: 8px; height: 8px; border-radius: 50%; border: 1px solid #fff;
            box-shadow: 0 0 0 1px #999; }
.key .ring { display: inline-block; width: 12px; height: 12px; border-radius: 50%; border: 2px solid; background: transparent; }
.key .num { display: inline-block; width: 14px; height: 14px; border-radius: 50%; background: #15803d; color: #fff;
            font-size: .55rem; font-weight: 700; line-height: 14px; text-align: center; }
.choices.trees td:first-child, .choices.trees th:first-child { width: 18px; }
.choices { width: 100%; font-size: .82rem; border-collapse: collapse; margin-top: 6px; }
.choices th { color: #777; font-weight: 500; text-align: left; padding: 4px 4px; border-bottom: 1px solid #eee; }
.choices td { padding: 5px 4px; border-bottom: 1px solid #f3f3f3; vertical-align: top; }
.choices td.n { text-align: right; font-variant-numeric: tabular-nums; white-space: nowrap; }
.choices tr.win td { font-weight: 600; background: #f0faf2; }
.tag { display: inline-block; font-size: .68rem; padding: 0 5px; border-radius: 4px; background: #eef2f7;
       color: #445; margin-left: 4px; font-weight: 500; }
.explain { font-size: .85rem; color: #333; line-height: 1.45; margin: 6px 0 4px; }
.warnbox { font-size: .8rem; background: #fff7ed; border: 1px solid #fed7aa; border-radius: 6px;
           padding: 6px 8px; margin-top: 8px; color: #7c2d12; }
details.how { margin-top: 14px; font-size: .8rem; color: #555; }
details.how summary { cursor: pointer; font-weight: 600; color: #333; }
details.how table { width: 100%; border-collapse: collapse; margin: 6px 0 10px; }
details.how td { padding: 3px 2px; border-bottom: 1px solid #f3f3f3; vertical-align: top; }
details.how td:last-child { text-align: right; white-space: nowrap; font-variant-numeric: tabular-nums; }
details.how h4 { font-size: .75rem; text-transform: uppercase; letter-spacing: .05em; color: #777; margin: 12px 0 2px; }
"
css <- gsub("ACCENT", ACCENT, css)

ui <- page_fillable(
  title = "How green is my suburb?",
  padding = 0,
  theme = bs_theme(version = 5, primary = ACCENT, base_font = font_google("Inter"),
                   "body-color" = "#222"),
  tags$head(tags$style(HTML(css))),
  div(class = "app",
    div(class = "map-wrap",
      maplibreOutput("map", height = "100%"),
      div(class = "metric-toggle",
        radioButtons("metric", NULL, inline = TRUE, selected = "pct_all",
                     choiceNames = lapply(names(METRICS), \(k) METRICS[[k]]$label),
                     choiceValues = names(METRICS))
      ),
      div(class = "legend-box", uiOutput("legend"))
    ),
    div(class = "panel",
      div(class = "panel-head",
        h1("How green is my suburb?"),
        div(class = "sub", textOutput("subtitle", inline = TRUE)),
        if (length(APP_REGIONS) > 1)
          div(class = "region-toggle",
              radioButtons("region", NULL, inline = TRUE, selected = APP_REGIONS[1],
                           choiceNames = lapply(APP_REGIONS, \(r) REGIONS[[r]]$name), choiceValues = APP_REGIONS)),
        selectizeInput("search", NULL, width = "100%", choices = NULL,
                       options = list(placeholder = "Search a suburb"))
      ),
      div(class = "panel-body", uiOutput("panel"))
    )
  )
)

# ---- Server -------------------------------------------------------------------

server <- function(input, output, session) {
  selected <- reactiveVal(NULL) # suburb_id
  rg <- reactive(get_region(input$region %||% APP_REGIONS[1]))

  output$subtitle <- renderText(sprintf("%s suburbs against the 3-30-300 rule", rg()$name))

  # A new region starts from its overview: clear the selection and refill the search box
  observeEvent(rg(), {
    selected(NULL)
    updateSelectizeInput(session, "search", choices = c("", sort(rg()$suburbs$suburb_name)), selected = "",
                         server = TRUE)
  })

  output$map <- renderMaplibre({
    g <- rg()
    k <- isolate(input$metric) %||% "pct_all"
    m <- maplibre(style = carto_style("positron"), bounds = g$bounds)
    for (id in names(ICONS)) m <- add_image(m, id, ICONS[[id]], pixel_ratio = 2)
    m |>
      add_navigation_control(position = "bottom-right", show_compass = FALSE) |>
      add_fill_layer(
        id = "suburbs", source = g$suburbs,
        fill_color = fill_color(k), fill_opacity = 0.8,
        tooltip = paste0("tip_", k),
        before_id = "road_service_case"
      ) |>
      # Parks are always shown, above the suburb shading
      add_fill_layer(
        id = "parks", source = g$parks,
        fill_color = match_expr("kind", values = c("1 ha or more", "Under 1 ha"),
                                stops = c(PARK_BIG, PARK_SMALL), default = PARK_SMALL),
        fill_opacity = 0.85, fill_outline_color = "#1e6b33", tooltip = "tip",
        hover_options = list(fill_opacity = 1), before_id = "road_service_case"
      ) |>
      add_line_layer(id = "suburb-lines", source = g$suburbs, line_color = "#ffffff",
                     line_width = 0.8, line_opacity = 0.9) |>
      add_line_layer(id = "selected-line", source = g$suburbs, line_color = "#111111",
                     line_width = 2.4, filter = list("==", list("get", "suburb_id"), ""))
  })

  observeEvent(input$metric, {
    p <- maplibre_proxy("map") |>
      set_paint_property("suburbs", "fill-color", fill_color(input$metric)) |>
      set_tooltip("suburbs", paste0("tip_", input$metric))
    if (!is.null(selected())) p <- tryCatch(set_layout_property(p, "homes", "icon-image", home_icon(input$metric)),
                                            error = function(e) p)
  }, ignoreInit = TRUE)

  output$legend <- renderUI({
    k <- input$metric
    m <- METRICS[[k]]
    lo <- c(0, m$breaks)
    hi <- c(m$breaks, 100)
    pass_i <- if (is.null(m$pass)) NA else match(m$pass, lo)
    steps <- div(class = "steps", lapply(seq_along(m$cols), function(i)
      span(class = paste("st", if (isTRUE(i == pass_i)) "pass"), style = sprintf("background:%s", m$cols[i]),
           title = sprintf("%g-%g%%", lo[i], hi[i]))))
    # label each boundary between steps, at that boundary
    n <- length(m$cols)
    labels <- div(class = "step-labels", lapply(seq_along(m$breaks), function(i)
      span(class = if (isTRUE(m$breaks[i] == m$pass)) "pass", style = sprintf("left:%.2f%%", 100 * i / n),
           fmt_pct(m$breaks[i]))))
    home_key <- if (m$home_rule == "rules_met") {
      div(class = "key dots", "Homes:",
          lapply(3:0, \(i) span(icon_img(paste0("house-", i)), sprintf("%d rule%s", i, if (i == 1) "" else "s"))))
    } else {
      div(class = "key dots", "Homes:",
          span(icon_img("house-yes"), "meet this rule"), span(icon_img("house-no"), "don't"))
    }
    suburb_key <- tagList(
      div(class = "key", span(class = "sw", style = sprintf("background:%s;opacity:.7;border:1px solid %s", CANOPY_FILL, CANOPY_EDGE)),
          sprintf("Tree canopy, at least %g m tall", CANOPY_M)),
      div(class = "key", icon_img("tree-yes"), sprintf("Tree with a crown of %g m²+ (zoom in)", MIN_CROWN_M2))
    )
    tree_key <- tagList(
      div(class = "key", span(class = "sw", style = "background:#86efac;border:1px solid #16a34a"),
          sprintf("Canopy at least %g m tall", CANOPY_M)),
      div(class = "key", span(class = "sw", style = "background:#15803d"),
          sprintf("Counted tree crown (%g m²+)", MIN_CROWN_M2)),
      div(class = "key", span(class = "sw", style = "background:#94a3b8"),
          "Crown not counted (small or above the rule count)"),
      div(class = "key", span(class = "ring", style = "border-color:#1d4ed8"),
          sprintf("%g m tree search", VIEW_M)),
      div(class = "key", span(class = "ring", style = "border-color:#b45309"),
          sprintf("%g m canopy circle (30%% rule)", NEIGHBOURHOOD_M)),
      div(class = "key", icon_img("tree-yes"), icon_img("tree-no"), "Tree top: counted / not counted"),
      div(class = "key", span(class = "num", "1"), "First 3 counted trees numbered")
    )
    walk_key <- tagList(
      div(class = "key", span(class = "ln"), "Walk to this home's nearest 1 ha+ green space entrance"),
      div(class = "key", span(class = "dash"), "Off the path network (counted at the park end only)"),
      div(class = "key dots", "Entrances:",
          lapply(names(ENTRANCE_COLS), \(t) span(span(class = "ent", style = sprintf("background:%s", ENTRANCE_COLS[[t]])),
                                               paste0(" ", t))))
    )
    tagList(
      div(tags$b(m$legend)),
      steps, labels,
      if (!is.null(m$pass)) tagList(
        div(class = "pass-note", span(class = "no", "✗ misses the rule"), span(class = "ok", "meets it ✓")),
        div(class = "muted", sprintf("Line at %s%%: %s.", m$pass, m$pass_why))),
      if (k == "tree_cover_pct")
        div(class = "muted", "Whole suburb; each home is judged on its own 150 m circle."),
      div(class = "key", span(class = "sw", style = sprintf("background:%s", PARK_BIG)), "Green space, 1 ha or more"),
      div(class = "key", span(class = "sw", style = sprintf("background:%s", PARK_SMALL)), "Smaller park"),
      if (!is.null(selected())) {
        if (!is.null(home_sel()) && identical(home_view(), "trees")) tagList(tree_key, home_key)
        else if (!is.null(home_sel())) tagList(walk_key, home_key, suburb_key)
        else tagList(home_key, suburb_key)
      } else {
        div(class = "muted", "Click a suburb, then a home, to see its own 3 trees, 30% canopy circle and 300 m walk.")
      }
    )
  })

  # Selection: map click, search box, ranking list; clicking a home shows its choices
  home_sel <- reactiveVal(NULL) # point_id

  observeEvent(input$map_feature_click, {
    f <- input$map_feature_click
    if (!is.null(f) && identical(f$layer, "homes")) home_sel(as.integer(f$properties$point_id))
  })
  observeEvent(input$map_click, {
    s <- rg()$suburbs
    pt <- st_sfc(st_point(c(input$map_click$lng, input$map_click$lat)), crs = 4326)
    hit <- st_intersects(pt, s)[[1]]
    if (length(hit)) selected(s$suburb_id[hit[1]])
  })
  observeEvent(input$search, {
    s <- rg()$suburbs
    if (nzchar(input$search) && input$search %in% s$suburb_name) selected(s$suburb_id[match(input$search, s$suburb_name)])
  })
  observeEvent(input$pick, selected(input$pick))
  observeEvent(input$back, {
    selected(NULL)
    updateSelectizeInput(session, "search", selected = "")
  })
  observeEvent(input$back_home, home_sel(NULL))
  observeEvent(selected(), home_sel(NULL), ignoreNULL = FALSE)

  # The clicked home, its walks, and (only when asked) its trees. The tree view is lazy:
  # opening a home stays on the 300 m walk, and the canopy is read when the user switches.
  home_view <- reactiveVal("walk")
  observeEvent(home_sel(), home_view("walk"), ignoreNULL = FALSE)

  home_info <- reactive({
    pid <- home_sel()
    if (is.null(pid)) return(NULL)
    g <- rg()
    h <- g$homes[pid, ]
    list(home = h, walk = if (isTRUE(h$inside_park) || is.na(h$walk_m)) NULL else home_walk(g, h))
  })

  home_detail <- reactive({
    pid <- home_sel()
    if (is.null(pid)) return(NULL)
    g <- rg()
    h <- g$homes[pid, ]
    withProgress(message = "Reading canopy heights around this home...", value = 0.2, {
      r <- tryCatch(canopy_around(h$lon, h$lat, HOME_DETAIL_M, mosaic_file = g$mosaic), error = function(e) {
        message("canopy_around: ", conditionMessage(e)); NULL
      })
      d <- if (is.null(r)) NULL else tryCatch(
        home_tree_detail(r$r, h$lon, h$lat, trees = g$tree_tops(), n_rule = h$trees_30m), error = function(e) {
        message("home_tree_detail: ", conditionMessage(e)); NULL
      })
      if (!is.null(d)) d$source <- r$source
      d
    })
  })

  observeEvent(input$show_trees, home_view("trees"))
  observeEvent(input$show_walk, home_view("walk"))

  SUBURB_LAYERS <- c("route-parks", "entrances", "homes", "suburb-canopy", "suburb-trees")
  HOME_LAYERS <- c("home-parks", "home-ent", "home-alt", "home-conn", "home-best", "home-pin",
                   "home-nbhd", "home-view", "home-canopy", "home-crown", "home-tree", "home-tree-label")

  observeEvent(selected(), ignoreNULL = FALSE, {
    p <- maplibre_proxy("map")
    for (id in c(HOME_LAYERS, SUBURB_LAYERS)) p <- clear_layer(p, id)
    id <- selected()
    g <- isolate(rg())
    if (is.null(id)) {
      p |>
        set_filter("selected-line", list("==", list("get", "suburb_id"), "")) |>
        set_paint_property("suburbs", "fill-opacity", 0.8) |>
        set_paint_property("parks", "fill-opacity", 0.85) |>
        fit_bounds(g$bounds, animate = TRUE)
      return()
    }
    sub <- g$suburbs[g$suburbs$suburb_id == id, ]
    h <- suburb_homes(g, id)
    # the green spaces this suburb's homes walk to, and their entrances
    near <- unique(g$homes$park_id[g$homes_by_suburb[[id]]])
    pk <- g$parks[g$parks$park_id %in% near, ]
    ent <- g$entrances[g$entrances$park_id %in% near, ]
    st <- withProgress(message = sprintf("Drawing the trees of %s...", sub$suburb_name), value = 0.3,
                       suburb_trees(g, id))
    p <- p |>
      set_filter("selected-line", list("==", list("get", "suburb_id"), id)) |>
      set_paint_property("suburbs", "fill-opacity",
                         list("case", list("==", list("get", "suburb_id"), id), 0.3, 0.2)) |>
      # parks recede so the tree canopy inside them shows
      set_paint_property("parks", "fill-opacity", 0.35)
    # all the suburb's canopy (at least 3 m tall) and its trees, under the homes
    if (!is.null(st$canopy))
      p <- add_fill_layer(p, id = "suburb-canopy", source = st$canopy, fill_color = CANOPY_FILL,
                          fill_opacity = 0.55, fill_outline_color = CANOPY_EDGE)
    p <- p |>
      add_line_layer(id = "route-parks", source = pk, line_color = "#14532d", line_width = 2.2) |>
      add_circle_layer(id = "entrances", source = ent, circle_radius = 3,
                       circle_color = match_expr("type", values = names(ENTRANCE_COLS),
                                                 stops = unname(ENTRANCE_COLS)),
                       circle_stroke_color = "#ffffff", circle_stroke_width = 1, tooltip = "tip",
                       min_zoom = 14)
    if (!is.null(st$trees))
      p <- add_symbol_layer(p, id = "suburb-trees", source = st$trees, icon_image = "tree-yes",
                            icon_size = ICON_SIZE, icon_allow_overlap = TRUE, icon_ignore_placement = TRUE,
                            tooltip = "tip", min_zoom = 14)
    p |>
      add_symbol_layer(id = "homes", source = h, icon_image = home_icon(isolate(input$metric) %||% "pct_all"),
                       icon_size = ICON_SIZE, icon_allow_overlap = TRUE, icon_ignore_placement = TRUE,
                       tooltip = "tip") |>
      fit_bounds(unname(st_bbox(sub)), animate = TRUE)
  })

  # One home: either the 300 m walks to its closest green spaces, or the trees and canopy
  # behind its "3" and "30" measures. The view is switched from the panel.
  observeEvent(list(home_sel(), home_view()), ignoreNULL = FALSE, {
    p <- maplibre_proxy("map")
    for (id in HOME_LAYERS) p <- clear_layer(p, id)
    p <- tryCatch(set_paint_property(p, "homes", "icon-opacity",
                                     if (is.null(home_sel())) 1 else if (identical(home_view(), "trees")) 0.15 else 0.35),
                  error = function(e) p)
    info <- home_info()
    if (is.null(info)) return()
    h <- info$home
    pin <- st_as_sf(h[, c("point_id", "lon", "lat")], coords = c("lon", "lat"), crs = 4326)

    if (identical(home_view(), "trees")) {
      d <- home_detail()
      if (is.null(d)) {
        add_circle_layer(p, id = "home-pin", source = pin, circle_radius = 9, circle_color = "#111111",
                         circle_stroke_color = "#ffffff", circle_stroke_width = 3)
        return()
      }
      # the rule count is authoritative; never number more trees than it reports
      if (!is.null(d$trees) && !is.na(h$trees_30m)) {
        cap <- min(3, h$trees_30m)
        d$trees$label[!is.na(d$trees$n) & d$trees$n > cap] <- ""
      }
      p <- p |>
        add_fill_layer(id = "home-nbhd", source = d$nbhd, fill_color = "#f59e0b", fill_opacity = 0.06,
                       fill_outline_color = "#b45309") |>
        add_fill_layer(id = "home-view", source = d$view, fill_color = "#2563eb", fill_opacity = 0.08,
                       fill_outline_color = "#1d4ed8")
      if (!is.null(d$canopy))
        p <- add_fill_layer(p, id = "home-canopy", source = d$canopy, fill_color = "#86efac",
                            fill_opacity = 0.5, fill_outline_color = "#16a34a")
      if (!is.null(d$crowns))
        p <- add_fill_layer(p, id = "home-crown", source = d$crowns,
                            fill_color = match_expr("counted", values = c("yes", "no"),
                                                    stops = c("#15803d", "#94a3b8")),
                            fill_opacity = 0.8, fill_outline_color = "#ffffff")
      if (!is.null(d$trees)) {
        p <- add_symbol_layer(p, id = "home-tree", source = d$trees,
                              icon_image = match_expr("counted", values = c("yes", "no"), stops = c("tree-yes", "tree-no")),
                              icon_size = 0.6, icon_allow_overlap = TRUE, icon_ignore_placement = TRUE, tooltip = "tip")
        lab <- d$trees[d$trees$label != "", ]
        if (nrow(lab))
          p <- add_symbol_layer(p, id = "home-tree-label", source = lab, text_field = "label",
                                text_size = 13, text_color = "#ffffff", text_halo_color = "#14532d",
                                text_halo_width = 2, text_allow_overlap = TRUE, text_offset = c(0, -1.3))
      }
      p <- add_circle_layer(p, id = "home-pin", source = pin, circle_radius = 9, circle_color = "#111111",
                            circle_stroke_color = "#ffffff", circle_stroke_width = 3)
      fit_bounds(p, unname(st_bbox(d$nbhd)), animate = TRUE, padding = 40)
    } else {
      hw <- info$walk
      if (!is.null(hw) && nrow(hw$choices)) {
        rr <- hw$routes
        g <- rg()
        ent <- g$entrances[g$entrances$park_id %in% hw$choices$park_id, ]
        pk <- g$parks[g$parks$park_id %in% hw$choices$park_id, ]
        p <- p |>
          add_line_layer(id = "home-parks", source = pk, line_color = "#14532d", line_width = 1.5) |>
          add_circle_layer(id = "home-ent", source = ent, circle_radius = 4,
                           circle_color = match_expr("type", values = names(ENTRANCE_COLS), stops = unname(ENTRANCE_COLS)),
                           circle_stroke_color = "#ffffff", circle_stroke_width = 1, tooltip = "tip") |>
          add_line_layer(id = "home-alt", source = rr[rr$rank > 1, ], line_color = "#64748b", line_width = 3.5,
                         line_opacity = 0.9, line_cap = "round", line_join = "round", tooltip = "tip") |>
          add_line_layer(id = "home-conn", source = hw$connectors, line_color = "#111111", line_width = 1.5,
                         line_dasharray = c(2, 2)) |>
          add_line_layer(id = "home-best", source = rr[rr$rank == 1, ], line_color = "#0b2410", line_width = 6,
                         line_cap = "round", line_join = "round", tooltip = "tip")
        bb <- st_bbox(c(st_geometry(rr), st_geometry(pin)))
        p <- fit_bounds(p, unname(bb), animate = TRUE, padding = 60)
      }
      add_circle_layer(p, id = "home-pin", source = pin, circle_radius = 9, circle_color = "#111111",
                       circle_stroke_color = "#ffffff", circle_stroke_width = 3)
    }
  })

  observeEvent(selected(), {
    s <- rg()$suburbs
    nm <- s$suburb_name[s$suburb_id == selected()]
    if (!identical(input$search, nm)) updateSelectizeInput(session, "search", selected = nm)
  })

  output$panel <- renderUI({
    k <- input$metric
    id <- selected()
    g <- rg()
    if (is.null(id)) return(rankings_ui(g, k))
    if (!is.null(home_sel())) return(home_ui(g, home_info(), home_view(),
                                             if (identical(home_view(), "trees")) home_detail() else NULL))
    suburb_ui(g, g$suburbs[g$suburbs$suburb_id == id, ], k)
  })
}

# A city built before all its canopy tiles were downloaded (GB_ALLOW_MISSING_TREES=1)
tiles_note <- function(g) {
  ct <- g$settings$canopy_tiles
  if (is.null(ct) || !isTRUE(ct[["missing"]] > 0)) return(NULL)
  div(class = "warnbox", sprintf(
    "Tree data for %s is incomplete: %s of %s canopy tiles were not yet downloaded when it was built. Homes and suburbs without them show no 3-tree or 30%% canopy value (grey, \"?\") and are left out of those percentages.",
    g$name, format(ct[["missing"]], big.mark = ","), format(ct[["total"]], big.mark = ",")))
}

rank_item <- function(row, k) {
  tags$li(
    onclick = sprintf("Shiny.setInputValue('pick', '%s', {priority: 'event'})", row$suburb_id),
    span(span(class = "n", row[[paste0("rank_", k)]]), row$suburb_name),
    span(class = "v", fmt_pct(row[[k]]))
  )
}

rankings_ui <- function(g, k) {
  d <- st_drop_geometry(g$suburbs)
  d <- d[!is.na(d[[paste0("rank_", k)]]), ]
  d <- d[order(d[[paste0("rank_", k)]], d$suburb_name), ]
  top <- head(d, 10)
  bottom <- tail(d, 10)
  tagList(
    tiles_note(g),
    div(class = "section-label", paste("Best ·", METRICS[[k]]$legend)),
    tags$ul(class = "rank-list", lapply(seq_len(nrow(top)), \(i) rank_item(top[i, ], k))),
    div(class = "section-label", "Worst"),
    tags$ul(class = "rank-list", lapply(seq_len(nrow(bottom)), \(i) rank_item(bottom[i, ], k))),
    p(class = "muted note",
      tags$b("The 3-30-300 rule"), " (Konijnendijk 2023): every home should see at least ",
      tags$b("3 trees"), ", every neighbourhood should have at least ", tags$b("30% tree canopy"),
      ", and every home should be within ", tags$b("300 m"), " of a public green space (1 ha+, per WHO)."),
    how_ui(g),
    p(class = "muted", "Data: ",
      if (g$id == "brisbane") "Property address Queensland and Queensland locality boundaries (Queensland Government, CC BY 4.0)"
      else "Vicmap Address and Vicmap localities (Victorian Government, CC BY 4.0)",
      "; ABS 2021 mesh blocks and Census dwelling counts; Meta canopy height map v2 via wedge-api; OpenStreetMap parks, paths and gates, walked with igraph.")
  )
}

# The choices behind the numbers, from data/settings.rds (what the data was built with)
how_ui <- function(g) {
  st <- g$settings
  homes <- g$homes
  row <- function(k, v) tags$tr(tags$td(k), tags$td(v))
  big <- function(x) format(x, big.mark = ",")
  hs <- st$home_steps
  gs <- st$green_space
  rt <- st$routing
  tr <- st$trees
  ck <- st$checks
  gh <- ck$graphhopper
  et <- st$entrance_types
  n_et <- function(t) if (t %in% names(et)) big(et[[t]]) else "0"
  tags$details(class = "how",
    tags$summary("How it was measured: the choices made"),
    tags$h4("Homes: every address"),
    tags$table(
      lapply(seq_len(nrow(hs)), function(i) row(hs$step[i], big(hs$kept[i]))),
      row("Homes at the same point (units) share their measures; points", big(st$n_points)),
      row("Dwellings counted by the 2021 Census in these suburbs", big(st$census_dwellings)),
      row(sprintf("Suburbs within %g km of the CBD", st$homes$MAX_CBD_KM), st$n_suburbs)),
    tags$h4("300 m: where a walk ends"),
    tags$table(
      row("Green space counts from", sprintf("%g ha", gs$GREEN_SPACE_M2 / 1e4)),
      row(paste("Mapped gates / entrances (within", gs$ENTRANCE_NODE_M, "m of edge)"), n_et("gate")),
      row("Paths or streets meeting the edge", n_et("path")),
      row(if (isTRUE(gs$ALWAYS_USE_FRONTAGE)) "Street frontage points (all parks)"
          else "Street frontage points (parks with no gate or path)", n_et("street")),
      row("Edge points (no path reaches the park)", n_et("edge")),
      row("Entrances closer than this are merged", paste(gs$ENTRANCE_MERGE_M, "m"))),
    tags$h4("300 m: finding the closest"),
    tags$table(
      row("Walking network (OSM paths and streets)", sprintf("%s km", big(round(ck$network[["km"]])))),
      row("Homes with a walk", big(sum(homes$n_homes[!is.na(homes$walk_m)]))),
      row("Homes inside a 1 ha+ green space (0 m)", big(sum(homes$n_homes[homes$inside_park]))),
      row("Homes where the closest park by walk is not the closest by straight line", fmt_pct(100 * ck$routing_changed_park)),
      row(sprintf("Homes more than %g m from the path network", rt$SNAP_WARN_M),
          big(sum(homes$n_homes[homes$home_snap_m > rt$SNAP_WARN_M], na.rm = TRUE))),
      if (!is.null(gh)) row(sprintf("Check against GraphHopper (%s homes): within 10 m", big(gh$homes)),
                            sprintf("%.1f%%", 100 * gh$within_10m)),
      if (!is.null(gh)) row("… same 300 m result", sprintf("%.1f%%", 100 * gh$same_300_result))),
    tags$h4("3 trees and 30% canopy"),
    tags$table(
      row("Canopy height map", "Meta v2 (about 1 m)"),
      row("Trees found (crown 25 m² or more)", big(st$n_trees[["counted"]])),
      row("Tree canopy is at least", paste(tr$CANOPY_M, "m tall")),
      row("A tree counts with a crown of at least", paste(tr$MIN_CROWN_M2, "m²")),
      row("Trees counted within", paste(tr$VIEW_M, "m of the home")),
      row("Neighbourhood canopy within", paste(tr$NEIGHBOURHOOD_M, "m"))),
    p("One search over the walking network, started from every entrance of every 1 ha+ green space at once, gives every home its shortest walk to any entrance. ",
      "Nothing is chosen by straight-line distance first. Click a home on the map to see the green spaces it can walk to.")
  )
}

suburb_ui <- function(g, s, k) {
  rule <- function(ok, label, value, detail) {
    div(class = "rule",
        span(class = paste("tick", if (isTRUE(ok)) "ok" else "no"), tick(ok)),
        span(class = "k", label), span(class = "v", value),
        div(class = "d", detail))
  }
  tagList(
    actionLink("back", "← All suburbs", class = "back"),
    if (is.na(s$tree_cover_pct)) tiles_note(g),
    div(class = "suburb-name", s$suburb_name),
    div(class = "headline", tags$b(fmt_pct(s$pct_all)), "of homes meet all three rules",
        div(class = "muted", sprintf("#%d of %d for %s", s[[paste0("rank_", k)]], g$N,
                                     tolower(METRICS[[k]]$legend)))),
    rule(s$suburb_3, "3 trees", fmt_pct(s$pct_3),
         sprintf("of homes have 3+ trees within 30 m (typical home: %s)", s$median_trees)),
    rule(s$suburb_30, "30% canopy", fmt_pct(s$tree_cover_pct),
         sprintf("suburb tree canopy; %s of homes have 30%%+ within 150 m", fmt_pct(s$pct_30))),
    rule(s$suburb_300, "300 m to a park", fmt_pct(s$pct_300),
         sprintf("of homes within a 300 m walk of a 1 ha+ green space entrance (median walk %s)", fmt_m(s$walk_median_m))),
    div(class = "park",
        div(class = "k", "Closest 1 ha+ green space"),
        div(class = "name", s$nearest_park),
        div(class = "d", if (isTRUE(s$nearest_park_walk_m == 0)) "A home is inside it"
                         else paste(fmt_m(s$nearest_park_walk_m), "walk from the nearest home"))),
    p(class = "muted note",
      sprintf("A tick means the suburb meets the rule as a whole: the typical home sees 3+ trees, the suburb has 30%%+ canopy, the typical home is within 300 m. Based on all %s home addresses (the 2021 Census counted %s dwellings). ",
              format(s$n_homes, big.mark = ","), format(s$census_dwellings, big.mark = ",")),
      tags$b("Click a home"), " to see which green spaces and entrances were compared to find its closest.")
  )
}

# One home: its three rules, then either the walk that earns the 300 or the trees and
# canopy behind the 3 and 30. Both branches share the header and the rule rows.
home_head <- function(h) {
  div(class = "headline", tags$b(sprintf("%d of 3", h$rules_met)), "rules met",
      if (h$n_homes > 1) div(class = "muted", sprintf("%d homes at this address share these results", h$n_homes)))
}

home_rules <- function(h) {
  rule <- function(ok, label, value, detail) {
    div(class = "rule", span(class = paste("tick", if (isTRUE(ok)) "ok" else "no"), tick(ok)),
        span(class = "k", label), span(class = "v", value), div(class = "d", detail))
  }
  tagList(
    rule(h$meets_3, "3 trees", ifelse(is.na(h$trees_30m), "?", sprintf("%d within 30 m", h$trees_30m)),
         sprintf("tree tops within %g m whose crown is at least %g m²", VIEW_M, MIN_CROWN_M2)),
    rule(h$meets_30, "30% canopy", ifelse(is.na(h$canopy_nbhd), "?", paste(fmt_pct(h$canopy_nbhd), "within 150 m")),
         sprintf("canopy share of the %g m circle around the home", NEIGHBOURHOOD_M)),
    rule(h$meets_300, "300 m to a park", ifelse(is.na(h$walk_m), "?", fmt_m(h$walk_m)),
         "walk to the entrance of a 1 ha+ green space")
  )
}

home_tree_body <- function(h, d) {
  if (is.null(d)) {
    return(tagList(
      div(class = "warnbox",
          "Tree detail is not available for this home. The app needs either the canopy cache (cache/canopy/mosaic.vrt) or WEDGE_API_URL set, plus the terra, httr2 and spatstat.geom packages."),
      p(class = "muted", "The 3 and 30 values above still come from the full build.")
    ))
  }
  tr <- if (is.null(d$trees)) NULL else st_drop_geometry(d$trees)
  tree_table <- if (is.null(tr) || !nrow(tr)) {
    p(class = "muted", sprintf("No tree tops within %g m of this home.", VIEW_M))
  } else {
    tags$table(class = "choices trees",
      tags$thead(tags$tr(tags$th("#"), tags$th("Distance"), tags$th("Height"),
                         tags$th("Crown area"), tags$th("Counts"))),
      tags$tbody(lapply(seq_len(nrow(tr)), function(i) {
        t <- tr[i, ]
        tags$tr(class = if (isTRUE(t$counts) && !is.na(t$n) && t$n <= 3) "win" else "",
          tags$td(if (is.na(t$n)) "–" else t$n),
          tags$td(class = "n", sprintf("%.1f m", t$dist_m)),
          tags$td(class = "n", sprintf("%.1f m", t$height)),
          tags$td(class = "n", sprintf("%.0f m²", t$crown_m2)),
          tags$td(tick(isTRUE(t$counts)))
        )
      })))
  }
  tagList(
    div(class = "section-label", "The trees behind the 3"),
    p(class = "explain",
      sprintf("Tree tops are local maxima in the canopy-height raster, at least %g m tall; each top owns the connected canopy around it. A top counts only if its crown is at least %g m² and the top is within %g m of the home. The dark green crowns are counted; the first three are numbered on the map. Grey is a crown that is not counted: under %g m², or above the full build's rule count.",
              CANOPY_M, MIN_CROWN_M2, VIEW_M, MIN_CROWN_M2)),
    tree_table,
    p(class = "muted",
      sprintf("%d counted; %d top%s within %g m are excluded because the crown is under %g m².",
              d$n_counted, d$n_small, if (d$n_small == 1) "" else "s", VIEW_M, MIN_CROWN_M2)),
    if (!is.null(d$n_extra) && d$n_extra > 0)
      p(class = "muted",
        sprintf("%d more tree%s with a %g m²+ crown %s detected in this window; the full build counts %d, so %s shown grey.",
                d$n_extra, if (d$n_extra == 1) "" else "s", MIN_CROWN_M2,
                if (d$n_extra == 1) "was" else "were", h$trees_30m,
                if (d$n_extra == 1) "it is" else "they are")),
    div(class = "section-label", "The 30% canopy: the amber 150 m circle"),
    p(class = "explain",
      sprintf("The 30%% rule is not a count of trees. It is the share of the amber %g m circle covered by canopy at least %g m tall. For this home, %s of the circle is canopy. The blue circle is only the %g m tree-search area; it is not the canopy area.",
              NEIGHBOURHOOD_M, CANOPY_M, fmt_pct(h$canopy_nbhd), VIEW_M)),
    p(class = "muted", sprintf("Canopy heights read from %s.",
                                if (identical(d$source, "mosaic")) "the local canopy cache" else "a wedge-api tile")),
    if (!is.na(h$canopy_nbhd) && isTRUE(abs(d$canopy_pct - h$canopy_nbhd) >= 0.5))
      p(class = "muted", sprintf("This 300 m window measures %.1f%% canopy; the full-tile build reports %.1f%%. The rule uses the full-tile value.",
                                  d$canopy_pct, h$canopy_nbhd)),
    if (!is.na(h$trees_30m) && !is.null(d$n_counted) && d$n_counted != h$trees_30m)
      p(class = "muted", sprintf("This 300 m window detects %d counted trees; the full-tile build reports %d. The rule uses the full-tile count.",
                                  d$n_counted, h$trees_30m))
  )
}

home_walk_body <- function(g, info) {
  h <- info$home
  hw <- info$walk
  ch <- if (is.null(hw)) data.frame() else hw$choices
  straight_first <- if (nrow(ch)) ch$park_id[which.min(ch$straight_m)] else NA
  explain <- if (isTRUE(h$inside_park)) {
    p(class = "explain", "This home is inside ", tags$b(h$park_name), ", a green space of 1 ha or more, so its walk counts as 0 m.")
  } else if (is.na(h$walk_m)) {
    p(class = "explain", "No walk could be found from this home.")
  } else {
    tagList(
      p(class = "explain",
        sprintf("Walked on the path network to all %d entrances of %d green spaces of 1 ha or more within reach. ",
                hw$n_entrances, hw$n_parks),
        HTML(sprintf("The shortest walk wins: <b>%s</b> to <b>%s</b>, ending at %s.",
                     fmt_m(h$walk_m), htmltools::htmlEscape(h$park_name), ENTRANCE_PHRASE[[h$entrance_type]]))),
      if (isTRUE(h$entrance_snap_m > g$settings$routing$SNAP_WARN_M))
        div(class = "warnbox", sprintf("This entrance is %s from the nearest path; that last stretch is included in the walk.",
                                       fmt_m(h$entrance_snap_m))),
      p(class = "muted", sprintf("Walks start where the home joins the path network, %s away (dashed; not counted).",
                                 fmt_m(h$home_snap_m)))
    )
  }
  tagList(
    actionLink("show_trees", "Show trees & canopy →", class = "back"),
    div(class = "section-label", "How the closest green space was chosen"),
    explain,
    if (nrow(ch)) tags$table(class = "choices",
      tags$thead(tags$tr(tags$th("#"), tags$th("Green space"), tags$th("Walk"), tags$th("Straight"),
                         tags$th("Entrances"))),
      tags$tbody(lapply(seq_len(nrow(ch)), function(i) {
        c <- ch[i, ]
        tags$tr(class = if (c$rank == 1) "win",
          tags$td(c$rank),
          tags$td(c$park_name,
                  if (identical(c$park_id, straight_first) && c$rank != 1) span(class = "tag", "nearest by straight line"),
                  div(class = "muted", ENTRANCE_SHORT[[c$type]])),
          tags$td(class = "n", fmt_m(c$walk_m)),
          tags$td(class = "n", fmt_m(c$straight_m)),
          tags$td(class = "n", c$n_park_entrances_routed))
      }))),
    if (nrow(ch)) p(class = "muted", sprintf("Each row is the best entrance of one green space (the %d closest by walk are listed). The map shows the walks to the %d closest.",
                                             nrow(ch), min(APP_ROUTES, nrow(ch))))
  )
}

home_ui <- function(g, info, view = "walk", detail = NULL) {
  h <- info$home
  tagList(
    actionLink("back_home", "← Back to suburb", class = "back"),
    div(class = "suburb-name", h$label),
    home_head(h),
    home_rules(h),
    if (identical(view, "trees")) {
      tagList(
        actionLink("show_walk", "← Back to 300 m walk", class = "back"),
        home_tree_body(h, detail)
      )
    } else {
      home_walk_body(g, info)
    }
  )
}

shinyApp(ui, server)
