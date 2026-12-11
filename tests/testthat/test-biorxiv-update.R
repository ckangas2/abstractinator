# The daily bioRxiv/medRxiv update window (update_biorxiv_db.R). Only the two
# definitions under test are evaluated, so the script's library() calls and its
# update never run inside the test session.
update_env <- local({
  env <- new.env(parent = baseenv())
  for (ex in parse(file.path(repo_root, "update_biorxiv_db.R"), keep.source = FALSE)) {
    if (is.call(ex) && identical(ex[[1]], as.name("<-")) &&
        as.character(ex[[2]]) %in% c("OVERLAP_DAYS", "update_window")) eval(ex, env)
  }
  env
})
update_window <- update_env$update_window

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
