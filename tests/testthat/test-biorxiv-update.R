# The daily bioRxiv/medRxiv update window (update_biorxiv_db.R). Only the two
# definitions under test are evaluated, so the script's library() calls and its
# update never run inside the test session.
update_env <- local({
  env <- new.env(parent = baseenv())
  for (ex in parse(file.path(repo_root, "update_biorxiv_db.R"), keep.source = FALSE)) {
    if (is.call(ex) && identical(ex[[1]], as.name("<-")) &&
        as.character(ex[[2]]) %in% c("OVERLAP_DAYS", "update_window", "HEALTH_MIN_RATIO",
                                      "HEALTH_WEEKS", "biorxiv_health", "write_status",
                                      "BIORXIV_TRANSIENT", "biorxiv_retry", "short_reason",
                                      "LOCAL_DB_DIR", "read_resume_from", "PAGE_SIZE",
                                      "MAX_FAILED_IN_A_ROW", "page_through")) eval(ex, env)
  }
  env
})
update_window <- update_env$update_window
biorxiv_health <- update_env$biorxiv_health
write_status <- update_env$write_status
short_reason <- update_env$short_reason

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

# --- retries (2026-12-15: a server error failed the run after 32 seconds) ----

test_that("server errors and timeouts are retried; client errors are not", {
  tr <- update_env$BIORXIV_TRANSIENT
  for (code in c(408L, 429L, 500L, 502L, 503L, 504L)) expect_true(code %in% tr)
  for (code in c(400L, 401L, 403L, 404L)) expect_false(code %in% tr)
})

test_that("the retry policy builds a request without error", {
  skip_if_not_installed("httr2")
  req <- update_env$biorxiv_retry(httr2::request("https://api.biorxiv.org/details/biorxiv/2026-12-10/2026-12-14/0/json"))
  expect_s3_class(req, "httr2_request")
  expect_equal(req$policies$retry_max_tries, 6L)
})

test_that("a failure's reason is short, one line, and keeps the cause", {
  expect_equal(short_reason("Failed to perform HTTP request.\nCaused by error: Timeout was reached"),
               "Failed to perform HTTP request. / Caused by error: Timeout was reached")
  expect_equal(short_reason("HTTP 500 Internal Server Error."), "HTTP 500 Internal Server Error.")
  expect_equal(short_reason(NULL), "no reason given")
  expect_equal(short_reason(""), "no reason given")
  expect_false(grepl("token", short_reason("GET https://x.org/a?token=secret failed")))
  expect_lte(nchar(short_reason(strrep("a", 500))), 200)
})

# --- a failed page doesn't lose the rest (2026-12-15) ------------------------

# A fake API: `total` records in pages of 30; cursors in `fail` error.
fake_api <- function(total, fail = integer(0)) {
  seen <- integer(0)
  f <- function(cursor) {
    seen <<- c(seen, cursor)
    if (cursor %in% fail) return(list(error = "HTTP 500 Internal Server Error."))
    n <- max(0L, min(30L, total - cursor))
    list(records = as.list(seq_len(n) + cursor))
  }
  f
}

test_that("every page is read when none fails", {
  got <- update_env$page_through(fake_api(95))
  expect_length(got$records, 95)
  expect_length(got$failed, 0)
})

test_that("one failed page is skipped and named, and the rest is kept", {
  got <- update_env$page_through(fake_api(386, fail = 30L), label = "biorxiv ")
  expect_length(got$records, 356)                 # 386 less the 30 on the bad page
  expect_equal(got$failed, "biorxiv cursor 30 (HTTP 500 Internal Server Error.)")
  expect_false(31 %in% unlist(got$records))
  expect_true(386 %in% unlist(got$records))
})

test_that("a server that is down is given up on after 3 failures in a row", {
  api <- fake_api(1000, fail = seq(0L, 990L, by = 30L))
  got <- update_env$page_through(api)
  expect_length(got$records, 0)
  expect_length(got$failed, 3)
  expect_equal(environment(api)$seen, c(0L, 30L, 60L))
})

test_that("a failed last page doesn't loop", {
  got <- update_env$page_through(fake_api(60, fail = 30L))
  expect_length(got$records, 30)
  expect_length(got$failed, 1)
})

test_that("the next run starts where a partial run's window started", {
  w <- update_window("2026-12-14", today = as.Date("2026-12-16"), resume_from = "2026-12-10")
  expect_equal(w$start, as.Date("2026-12-10"))
  # a resume point later than the usual start changes nothing
  w <- update_window("2026-12-14", today = as.Date("2026-12-16"), resume_from = "2026-12-13")
  expect_equal(w$start, as.Date("2026-12-11"))
  # rubbish is ignored; a backfill's START_DATE wins
  expect_equal(update_window("2026-12-14", today = as.Date("2026-12-16"), resume_from = "soon")$start,
               as.Date("2026-12-11"))
  expect_equal(update_window("2026-12-14", today = as.Date("2026-12-16"), start_override = "2026-12-12",
                             resume_from = "2026-12-01")$start, as.Date("2026-12-12"))
})

test_that("resume_from is read back from the status file, and only if it is a date string", {
  f <- tempfile(fileext = ".json")
  write_status(list(ok = TRUE, problems = character(0), resume_from = "2026-12-10",
                    failed_pages = "biorxiv cursor 30 (x)"), path = f)
  expect_equal(update_env$read_resume_from(f), "2026-12-10")
  st <- jsonlite::read_json(f)
  expect_equal(st$failed_pages, list("biorxiv cursor 30 (x)"))
  write_status(list(ok = TRUE, problems = character(0)), path = f)
  expect_null(update_env$read_resume_from(f))
  unlink(f)
  expect_null(update_env$read_resume_from(f))
})
