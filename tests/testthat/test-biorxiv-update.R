# The daily bioRxiv/medRxiv update window (update_biorxiv_db.R). Only the two
# definitions under test are evaluated, so the script's library() calls and its
# update never run inside the test session.
update_env <- local({
  env <- new.env(parent = baseenv())
  for (ex in parse(file.path(repo_root, "update_biorxiv_db.R"), keep.source = FALSE)) {
    if (is.call(ex) && identical(ex[[1]], as.name("<-")) &&
        as.character(ex[[2]]) %in% c("OVERLAP_DAYS", "update_window", "HEALTH_MIN_RATIO",
                                      "HEALTH_WEEKS", "biorxiv_health", "write_status")) eval(ex, env)
  }
  env
})
update_window <- update_env$update_window
biorxiv_health <- update_env$biorxiv_health
write_status <- update_env$write_status

test_that("the update fetches whole days only, ending yesterday", {
  w <- update_window("2026-12-10", today = as.Date("2026-12-11"))
  expect_equal(w$end, as.Date("2026-12-10"))
})

test_that("the update re-reads the last few stored days", {
  w <- update_window("2026-12-10", today = as.Date("2026-12-11"))
  expect_equal(w$start, as.Date("2026-12-07"))
  expect_lte(w$start, w$end)
})

test_that("a run on a later day still covers every day since the last stored one", {
  w <- update_window("2026-12-01", today = as.Date("2026-12-11"))
  expect_equal(w$start, as.Date("2026-11-28"))
  expect_equal(w$end, as.Date("2026-12-10"))
})

test_that("START_DATE / END_DATE override the window for a backfill", {
  w <- update_window("2026-12-10", today = as.Date("2026-12-11"),
                     start_override = "2026-10-02", end_override = "2026-12-10")
  expect_equal(w$start, as.Date("2026-10-02"))
  expect_equal(w$end, as.Date("2026-12-10"))
})

# --- store health (_status.json, read by the uptime probe) -------------------

# n preprints on every day from `from` to `to`.
daily <- function(from, to, n) rep(format(seq(as.Date(from), as.Date(to), by = "day")), each = n)

test_that("a normal store is healthy", {
  d <- daily("2026-09-01", "2026-12-10", 100)
  h <- biorxiv_health(d, today = as.Date("2026-12-11"))
  expect_true(h$ok)
  expect_equal(h$recent_week, 700)
  expect_equal(h$usual_week, 700)
  expect_equal(h$week_ending, "2026-12-07")
  expect_length(h$problems, 0)
})

test_that("the 2026 gap -- runs that succeed but fetch a handful a day -- is caught", {
  d <- c(daily("2026-08-01", "2026-10-02", 100), daily("2026-10-03", "2026-10-20", 5))
  h <- biorxiv_health(d, today = as.Date("2026-10-15"))
  expect_false(h$ok)
  expect_match(h$problems, "against a usual 700")
})

test_that("a holiday week at half the usual volume passes", {
  d <- c(daily("2026-10-01", "2026-12-20", 100), daily("2026-12-21", "2026-12-28", 50))
  expect_true(biorxiv_health(d, today = as.Date("2027-01-01"))$ok)
})

test_that("a store that stopped updating is caught", {
  d <- daily("2026-09-01", "2026-12-01", 100)
  h <- biorxiv_health(d, today = as.Date("2026-12-11"))
  expect_false(h$ok)
  expect_true(any(grepl("newest preprint is from 2026-12-01", h$problems)))
})

test_that("an empty store is unhealthy, not an error", {
  h <- biorxiv_health(character(0), today = as.Date("2026-12-11"))
  expect_false(h$ok)
  expect_gte(length(h$problems), 1)
})

test_that("the status file is JSON the probe can read, problems always a list", {
  f <- tempfile(fileext = ".json")
  write_status(list(ok = FALSE, problems = "update failed: boom"), path = f,
               finished_at = as.POSIXct("2026-12-11 10:15:00", tz = "UTC"))
  st <- jsonlite::read_json(f)
  expect_equal(st$finished_at, "2026-12-11T10:15:00Z")
  expect_false(st$ok)
  expect_equal(st$problems, list("update failed: boom"))
  expect_true(grepl('"problems": \\[', paste(readLines(f), collapse = "\n")))
  unlink(f)
})
