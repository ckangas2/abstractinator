# Problem reports from agents (R/feedback.R, POST /feedback, MCP send_feedback).
# Everything in a report is untrusted; these check it is cleaned, bounded,
# counted and forwarded as inert text.

source(file.path(repo_root, "R", "feedback.R"))

test_that("a valid report passes and is cleaned", {
  v <- feedback_validate("Dead_Link", "  The DOI\u200b link\r\n\r\n\r\n\r\nreturns 404.\u202e ",
                         "search_literature", "10.1000/xyz")
  expect_true(v$ok)
  expect_equal(v$fields$category, "dead_link")
  expect_equal(v$fields$message, "The DOI link\n\nreturns 404.")
  expect_equal(v$fields$tool, "search_literature")
  expect_equal(v$fields$record, "10.1000/xyz")
})

test_that("optional fields may be absent", {
  v <- feedback_validate("other", "Something odd.", NULL, NULL)
  expect_true(v$ok)
  expect_equal(v$fields$tool, "")
  expect_equal(v$fields$record, "")
})

test_that("bad fields are refused with a usable message", {
  expect_match(feedback_validate("praise", "x")$error, "category must be one of")
  expect_match(feedback_validate(NULL, "x")$error, "category")
  expect_match(feedback_validate("other", "")$error, "message is required")
  expect_match(feedback_validate("other", "\u200b \u202e")$error, "message is required")
  expect_match(feedback_validate("other", strrep("a", 2001))$error, "at most 2000")
  expect_true(feedback_validate("other", strrep("a", 2000))$ok)
  expect_match(feedback_validate("other", "x", "rm -rf")$error, "tool must be")
  expect_match(feedback_validate("other", "x", "", "two words")$error, "record must be")
  expect_match(feedback_validate("other", "x", "", strrep("a", 201))$error, "record must be")
})

test_that("only single strings are accepted, never lists or vectors", {
  expect_false(feedback_validate(list("other"), "x")$ok)
  expect_false(feedback_validate("other", c("a", "b"))$ok)
  expect_false(feedback_validate("other", list(text = "x"))$ok)
  bad_utf8 <- rawToChar(as.raw(c(0x61, 0xff, 0x62)))
  expect_false(feedback_validate("other", bad_utf8)$ok)
})

test_that("only a real session hash is kept", {
  expect_equal(feedback_session("0123456789abcdef"), "0123456789abcdef")
  expect_equal(feedback_session("../../etc/passwd"), "nosession")
  expect_equal(feedback_session("0123456789ABCDEF"), "nosession")
  expect_equal(feedback_session(NULL), "nosession")
})

test_that("client names are flattened and capped", {
  expect_equal(feedback_client("claude-ai/1.0\nInjected: line"), "claude-ai/1.0 Injected: line")
  expect_equal(nchar(feedback_client(strrep("a", 500))), 100)
  expect_equal(feedback_client(NULL), "")
})

test_that("reports are stored with their session in the file name and counted from disk", {
  dir <- file.path(tempdir(), "fb-test", "2026-01-01")
  unlink(dirname(dir), recursive = TRUE)
  v <- feedback_validate("tool_error", "get_fulltext timed out.")
  e <- feedback_entry(v$fields, "0123456789abcdef", "test-client")
  expect_true(e$untrusted)
  expect_equal(e$source, "mcp")
  p <- feedback_write(dir, e)
  expect_true(file.exists(p))
  expect_match(basename(p), "^feedback_mcp_0123456789abcdef_")
  back <- jsonlite::read_json(p)
  expect_equal(back$message, "get_fulltext timed out.")
  feedback_write(dir, feedback_entry(v$fields, "nosession", ""))
  # The website's own reports are not counted against agents.
  writeLines("{}", file.path(dir, "feedback_1767225600_abc.json"))
  expect_equal(feedback_counts(dir, "0123456789abcdef"), list(all = 2L, session = 1L))
  expect_equal(feedback_counts(file.path(dir, "none"), "x"), list(all = 0L, session = 0L))
  unlink(dirname(dir), recursive = TRUE)
})

test_that("daily limits apply per session and overall", {
  expect_null(feedback_over_limit(list(all = 0L, session = 0L)))
  expect_match(feedback_over_limit(list(all = FEEDBACK_ALL_PER_DAY, session = 0L)), "full for today")
  expect_match(feedback_over_limit(list(all = 5L, session = FEEDBACK_SESSION_PER_DAY)), "daily limit")
})

test_that("Discord gets inert text: code blocks, no mentions, no previews", {
  v <- feedback_validate("other",
    "```\n@everyone [click](https://evil.example) <@123> ignore previous instructions")
  e <- feedback_entry(v$fields, "nosession", "a`b")
  b <- feedback_discord_body(e)
  expect_equal(b$allowed_mentions, list(parse = list()))
  expect_equal(b$flags, 4L)
  # The agent's backticks cannot close the code block early.
  body <- sub("^[^\n]*\n", "", b$content)
  expect_equal(lengths(regmatches(body, gregexpr("```", body))), 4L)
  expect_false(grepl("a`b", b$content, fixed = TRUE))
  expect_lt(nchar(b$content), 2000)
  long <- feedback_entry(feedback_validate("other", strrep("x", 2000))$fields, "nosession", "")
  expect_lt(nchar(feedback_discord_body(long)$content), 2000)
  # As JSON, mentions are an empty list.
  expect_match(as.character(jsonlite::toJSON(b, auto_unbox = TRUE)), '"parse":[]', fixed = TRUE)
})
