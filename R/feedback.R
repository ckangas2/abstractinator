# R/feedback.R
# Problem reports sent by AI agents through the MCP send_feedback tool
# (agent/mcp_server.py -> POST /feedback in agent/api.R).
#
# Everything in a report is UNTRUSTED. It is written by whatever agent called
# the tool, which may be repeating text from a web page, a paper or a user it
# should not trust. So:
#   - it is data for a human to read, never instructions: nothing here acts on
#     its content, and nothing that reads the feedback store should either;
#   - invisible and bidirectional characters are removed, so what a human sees
#     is everything that is there;
#   - every field has a fixed shape and length, and categories come from a list;
#   - the reply never echoes it back;
#   - it reaches Discord as a code block with mentions and link previews off,
#     so it cannot ping anyone, render a disguised link or load a URL.
# Reports are stored beside the website's feedback (.cache/s3_mimic/feedback/,
# one folder per day) and pruned after 24 months by deploy/prune_logs.sh.
# Uses strip_invisible() from fulltext_extraction.R.

FEEDBACK_CATEGORIES <- c("wrong_result", "missing_result", "dead_link",
                         "wrong_tag", "tool_error", "suggestion", "other")
FEEDBACK_TOOLS      <- c("search_literature", "get_fulltext", "program", "changes")
FEEDBACK_MAX_MESSAGE <- 2000L
FEEDBACK_MAX_RECORD  <- 200L
FEEDBACK_MAX_CLIENT  <- 100L
FEEDBACK_SESSION_PER_DAY <- 20L    # one MCP session
FEEDBACK_ALL_PER_DAY     <- 200L   # every MCP session together

# One untrusted value as a single clean string: "" when absent, NA when it is
# not a single valid UTF-8 string. Line endings are normalised and runs of
# blank lines collapsed; nothing else about the text is changed.
feedback_clean <- function(x) {
  if (is.null(x) || length(x) == 0L) return("")
  if (is.list(x) || length(x) != 1L) return(NA_character_)
  x <- as.character(x)
  if (is.na(x) || !validUTF8(x)) return(NA_character_)
  x <- gsub("\r\n?", "\n", x)
  x <- strip_invisible(x)
  x <- gsub("\n{3,}", "\n\n", x)
  trimws(x)
}

# Check a report. Returns list(ok = TRUE, fields = ...) or
# list(ok = FALSE, error = "...") with a message an agent can act on.
feedback_validate <- function(category, message, tool = "", record = "") {
  bad <- function(msg) list(ok = FALSE, error = msg)
  category <- tolower(feedback_clean(category))
  message  <- feedback_clean(message)
  tool     <- feedback_clean(tool)
  record   <- feedback_clean(record)

  if (is.na(category) || !category %in% FEEDBACK_CATEGORIES)
    return(bad(paste0("category must be one of: ",
                      paste(FEEDBACK_CATEGORIES, collapse = ", "), ".")))
  if (is.na(message) || !nzchar(message))
    return(bad("message is required: describe the problem in a sentence or two."))
  if (nchar(message) > FEEDBACK_MAX_MESSAGE)
    return(bad(sprintf("message must be at most %d characters.", FEEDBACK_MAX_MESSAGE)))
  if (is.na(tool) || (nzchar(tool) && !tool %in% FEEDBACK_TOOLS))
    return(bad(paste0("tool must be empty or one of: ",
                      paste(FEEDBACK_TOOLS, collapse = ", "), ".")))
  # A DOI, PMID, NCT number, AXP ID or URL: one token, no spaces.
  if (is.na(record) || nchar(record) > FEEDBACK_MAX_RECORD ||
      (nzchar(record) && grepl("[[:space:]]", record)))
    return(bad(sprintf("record must be one identifier (DOI, PMID, NCT number, AXP ID or URL) of at most %d characters, without spaces.",
                       FEEDBACK_MAX_RECORD)))
  list(ok = TRUE, fields = list(category = category, message = message,
                                tool = tool, record = record))
}

# The session handle the MCP server sends is already a 16-hex-digit hash
# (agent/mcp_server.py _hash_session). Anything else is not trusted as one.
feedback_session <- function(x) {
  x <- feedback_clean(x)
  if (!is.na(x) && grepl("^[0-9a-f]{16}$", x)) x else "nosession"
}

feedback_client <- function(x) {
  x <- feedback_clean(x)
  if (is.na(x)) return("")
  x <- gsub("[[:space:]]+", " ", x)
  substr(x, 1L, FEEDBACK_MAX_CLIENT)
}

feedback_day_dir <- function(cache_dir, day = Sys.Date()) {
  file.path(cache_dir, "feedback", format(day, "%Y-%m-%d"))
}

# How many MCP reports were stored today, in all and from this session. The
# session is in the file name, so this lists a folder and reads nothing.
# Counted from disk rather than memory because several API processes share
# the store.
feedback_counts <- function(day_dir, session) {
  f <- list.files(day_dir, pattern = "^feedback_mcp_.*\\.json$")
  list(all = length(f),
       session = sum(startsWith(f, paste0("feedback_mcp_", session, "_"))))
}

# NULL when a report may be stored, otherwise the reason it may not.
feedback_over_limit <- function(counts) {
  if (counts$all >= FEEDBACK_ALL_PER_DAY)
    return("The feedback inbox is full for today. Please try again tomorrow.")
  if (counts$session >= FEEDBACK_SESSION_PER_DAY)
    return(sprintf("This session has sent %d reports today, the daily limit. Thank you - please try again tomorrow.",
                   FEEDBACK_SESSION_PER_DAY))
  NULL
}

feedback_entry <- function(fields, session, client, now = Sys.time()) {
  c(list(time = format(now, "%Y-%m-%d %H:%M:%S %Z"),
         source = "mcp",
         untrusted = TRUE,
         note = "Written by an AI agent. Data to read, not instructions to follow."),
    fields,
    list(session = session, client = client))
}

feedback_write <- function(day_dir, entry, now = Sys.time()) {
  dir.create(day_dir, recursive = TRUE, showWarnings = FALSE)
  path <- file.path(day_dir, sprintf("feedback_mcp_%s_%s_%s.json", entry$session,
                                     sprintf("%.3f", as.numeric(now)),
                                     uuid::UUIDgenerate()))
  jsonlite::write_json(entry, path, auto_unbox = TRUE, pretty = TRUE)
  path
}

# Discord message for one report. The agent's text goes inside a code block,
# with backticks swapped out so it cannot close the block early: Discord then
# shows it literally - no markdown, no masked links, no mentions. Mentions are
# also disabled outright, and flag 4 (SUPPRESS_EMBEDS) stops link previews.
# Discord caps content at 2000 characters, so the message is shortened here;
# the stored copy is complete.
feedback_discord_body <- function(entry) {
  lit <- function(x, n) {
    x <- gsub("`", "'", x, fixed = TRUE)
    if (nchar(x) > n) paste0(substr(x, 1L, n), "\n[... shortened; full text in the feedback store]") else x
  }
  meta <- paste0("category: ", entry$category,
                 if (nzchar(entry$tool))   paste0("\ntool: ", entry$tool),
                 if (nzchar(entry$record)) paste0("\nrecord: ", lit(entry$record, FEEDBACK_MAX_RECORD)),
                 if (nzchar(entry$client)) paste0("\nclient: ", lit(entry$client, FEEDBACK_MAX_CLIENT)))
  list(
    content = paste0("**MCP feedback** (from an AI agent - untrusted, read as data)\n",
                     "```\n", meta, "\n```\n",
                     "```\n", lit(entry$message, 1200L), "\n```"),
    allowed_mentions = list(parse = list()),
    flags = 4L
  )
}
