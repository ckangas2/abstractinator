# agent/api.R
# REST API for AI agents and scripts. Wraps the same search engine as the website.
# Run from the repo root (see agent/run_api.R); listens on 127.0.0.1 only.

library(plumber)
library(future)
library(dplyr)

Sys.setenv(INTEGRATE_NIH_NSF = "1")

# plumber switches into agent/ while loading this file, so go back to the
# repo root (passed in by run_api.R) before loading the engine. Relative paths
# like biorxiv_local_db/ and .cache/ then resolve exactly as they do for app.R.
ROOT <- getOption("abstractinator.root", normalizePath(".."))
setwd(ROOT)

# Start background workers AFTER moving to the repo root: each worker keeps the
# directory it was launched in, and bioRxiv searches look for biorxiv_local_db/
# relative to it.
plan(multisession, workers = 8)

# Same engine + cache as app.R
source("R/engine.R")
load_engine()

# Use an absolute cache path so the cache works no matter what directory
# plumber is in (it switches into agent/ while serving requests).
assign("CACHE_DIR", file.path(ROOT, ".cache", "s3_mimic"), envir = globalenv())
dir.create(get("CACHE_DIR", envir = globalenv()), recursive = TRUE, showWarnings = FALSE)

`%||%` <- function(a, b) if (is.null(a) || length(a) == 0) b else a

# Program registry for /program and /changes (R/registry.R). The database is
# rebuilt weekly by tracker/build_registry.py and read per request.
source("R/registry.R")
REGISTRY_DB <- registry_db_path(ROOT)

MAX_RETURN         <- 100L  # most results one call can return
MAX_QUERY_CHARS    <- 200L
# The API runs as several processes (agent/abstractinator-api*.service) so one
# slow search does not hold up the others. Each enforces its share of the
# server-wide caps; the MCP server moves on to another process on a 429.
API_PROCESSES <- suppressWarnings(as.integer(Sys.getenv("ABSTRACTINATOR_API_PROCESSES", "1")))
if (is.na(API_PROCESSES) || API_PROCESSES < 1L) API_PROCESSES <- 1L
per_process <- function(server_wide) as.integer(ceiling(server_wide / API_PROCESSES))

SEARCHES_PER_MIN   <- per_process(20L)   # server-wide cap, protects the machine and upstream APIs
.recent_searches   <- numeric(0)

# Full text gets its own bucket so it cannot starve search, and vice versa.
# The cap is about Europe PMC's tolerance, not local CPU: a fetch is one GET
# plus XML parsing, far cheaper than the search that found the article. What we
# are avoiding is looking like a bulk harvester to EBI and getting the server's
# IP blocked, which would take search down too.
# Note this counts cache hits as well, since the filter runs before the handler
# knows whether the text is already on disk - hence a generous limit.
FULLTEXT_PER_MIN   <- per_process(30L)
.recent_fulltext   <- numeric(0)

# /program and /changes share a bucket. Each is a few local SQLite queries, so
# the limit is generous; it is there so a runaway client cannot hog a process.
REGISTRY_PER_MIN   <- per_process(120L)
.recent_registry   <- numeric(0)
MAX_REGISTRY_CHARS <- 100L
MAX_CHANGES        <- 500L

# /feedback: problem reports from agents (R/feedback.R). Everything in one is
# untrusted. A per-minute bucket here; the daily caps per session and overall
# are counted from the store itself, which every process shares.
source("R/feedback.R")
FEEDBACK_PER_MIN   <- per_process(6L)
.recent_feedback   <- numeric(0)

#* Run every request from the repo root, and rate-limit /search, /fulltext, the registry and /feedback
#* @filter root_and_rate_limit
function(req, res) {
  # plumber serves requests from agent/; switch back so relative paths
  # (biorxiv_local_db/, background workers started on first search) resolve
  # exactly as they do for the website.
  if (!identical(getwd(), ROOT)) setwd(ROOT)
  path <- req$PATH_INFO
  if (!path %in% c("/search", "/fulltext", "/program", "/changes", "/feedback")) return(forward())
  # A throttled request returns before the endpoint runs, so nothing was
  # logged: "nobody used it" and "everyone was turned away" looked identical.
  # Logged under its own event name rather than as a search with a failed
  # status, so it cannot inflate the search counts in summarize_funnel().
  log_throttle <- function(ev) {
    tryCatch({
      cli  <- trimws(req$HTTP_X_CLIENT_NAME %||% "")
      sess <- trimws(req$HTTP_X_SESSION_ID %||% "")
      qs   <- req$QUERY_STRING %||% ""
      m    <- regmatches(qs, regexpr("(^|[?&])q=[^&]*", qs))
      term <- if (length(m)) utils::URLdecode(sub("^[?&]?q=", "", m[1])) else NA_character_
      log_search_to_s3(
        search_term = term,
        channel = if (grepl("uptime-probe|abstractinator-probe", tolower(cli))) "probe"
                  else if (nzchar(cli) || nzchar(sess)) "agent" else "website",
        event   = ev,
        session = if (nzchar(sess)) sess else NA_character_,
        client  = if (nzchar(cli))  cli  else NA_character_,
        status  = "rate_limited"
      )
    }, error = function(e) invisible(NULL))  # quiet-ok: logging a throttle must never break the 429 reply
  }
  now <- as.numeric(Sys.time())

  if (identical(path, "/search")) {
    .recent_searches <<- .recent_searches[.recent_searches > now - 60]
    if (length(.recent_searches) >= SEARCHES_PER_MIN) {
      res$status <- 429
      log_throttle("search_rate_limited")
      return(list(error = "Rate limit reached. Please wait a minute and try again."))
    }
    .recent_searches <<- c(.recent_searches, now)
  } else if (identical(path, "/fulltext")) {
    .recent_fulltext <<- .recent_fulltext[.recent_fulltext > now - 60]
    if (length(.recent_fulltext) >= FULLTEXT_PER_MIN) {
      res$status <- 429
      log_throttle("fulltext_rate_limited")
      return(list(error = "Full-text rate limit reached. Please wait a minute and try again."))
    }
    .recent_fulltext <<- c(.recent_fulltext, now)
  } else if (identical(path, "/feedback")) {
    .recent_feedback <<- .recent_feedback[.recent_feedback > now - 60]
    if (length(.recent_feedback) >= FEEDBACK_PER_MIN) {
      res$status <- 429
      log_throttle("feedback_rate_limited")
      return(list(error = "Feedback rate limit reached. Please wait a minute and try again."))
    }
    .recent_feedback <<- c(.recent_feedback, now)
  } else {
    .recent_registry <<- .recent_registry[.recent_registry > now - 60]
    if (length(.recent_registry) >= REGISTRY_PER_MIN) {
      res$status <- 429
      log_throttle("registry_rate_limited")
      return(list(error = "Registry rate limit reached. Please wait a minute and try again."))
    }
    .recent_registry <<- c(.recent_registry, now)
  }
  forward()
}

#* Health check
#* @get /health
#* @serializer unboxedJSON
function() list(status = "ok", time = format(Sys.time(), "%Y-%m-%d %H:%M:%S %Z"))

#* Open-access full text for one article
#* @param pmcid PMC identifier from a search result, e.g. PMC1234567
#* @param doi DOI, used to look up the PMCID when pmcid is not supplied
#* @param max_chars Truncate the returned text (default 20000, maximum 100000)
#* @get /fulltext
#* @serializer unboxedJSON
function(req, res, pmcid = "", doi = "", max_chars = 20000) {
  t0 <- Sys.time()
  pmcid <- toupper(trimws(as.character(pmcid)))
  doi   <- trimws(as.character(doi))

  if (!nzchar(pmcid) && !nzchar(doi)) {
    res$status <- 400
    return(list(error = "Supply either pmcid (e.g. PMC1234567) or doi."))
  }

  resolved_from_doi <- FALSE
  if (!nzchar(pmcid)) {
    pmcid <- tryCatch(resolve_pmcid_from_doi(doi), error = function(e) {
      message("[Fulltext] ", conditionMessage(e))
      structure(NA_character_, failed = TRUE)
    })
    resolved_from_doi <- TRUE
    if (isTRUE(attr(pmcid, "failed"))) {
      res$status <- 502
      return(list(
        doi = doi, status = "failed",
        error = "Europe PMC could not be reached to look up that DOI. Please try again later."
      ))
    }
    if (is.na(pmcid)) {
      return(list(
        doi = doi, status = "not_open_access",
        error = "No Europe PMC record with a PMCID for that DOI, so no open-access full text."
      ))
    }
  }

  out <- tryCatch(
    fetch_epmc_fulltext(pmcid, max_chars = max_chars),
    error = function(e) list(pmcid = pmcid, status = "failed", error = conditionMessage(e))
  )

  # Logged on the same store as searches, as its own event, so the funnel can
  # show how often full text is actually wanted versus just search.
  agent_session <- trimws(req$HTTP_X_SESSION_ID %||% "")
  agent_client  <- trimws(req$HTTP_X_CLIENT_NAME %||% "")
  tryCatch(
    log_search_to_s3(
      search_term  = pmcid,
      duration_sec = as.numeric(difftime(Sys.time(), t0, units = "secs")),
      result_count = if (identical(out$status, "success")) 1L else 0L,
      source_type  = "EPMC_FULLTEXT",
      channel      = if (grepl("uptime-probe|abstractinator-probe",
                               tolower(agent_client))) "probe" else "agent",
      event        = "fulltext",
      session      = if (nzchar(agent_session)) agent_session else NA_character_,
      client       = if (nzchar(agent_client))  agent_client  else NA_character_,
      max_results  = suppressWarnings(as.integer(max_chars)),
      returned     = if (is.null(out$chars)) NA_integer_ else out$chars,
      total_found  = if (is.null(out$total_chars)) NA_integer_ else out$total_chars,
      from_cache   = isTRUE(out$from_cache),
      status       = if (identical(out$status, "success")) "ok"
                     else if (identical(out$status, "not_open_access")) "empty" else "error"
    ),
    error = function(e) message("[Logger] Fulltext log failed: ", e$message)
  )

  if (identical(out$status, "failed")) res$status <- 502
  if (resolved_from_doi) out$doi <- doi
  out
}

#* Search immunology/virology literature across multiple databases
#* @param q Search term (1-200 characters)
#* @param limit Maximum results to return, 1-100 (default 25)
#* @param abstract_chars Truncate each abstract to this many characters; 0 omits abstracts (default 1500)
#* @param deep "true" for a deep search: up to 250 results per source instead of 50 (slower)
#* @param sort "relevance" (default): best match first; "date": newest first; "balanced": round-robin across databases
#* @get /search
#* @serializer unboxedJSON list(na = "null")
function(req, res, q = "", limit = 25, abstract_chars = 1500, deep = "false",
         offset = 0, sources = "", sort = "relevance") {
  q <- trimws(as.character(q))
  if (!nzchar(q) || nchar(q) > MAX_QUERY_CHARS) {
    res$status <- 400
    return(list(error = sprintf("q must be 1-%d characters.", MAX_QUERY_CHARS)))
  }
  sort <- tolower(trimws(as.character(sort)))
  if (!nzchar(sort)) sort <- "relevance"
  if (!sort %in% c("relevance", "date", "balanced")) {
    res$status <- 400
    return(list(error = 'sort must be "relevance", "date" or "balanced".'))
  }
  limit <- suppressWarnings(as.integer(limit))
  if (is.na(limit)) limit <- 25L
  limit <- max(1L, min(limit, MAX_RETURN))
  abstract_chars <- suppressWarnings(as.integer(abstract_chars))
  if (is.na(abstract_chars)) abstract_chars <- 1500L
  abstract_chars <- max(0L, min(abstract_chars, 10000L))

  offset <- suppressWarnings(as.integer(offset))
  if (is.na(offset) || offset < 0L) offset <- 0L

  # Friendly groups as well as exact source names, matched as substrings so
  # "preprint" catches both bioRxiv and medRxiv. Note this filters the result
  # set rather than the dispatch: one cache entry per query serves every
  # sources= combination, instead of fragmenting the cache per combination.
  SOURCE_GROUPS <- list(
    papers    = c("epmc", "openalex"),
    grants    = c("nih", "nsf"),
    preprints = c("preprint"),
    trials    = c("clinicaltrials")
  )
  keep_pat <- character(0)
  if (nzchar(trimws(as.character(sources)))) {
    toks <- tolower(trimws(strsplit(as.character(sources), ",")[[1]]))
    toks <- toks[nzchar(toks)]
    for (tk in toks) {
      keep_pat <- c(keep_pat, if (!is.null(SOURCE_GROUPS[[tk]])) SOURCE_GROUPS[[tk]] else tk)
    }
  }

  deep <- tolower(as.character(deep)) %in% c("true", "1", "yes")
  per_source <- if (deep) DEEP_SEARCH_LIMIT else 50L

  # Optional bring-your-own keys via headers (never logged or stored)
  core_key  <- trimws(req$HTTP_X_CORE_KEY %||% "")
  uspto_key <- trimws(req$HTTP_X_USPTO_KEY %||% "")

  t0 <- Sys.time()
  out <- tryCatch(
    orchestrate_data_extraction_cached(search_term = q, limit = per_source, core_key = core_key, uspto_key = uspto_key),
    error = function(e) e
  )
  if (inherits(out, "error")) {
    # The detail can include file paths and upstream URLs, so it goes to the
    # server log, not to the caller.
    message("[API] Search failed for '", q, "': ", conditionMessage(out))
    res$status <- 500
    return(list(error = "Search failed. Please try again later."))
  }

  df <- out$deduplicated_data
  # Sources that errored this time (e.g. Europe PMC returning 503). Results
  # are then incomplete and were not cached.
  failed_src <- as.character(out$failed_sources %||% character(0))
  
  # Who is asking. The MCP server forwards a hashed session id and the client
  # name it received at initialize; both are absent for a direct REST caller.
  # No IP address is ever recorded (SECURITY.md).
  agent_session <- trimws(req$HTTP_X_SESSION_ID %||% "")
  agent_client  <- trimws(req$HTTP_X_CLIENT_NAME %||% "")
  log_channel   <- if (grepl("uptime-probe|abstractinator-probe",
                             tolower(agent_client))) "probe" else "agent"

  # Logged on every exit path below, after the result set is known.
  log_this_search <- function(total_found, returned, source_counts, status) {
    tryCatch(
      log_search_to_s3(
        search_term    = q,
        duration_sec   = as.numeric(difftime(Sys.time(), t0, units = "secs")),
        result_count   = returned,
        source_type    = if (identical(out$metadata$source, "CACHE")) "CACHE" else "API",
        core_key = core_key, uspto_key = uspto_key,
        channel        = log_channel,
        event          = "search",
        session        = if (nzchar(agent_session)) agent_session else NA_character_,
        client         = if (nzchar(agent_client))  agent_client  else NA_character_,
        deep           = deep,
        max_results    = limit,
        abstract_chars = abstract_chars,
        total_found    = total_found,
        returned       = returned,
        from_cache     = identical(out$metadata$source, "CACHE"),
        source_counts  = source_counts,
        status         = status
      ),
      error = function(e) message("[Logger] Agent log failed: ", e$message)
    )
  }
  
  # Each source returns a ranked sample (its top N), not every match. This
  # says, per source, how many records were retrieved, how many the source
  # reported matching in total (null if it doesn't say), and whether it ran
  # cleanly ("ok"), stopped part-way ("partial") or failed.
  sc <- out$source_counts
  per_source <- if (is.data.frame(sc) && nrow(sc) > 0) {
    lapply(seq_len(nrow(sc)), function(i) list(
      source = sc$source[i], retrieved = sc$retrieved[i],
      total_matches = sc$total[i],   # NA serialises as null
      status = sc$status[i]))
  } else list()
  retrieved_at <- out$metadata$retrieved_at
  retrieved_at <- if (inherits(retrieved_at, "POSIXt"))
    format(retrieved_at, "%Y-%m-%dT%H:%M:%SZ", tz = "UTC") else NULL

  base <- list(
    query = q,
    deep = deep,
    from_cache = identical(out$metadata$source, "CACHE"),
    # When the sources were queried (a cached result can be up to 7 days old).
    retrieved_at = retrieved_at,
    unavailable_sources = I(failed_src),
    sources = per_source,
    seconds = round(as.numeric(difftime(Sys.time(), t0, units = "secs")), 1)
  )
  if (is.null(df) || nrow(df) == 0) {
    log_this_search(0L, 0L, NULL, if (length(failed_src)) "partial" else "empty")
    return(c(base, list(total_found = 0, returned = 0, offset = offset, available = 0,
                        has_more = FALSE, source_counts = setNames(list(), character(0)),
                        results = list())))
  }

  cols <- c(title = "Title", abstract = "Abstract", authors = "Authors",
            publication_date = "PublicationDate", doi = "DOI", url = "URL",
            source = "Source", primary_cell = "primary_cell",
            primary_virus = "primary_virus", primary_bacteria = "primary_bacteria",
            primary_modality = "primary_modality",
            is_bioinformatics = "is_bioinformatics",
            # pmcid tells an agent which articles /fulltext can actually serve;
            # is_open_access says so explicitly. primary_bacteria was already
            # promised by the tool description and llms.txt but never returned.
            pmcid = "PMCID", pmid = "PMID", is_open_access = "IsOpenAccess",
            is_retracted = "IsRetracted",
            # Clinical trials only; null on every other record.
            trial_status = "TrialStatus", trial_start = "TrialStart", trial_end = "TrialEnd",
            phase = "Phase", interventions = "Interventions", conditions = "Conditions",
            intervention_other_names = "InterventionOtherNames", lead_sponsor = "LeadSponsor",
            trial_references = "TrialReferences",
            # copies of the same work from other databases, folded into this one
            merged_from = "MergedFrom")
  # Every record carries every key, with null where a source has no value, so
  # clients can rely on the shape rather than checking for missing fields.
  for (cl in setdiff(unname(cols), names(df))) df[[cl]] <- NA
  slim <- df[, unname(cols), drop = FALSE]
  names(slim) <- names(cols)
  slim <- as.data.frame(lapply(slim, function(x) strip_invisible(if (is.list(x)) vapply(x, function(v) paste(unlist(v), collapse = "; "), "") else x)),
                        stringsAsFactors = FALSE)

  # Source-balanced selection: round-robin across databases instead of
  # returning the first N rows (which would all come from one source).
  if (length(keep_pat)) {
    src_l <- tolower(slim$source)
    hit <- Reduce(`|`, lapply(keep_pat, function(pt) grepl(pt, src_l, fixed = TRUE)))
    slim <- slim[hit, , drop = FALSE]
  }

  # One relevance score per record, comparable across databases
  # (R/relevance.R), scored on the full abstract before any truncation.
  slim$relevance <- relevance_score(slim$title, slim$abstract, q)

  picked <- if (sort == "balanced") {
    # Round-robin across databases, each in its own order.
    slim %>%
      group_by(source) %>%
      mutate(.rank = row_number()) %>%
      ungroup() %>%
      arrange(.rank) %>%
      select(-.rank)
  } else {
    has_abs <- !is.na(slim$abstract) & nzchar(trimws(slim$abstract))
    slim[relevance_order(slim$relevance, slim$publication_date, has_abs, sort = sort), , drop = FALSE]
  }

  # Deterministic ordering above, so paging cannot repeat or skip a record.
  balanced_total <- nrow(picked)
  picked <- if (offset >= balanced_total) picked[0, , drop = FALSE]
            else picked[seq.int(offset + 1L, balanced_total), , drop = FALSE]
  picked <- head(picked, limit)

  if ("abstract" %in% names(picked)) {
    if (abstract_chars == 0) {
      picked$abstract <- NULL
    } else {
      long <- !is.na(picked$abstract) & nchar(picked$abstract) > abstract_chars
      picked$abstract[long] <- paste0(substr(picked$abstract[long], 1, abstract_chars), "...")
    }
  }

  src <- as.list(table(df$Source))
  log_this_search(nrow(df), nrow(picked), src, if (length(failed_src)) "partial" else "ok")

  c(base, list(
    total_found = nrow(df),
    returned = nrow(picked),
    offset = offset,
    # total_found is the whole deduplicated pool; available is what is
    # actually pageable after any sources= filter. They differ when filtering.
    available = balanced_total,
    has_more = (offset + nrow(picked)) < balanced_total,
    sort = sort,
    source_counts = src,
    results = picked
  ))
}

# --- Program registry --------------------------------------------------------

# One query parameter as a single trimmed string: "" when absent, NA when
# repeated or not valid UTF-8, so validation can reject it.
registry_param <- function(x) {
  x <- as.character(x)
  if (length(x) == 0L) return("")
  if (length(x) != 1L || is.na(x) || !validUTF8(x)) return(NA_character_)
  trimws(x)
}

# A program or name parameter: 1-100 characters when required, 0-100 otherwise.
registry_name_ok <- function(x, required) {
  n <- if (is.na(x)) NA_integer_ else nchar(x, allowNA = TRUE)
  !is.na(n) && n <= MAX_REGISTRY_CHARS && (n > 0L || !required)
}

# Logged on the same store as searches, under its own event name, after the
# handler knows how the lookup went.
log_registry_call <- function(req, event, term, t0, out, returned = NA_integer_) {
  agent_session <- trimws(req$HTTP_X_SESSION_ID %||% "")
  agent_client  <- trimws(req$HTTP_X_CLIENT_NAME %||% "")
  tryCatch(
    log_search_to_s3(
      search_term  = term,
      duration_sec = as.numeric(difftime(Sys.time(), t0, units = "secs")),
      source_type  = "REGISTRY",
      channel      = if (grepl("uptime-probe|abstractinator-probe",
                               tolower(agent_client))) "probe" else "agent",
      event        = event,
      session      = if (nzchar(agent_session)) agent_session else NA_character_,
      client       = if (nzchar(agent_client))  agent_client  else NA_character_,
      returned     = returned,
      status       = if (out$status < 400L) "ok" else if (out$status == 404L) "empty" else "error"
    ),
    error = function(e) message("[Logger] Registry log failed: ", e$message)
  )
}

# Run a registry lookup; a failure is logged here and reported as a 500
# without detail (it can include file paths).
run_registry <- function(what, expr) {
  out <- tryCatch(expr, error = function(e) e)
  if (inherits(out, "error")) {
    message("[API] Registry ", what, " failed: ", conditionMessage(out))
    out <- registry_result(500, list(error = "Registry lookup failed. Please try again later."))
  }
  out
}

#* One therapy program from the program registry: its aliases, linked trials and recent changes
#* @param id AXP ID (e.g. AXP000001) or any name or code of the program (1-100 characters)
#* @get /program
#* @serializer unboxedJSON list(na = "null")
function(req, res, id = "") {
  t0 <- Sys.time()
  id <- registry_param(id)
  if (!registry_name_ok(id, required = TRUE)) {
    res$status <- 400
    return(list(error = sprintf("id must be 1-%d characters: an AXP ID or a name.", MAX_REGISTRY_CHARS)))
  }
  out <- run_registry(sprintf("lookup of '%s'", id), registry_program(REGISTRY_DB, id))
  log_registry_call(req, "program", id, t0, out)
  res$status <- out$status
  out$body
}

#* Changes to clinical trials seen in the weekly ClinicalTrials.gov snapshots
#* @param since Changes seen on or after this date, YYYY-MM-DD (default 30 days ago)
#* @param program Only changes to this program's trials: AXP ID or name
#* @param modality Only changes to programs of this therapy category, e.g. "Oncolytic virus"
#* @param significance "major" (major only), "minor" (major and minor) or "info" (everything, the default)
#* @param limit Maximum events to return, 1-500 (default 100)
#* @get /changes
#* @serializer unboxedJSON list(na = "null")
function(req, res, since = "", program = "", modality = "", significance = "info", limit = 100) {
  t0 <- Sys.time()
  since        <- registry_param(since)
  program      <- registry_param(program)
  modality     <- registry_param(modality)
  significance <- tolower(registry_param(significance))
  limit        <- registry_param(limit)

  if (is.na(since) || (nzchar(since) && (!grepl("^[0-9]{4}-[0-9]{2}-[0-9]{2}$", since) ||
                                          is.na(as.Date(since, format = "%Y-%m-%d"))))) {
    res$status <- 400
    return(list(error = "since must be a date as YYYY-MM-DD."))
  }
  if (!nzchar(since)) since <- format(Sys.Date() - 30, "%Y-%m-%d")
  if (!registry_name_ok(program, required = FALSE)) {
    res$status <- 400
    return(list(error = sprintf("program must be at most %d characters: an AXP ID or a name.",
                                MAX_REGISTRY_CHARS)))
  }
  # The therapy categories are the app's own (modality_alias_list in aliases.R),
  # matched without regard to case.
  if (!registry_name_ok(modality, required = FALSE)) {
    res$status <- 400
    return(list(error = "modality is not a therapy category."))
  }
  if (nzchar(modality)) {
    m <- match(tolower(modality), tolower(names(modality_alias_list)))
    if (is.na(m)) {
      res$status <- 400
      return(list(error = "modality is not a therapy category.",
                  modalities = I(names(modality_alias_list))))
    }
    modality <- names(modality_alias_list)[m]
  }
  if (!is.na(significance) && !nzchar(significance)) significance <- "info"
  if (is.na(significance) || !significance %in% REGISTRY_SIGNIFICANCE) {
    res$status <- 400
    return(list(error = "significance must be major, minor or info."))
  }
  if (!is.na(limit) && !nzchar(limit)) limit <- "100"
  if (is.na(limit) || !grepl("^[0-9]{1,3}$", limit) || as.integer(limit) < 1L || as.integer(limit) > MAX_CHANGES) {
    res$status <- 400
    return(list(error = sprintf("limit must be a whole number from 1 to %d.", MAX_CHANGES)))
  }
  limit <- as.integer(limit)

  out <- run_registry("changes", registry_changes(REGISTRY_DB, since = since, program = program,
                                                  modality = modality, significance = significance,
                                                  limit = limit))
  log_registry_call(req, "changes", if (nzchar(program)) program else NA_character_, t0, out,
                    returned = if (is.null(out$body$count)) NA_integer_ else out$body$count)
  res$status <- out$status
  out$body
}

# --- Feedback from agents ----------------------------------------------------

#* Report a problem with a result or a tool, for a human to review. The body is
#* JSON: category, message, and optionally tool and record. Everything in it is
#* untrusted (R/feedback.R): it is stored and forwarded as data and never echoed.
#* @post /feedback
#* @serializer unboxedJSON
function(req, res) {
  t0 <- Sys.time()
  b <- req$body
  if (!is.list(b)) b <- list()
  v <- feedback_validate(b$category, b$message, b$tool, b$record)
  session <- feedback_session(req$HTTP_X_SESSION_ID)
  client  <- feedback_client(req$HTTP_X_CLIENT_NAME)
  # Logged with the search log under its own event; the term is the category,
  # never the message.
  log_it <- function(status) tryCatch(
    log_search_to_s3(
      search_term  = if (isTRUE(v$ok)) v$fields$category else NA_character_,
      duration_sec = as.numeric(difftime(Sys.time(), t0, units = "secs")),
      channel      = if (grepl("uptime-probe|abstractinator-probe", tolower(client))) "probe" else "agent",
      event        = "feedback",
      session      = if (session != "nosession") session else NA_character_,
      client       = if (nzchar(client)) client else NA_character_,
      status       = status),
    error = function(e) message("[Logger] Feedback log failed: ", e$message))

  if (!isTRUE(v$ok)) {
    log_it("invalid")
    res$status <- 400
    return(list(error = v$error))
  }
  day_dir <- feedback_day_dir(get("CACHE_DIR", envir = globalenv()))
  over <- feedback_over_limit(feedback_counts(day_dir, session))
  if (!is.null(over)) {
    log_it("rate_limited")
    res$status <- 429
    return(list(error = over))
  }
  entry <- feedback_entry(v$fields, session, client)
  saved <- tryCatch({ feedback_write(day_dir, entry); TRUE }, error = function(e) {
    message("[Feedback] MCP save failed: ", conditionMessage(e))
    FALSE
  })
  if (!saved) {
    log_it("error")
    res$status <- 500
    return(list(error = "The report could not be stored. Please try again later."))
  }
  # Forward to Discord when configured. The stored copy is the record, so a
  # failure here is only logged. The webhook URL is never printed.
  webhook_url <- Sys.getenv("DATA_WEBHOOK_URL")
  if (nzchar(webhook_url)) {
    tryCatch({
      r <- httr::POST(webhook_url, body = feedback_discord_body(entry), encode = "json",
                      httr::add_headers(`User-Agent` = "R-Abstractinator-Bot"),
                      httr::timeout(10))
      if (httr::status_code(r) >= 300) message("[Feedback] Webhook returned HTTP ", httr::status_code(r))
    }, error = function(e) message("[Feedback] Webhook failed."))
  }
  log_it("ok")
  list(status = "stored",
       message = "Thanks. The report was stored for a human to review. It does not change any result by itself.")
}
