# Errors swallowed without a word are how the bioRxiv store sat nearly empty
# for two months (2026): a failed page became "no data" and nobody heard. It is
# also the commonest problem AI-written code leaves behind (Liu et al. 2026,
# "Debt Behind the AI Boom", arXiv:2603.28592: bare `except: pass` and kin).
#
# So every R error handler must either say something (message, warning, stop,
# cat, print, a log_ call, an alert), record the error (<<-, conditionMessage),
# pass the condition on (`function(e) e`), or carry a `# quiet-ok: <reason>`
# note on its line or the line above, saying why staying quiet is safe.

LOUD <- "message|warning|stop\\(|cat\\(|log_|print\\(|alert|<<-|signal|conditionMessage|e\\$message|abort"

quiet_handlers <- function(path) {
  src <- paste(readLines(path, warn = FALSE, encoding = "UTF-8"), collapse = "\n")
  lines <- strsplit(src, "\n", fixed = TRUE)[[1]]
  hits <- gregexpr("(?<![[:alnum:]_.])error\\s*=\\s*function\\s*\\(\\s*\\w*\\s*\\)\\s*", src, perl = TRUE)[[1]]
  if (hits[1] == -1) return(character(0))
  out <- character(0)
  for (k in seq_along(hits)) {
    start <- hits[k] + attr(hits, "match.length")[k]
    rest <- substr(src, start, nchar(src))
    if (startsWith(rest, "{")) {
      ch <- strsplit(substr(rest, 1, 20000), "")[[1]]
      depth <- cumsum((ch == "{") - (ch == "}"))
      close <- which(depth == 0)[1]
      body <- paste(if (is.na(close)) ch else ch[seq_len(close)], collapse = "")
    } else {
      body <- sub("\n.*", "", rest)
    }
    if (grepl(LOUD, body)) next
    if (grepl("^\\s*e\\s*\\)?\\s*(#.*)?$", sub("\n.*", "", body))) next
    ln <- lengths(regmatches(substr(src, 1, hits[k]), gregexpr("\n", substr(src, 1, hits[k])))) + 1L
    near <- lines[max(1L, ln - 1L):ln]
    if (any(grepl("quiet-ok:", near, fixed = TRUE))) next
    out <- c(out, sprintf("%s:%d: %s", path, ln, trimws(lines[ln])))
  }
  out
}

test_that("the checker catches a silent handler and accepts loud or explained ones", {
  f <- tempfile(fileext = ".R")
  writeLines(c(
    'a <- tryCatch(x(), error = function(e) NULL)',
    'b <- tryCatch(x(), error = function(e) { message("x failed"); NULL })',
    'c <- tryCatch(x(), error = function(e) NULL)  # quiet-ok: cache miss',
    'd <- tryCatch(x(), error = function(e) e)',
    'r <- httr2::req_error(r, is_error = function(resp) FALSE)'), f)
  found <- quiet_handlers(f)
  expect_length(found, 1)
  expect_match(found, ":1: a <- tryCatch")
  unlink(f)
})

test_that("no R error handler swallows an error silently", {
  # Tracked files only: a working copy may hold scratch scripts of its own.
  tracked <- suppressWarnings(tryCatch(
    system2("git", c("-C", shQuote(repo_root), "ls-files", "*.R"), stdout = TRUE, stderr = FALSE),
    error = function(e) character(0)))  # quiet-ok: no git -> scan the folder instead
  files <- if (length(tracked)) file.path(repo_root, tracked) else
    list.files(repo_root, pattern = "\\.R$", recursive = TRUE, full.names = TRUE)
  files <- files[!grepl("(^|/)(tests|archive|renv)/", substring(files, nchar(repo_root) + 2L))]
  found <- unlist(lapply(files, quiet_handlers))
  found <- substring(found, nchar(repo_root) + 2L)
  expect(length(found) == 0, paste0(
    "These error handlers hide failures. Make them say what failed (message() or ",
    "a status the caller sees), or add `# quiet-ok: <why it's safe>`:\n",
    paste(found, collapse = "\n")))
})
