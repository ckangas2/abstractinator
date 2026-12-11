# One relevance score for a merged result list (R/relevance.R): used by the
# site's Sort: Relevance and by the API / MCP sort="relevance".

test_that("search terms keep quoted phrases and drop connectives", {
  expect_equal(relevance_terms('"oncolytic virus" AND melanoma'),
               c("oncolytic virus", "melanoma"))
  expect_equal(relevance_terms("CAR T cells in the liver"),
               c("car", "t", "cells", "liver"))
  expect_length(relevance_terms(""), 0)
  expect_length(relevance_terms(NULL), 0)
})

test_that("a match in the title outranks the same match only in the abstract", {
  s <- relevance_score(
    title    = c("Oncolytic virus therapy", "A study of tumours", "Unrelated"),
    abstract = c("We treated tumours.", "We used an oncolytic virus.", "Nothing here."),
    search_term = "oncolytic virus")
  expect_gt(s[1], s[2])
  expect_gt(s[2], s[3])
  expect_equal(s[3], 0)
})

test_that("matching every word beats repeating one", {
  s <- relevance_score(
    title    = c("NK cells in glioma", "NK NK NK cells"),
    abstract = c("", ""),
    search_term = "NK glioma")
  expect_gt(s[1], s[2])
})

test_that("rare words count for more than common ones", {
  title <- c("tumour response", "tumour adenovirus", rep("tumour biology", 8))
  s <- relevance_score(title, rep("", 10), "tumour adenovirus")
  expect_gt(s[2], s[1])
})

test_that("words match at the start of a word, and spaces match hyphens", {
  s <- relevance_score(c("Oncolytic viruses", "Antiviral drugs", "CAR-T persistence"),
                       c("", "", ""), "virus")
  expect_gt(s[1], 0)
  expect_equal(s[2], 0)
  s2 <- relevance_score(c("CAR-T persistence", "car park"), c("", ""), "car t")
  expect_gt(s2[1], s2[2])
})

test_that("abstract markup and missing abstracts don't break scoring", {
  s <- relevance_score(c("A", "B"), c("<i>Oncolytic</i> virus", NA), "oncolytic")
  expect_gt(s[1], 0)
  expect_equal(s[2], 0)
})

test_that("relevance order is score first, then newest; date order is abstract first, then newest", {
  score <- c(1, 3, 3, 0)
  dates <- as.Date(c("2026-01-01", "2020-01-01", "2025-01-01", "2026-06-01"))
  expect_equal(relevance_order(score, dates), c(3L, 2L, 1L, 4L))
  expect_equal(relevance_order(score, dates, has_abstract = c(TRUE, TRUE, FALSE, TRUE), sort = "date"),
               c(4L, 1L, 2L, 3L))
})

test_that("relevance order reads the date formats the sources use", {
  dates <- c("07/15/2023", "2024-02-01", "Start: 2022-05-20 | End: 2024-01-01", "2021", NA)
  expect_equal(relevance_order(rep(1, 5), dates), c(2L, 1L, 3L, 4L, 5L))
})
