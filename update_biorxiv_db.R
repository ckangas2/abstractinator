library(httr2)
library(jsonlite)
library(dplyr)
library(purrr)
library(arrow)
library(stringr)
library(lubridate)

# --- 1. CONFIGURATION ---------------------------------------------------------
LOCAL_DB_DIR <- "biorxiv_local_db"
WEBHOOK_URL  <- Sys.getenv("DATA_WEBHOOK_URL") 

# --- 2. NOTIFICATION SYSTEM ---------------------------------------------------
send_discord_alert <- function(status, message) {
  timestamp <- Sys.time()
  log_msg <- paste0("[", timestamp, "] ", status, ": ", message)
  cat(log_msg, "\n") 
  
  if (nchar(WEBHOOK_URL) > 0) {
    color_code <- if(grepl("SUCCESS", status)) 5763719 else if(grepl("FAILURE", status)) 15548997 else 3447003
    
    tryCatch({
      payload <- list(
        content = paste0("**Abstractinator Update:** ", status),
        embeds = list(list(
          description = message,
          color = color_code,
          footer = list(text = paste("Time:", timestamp))
        ))
      )
      
      request(WEBHOOK_URL) %>%
        req_method("POST") %>%
        req_body_json(payload) %>%
        req_perform()
    }, error = function(e) cat("Webhook failed to fire.\n"))
  }
}

# --- RETRIES ----------------------------------------------------------------------
# httr2 retries only 429 and 503 by default, and not a dropped connection or a
# timeout, so on 2026-12-15 one bad moment at bioRxiv failed the run after 32
# seconds. Retry those too, backing off for up to 5 minutes per page. Every
# retried status is one that a later try can fix; a 404 or 400 is not retried.
BIORXIV_TRANSIENT <- c(408L, 429L, 500L, 502L, 503L, 504L)

biorxiv_retry <- function(req, max_tries = 6L, max_seconds = 300) {
  args <- list(req, max_tries = max_tries, max_seconds = max_seconds,
               is_transient = function(resp) httr2::resp_status(resp) %in% BIORXIV_TRANSIENT,
               backoff = function(i) min(60, 5 * 2^(i - 1)))
  # retry_on_failure (dropped connections, timeouts) needs httr2 >= 1.0.
  if ("retry_on_failure" %in% names(formals(httr2::req_retry))) args$retry_on_failure <- TRUE
  do.call(httr2::req_retry, args)
}

# The first two lines of an error on one line, capped, with any URL query
# string removed. Two because httr2 puts the cause ("Timeout was reached") on
# the line after "Failed to perform HTTP request."
short_reason <- function(msg) {
  if (is.null(msg) || !length(msg) || is.na(msg[1])) return("no reason given")
  lines <- trimws(strsplit(msg[1], "\n")[[1]])
  lines <- utils::head(lines[nzchar(lines)], 2L)
  if (!length(lines)) return("no reason given")
  out <- gsub("\\?[^[:space:]]*", "", paste(lines, collapse = " / "))
  substr(out, 1L, 200L)
}

# --- 3. WORKER: FETCH NEW DATA ------------------------------------------------
PAGE_SIZE <- 30L            # the API returns at most 30 records a page
MAX_FAILED_IN_A_ROW <- 3L   # then the server is treated as down for this run

# One page: list(records = <list from the API>) or list(error = "<why>").
fetch_page <- function(server, date_fmt, cursor) {
  url <- paste0("https://api.biorxiv.org/details/", server, "/", date_fmt, "/", cursor, "/json")
  why <- NULL
  resp <- tryCatch(request(url) %>% req_timeout(30) %>% biorxiv_retry() %>% req_perform(),
                   error = function(e) { why <<- conditionMessage(e); NULL })
  if (is.null(resp)) return(list(error = short_reason(why)))
  json <- tryCatch(fromJSON(resp_body_string(resp), simplifyVector = FALSE),
                   error = function(e) NULL)  # quiet-ok: handled below: reported as a failed page
  if (!is.list(json)) return(list(error = "reply was not JSON"))
  list(records = if (is.null(json$collection)) list() else json$collection)
}

# Every page of one server's window. A page that still fails after retries is
# skipped and named in $failed rather than ending the run: the pages that did
# arrive are kept, and the next run re-fetches this window (see resume_from).
# MAX_FAILED_IN_A_ROW failures in a row means the server is down, so stop.
page_through <- function(fetch, label = "") {
  pages <- list(); failed <- character(0)
  cursor <- 0L; in_a_row <- 0L
  repeat {
    r <- fetch(cursor)
    if (!is.null(r$error)) {
      failed <- c(failed, sprintf("%scursor %d (%s)", label, cursor, r$error))
      in_a_row <- in_a_row + 1L
      if (in_a_row >= MAX_FAILED_IN_A_ROW) break
      cursor <- cursor + PAGE_SIZE      # assume it was a full page and go on
      next
    }
    in_a_row <- 0L
    n <- length(r$records)
    if (n == 0L) break
    pages[[length(pages) + 1L]] <- r$records
    if (n < PAGE_SIZE) break
    cursor <- cursor + PAGE_SIZE
  }
  list(records = unlist(pages, recursive = FALSE), failed = failed)
}

record_row <- function(record, server) {
  tibble(
    DOI             = as.character(ifelse(is.null(record$doi), NA, record$doi)),
    Title           = as.character(ifelse(is.null(record$title), NA, record$title)),
    Abstract        = as.character(ifelse(is.null(record$abstract), NA, record$abstract)),
    Authors         = as.character(ifelse(is.null(record$authors), NA, record$authors)),
    Affiliations    = as.character(ifelse(is.null(record$author_corresponding_institution), NA, record$author_corresponding_institution)),
    PublicationDate = as.character(ifelse(is.null(record$date), NA, record$date)),
    Published_DOI   = {
      val <- record$published
      if (is.null(val) || val == "NA" || val == "") NA_character_ else as.character(val)
    },
    Source          = paste0("Preprint (", server, ")"),
    URL             = paste0("https://www.biorxiv.org/content/", record$doi, "v1")
  )
}

# list(data = <tibble or NULL>, failed = <pages that failed, as text>)
get_content_data <- function(start_d, end_d) {
  date_fmt <- paste0(start_d, "/", end_d)
  rows <- list(); failed <- character(0)
  for (server in c("biorxiv", "medrxiv")) {
    got <- page_through(function(cursor) fetch_page(server, date_fmt, cursor),
                        label = paste0(server, " "))
    failed <- c(failed, got$failed)
    if (length(got$records))
      rows[[length(rows) + 1L]] <- map_dfr(got$records, record_row, server = server)
  }
  list(data = if (length(rows)) bind_rows(rows) else NULL, failed = failed)
}

# --- SAFE WRITE ---------------------------------------------------------------
# Write to a hidden temp file, then rename over the real one. The rename is
# atomic, so a search running at that moment sees either the old file or the
# new one, never a half-written file. (Arrow ignores files starting with ".")
write_parquet_atomic <- function(df, file_path) {
  tmp_path <- file.path(dirname(file_path), paste0(".", basename(file_path), ".tmp"))
  arrow::write_parquet(df, tmp_path)
  if (!file.rename(tmp_path, file_path)) stop("Could not replace ", file_path)
}

# --- WHICH DAYS TO FETCH ---------------------------------------------------------
# Only whole days, and always re-read the last few already stored. The old rule
# (from the day after the newest stored preprint up to today) fetched today at
# 4:15am, kept the handful posted by then, and started tomorrow's run after
# today -- so from 2026-10-03 most of each day's preprints were never fetched.
# Re-reading OVERLAP_DAYS also catches preprints the API lists late and runs
# that were missed; duplicates are dropped by DOI when the year file is written.
# START_DATE / END_DATE (YYYY-MM-DD) override the window for a backfill.
OVERLAP_DAYS <- 3L

update_window <- function(latest_stored, today = Sys.Date(),
                          start_override = "", end_override = "",
                          overlap = OVERLAP_DAYS, resume_from = NULL) {
  end <- if (nzchar(end_override)) as.Date(end_override) else as.Date(today) - 1L
  start <- if (nzchar(start_override)) as.Date(start_override) else
    as.Date(latest_stored) - overlap
  # A run that lost pages leaves resume_from: start no later than that.
  resume <- if (is.character(resume_from) && length(resume_from) == 1L)
    tryCatch(as.Date(resume_from), error = function(e) as.Date(NA)) else as.Date(NA)  # quiet-ok: a malformed resume date is ignored
  if (!nzchar(start_override) && !is.na(resume) && resume < start)
    start <- resume
  list(start = start, end = end)
}

# The previous run's resume_from, if it left one.
read_resume_from <- function(path = file.path(LOCAL_DB_DIR, "_status.json")) {
  if (!file.exists(path)) return(NULL)
  st <- tryCatch(jsonlite::read_json(path), error = function(e) NULL)  # quiet-ok: no status file yet means no resume point
  r <- if (is.list(st)) st$resume_from else NULL
  if (is.character(r) && length(r) == 1L) r else NULL
}

# --- IS THE STORE HEALTHY? -----------------------------------------------------
# A run can succeed and still leave the store short: from 2026-10-03 every run
# "succeeded" while fetching a handful of preprints a day, and nothing noticed
# for two months. So after every run, compare the last complete week with the
# weeks before it and write the verdict to _status.json, which the uptime probe
# reads (deploy/biorxiv_status.py) and alerts on. Arrow skips files starting
# with "_", so the status file never looks like data.
#
# The week checked ends OVERLAP_DAYS before yesterday, because the newest days
# are still filling in. Alert when it holds under a quarter of the usual week
# (the median of the 8 weeks before): low enough that a holiday week passes,
# high enough that the 2026 gap (single digits a day) would have been caught in
# its first week. Also alert when the newest preprint is several days old.
HEALTH_MIN_RATIO <- 0.25
HEALTH_WEEKS     <- 8L

biorxiv_health <- function(dates, today = Sys.Date(), lag = OVERLAP_DAYS,
                           weeks = HEALTH_WEEKS, min_ratio = HEALTH_MIN_RATIO) {
  d <- as.Date(dates[!is.na(dates)])
  today <- as.Date(today)
  end <- today - 1L - lag
  in_week <- function(k) sum(d > end - 7L * (k + 1L) & d <= end - 7L * k)
  recent <- in_week(0L)
  usual  <- stats::median(vapply(seq_len(weeks), in_week, numeric(1)))
  latest <- if (length(d)) max(d) else as.Date(NA)
  problems <- character(0)
  if (is.na(latest) || latest < end - 1L)
    problems <- c(problems, sprintf("newest preprint is from %s", format(latest)))
  if (usual == 0) {
    problems <- c(problems, sprintf("no preprints at all in the %d weeks before %s", weeks, format(end - 6L)))
  } else if (recent < min_ratio * usual) {
    problems <- c(problems, sprintf("%d preprints in the week to %s, against a usual %d",
                                    recent, format(end), round(usual)))
  }
  list(ok = length(problems) == 0L, latest = format(latest),
       week_ending = format(end), recent_week = recent, usual_week = usual,
       problems = problems)
}

write_status <- function(status, path = file.path(LOCAL_DB_DIR, "_status.json"),
                         finished_at = Sys.time()) {
  st <- c(list(finished_at = format(finished_at, "%Y-%m-%dT%H:%M:%SZ", tz = "UTC")), status)
  st <- st[!vapply(st, is.null, logical(1))]      # absent, not {}
  st$problems <- I(as.character(st$problems))   # always a JSON list, even of one
  if (!is.null(st$failed_pages)) st$failed_pages <- I(as.character(st$failed_pages))
  tmp <- paste0(path, ".tmp")
  jsonlite::write_json(st, tmp, auto_unbox = TRUE, pretty = TRUE)
  if (!file.rename(tmp, path)) stop("Could not replace ", path)
  invisible(st)
}

# Check the store as it now stands, record the verdict, and say so if it's bad.
record_health <- function(extra = list()) {
  dates <- arrow::open_dataset(LOCAL_DB_DIR) %>% select(PublicationDate) %>%
    collect() %>% pull(PublicationDate)
  h <- biorxiv_health(dates)
  write_status(c(h, extra))
  if (!h$ok) send_discord_alert("WARNING", paste("Preprint store looks short:",
                                                 paste(h$problems, collapse = "; ")))
  invisible(h)
}

# ==============================================================================
# MAIN LOGIC
# ==============================================================================

run_update <- function() tryCatch({
  
  if (!dir.exists(LOCAL_DB_DIR)) {
    stop(sprintf("Local database directory '%s' not found. Run builder script first.", LOCAL_DB_DIR))
  }
  
  # 1. READ LATEST DATE FROM LOCAL DIRECTORY
  master_ds <- arrow::open_dataset(LOCAL_DB_DIR)
  
  latest_date_str <- master_ds %>% 
    select(PublicationDate) %>% 
    collect() %>%
    pull(PublicationDate) %>%
    max(na.rm = TRUE)
  
  prev_resume <- read_resume_from()
  win <- update_window(latest_date_str,
                       start_override = Sys.getenv("START_DATE"),
                       end_override   = Sys.getenv("END_DATE"),
                       resume_from    = prev_resume)
  start_date <- win$start
  end_date   <- win$end
  
  if (start_date > end_date) {
    send_discord_alert("SKIPPED", "Local Database is already up to date.")
    record_health(list(resume_from = prev_resume))
    return(invisible(NULL))
  }
  
  # 2. FETCH NEW DATA
  send_discord_alert("STARTED", paste("Fetching updates from", start_date, "to", end_date))
  fetched  <- get_content_data(as.character(start_date), as.character(end_date))
  new_data <- fetched$data
  # Pages that failed: keep what arrived, and start the next run from this
  # window's start so they are fetched again.
  run_info <- list(failed_pages = fetched$failed,
                   resume_from  = if (length(fetched$failed)) format(start_date) else NULL)
  
  # 3. YEAR-BY-YEAR PARTITION UPDATING
  if (!is.null(new_data) && nrow(new_data) > 0) {
    
    # Extract year to determine which partition files to update
    new_data <- new_data %>% mutate(Year = substring(PublicationDate, 1, 4))
    years_to_update <- unique(new_data$Year)
    added <- 0L
    
    for (yr in years_to_update) {
      yr_data <- new_data %>% filter(Year == yr) %>% select(-Year)
      file_path <- file.path(LOCAL_DB_DIR, paste0("biorxiv_", yr, ".parquet"))
      
      if (file.exists(file_path)) {
        # Load only the specific year into RAM, bind, and overwrite
        existing_df <- arrow::read_parquet(file_path)
        combined_df <- bind_rows(existing_df, yr_data) %>%
          distinct(DOI, .keep_all = TRUE) %>%
          arrange(desc(PublicationDate))
        added <- added + (nrow(combined_df) - nrow(existing_df))
        
        write_parquet_atomic(combined_df, file_path)
      } else {
        # Create a new partition file if the year just rolled over
        yr_new <- yr_data %>% distinct(DOI, .keep_all = TRUE) %>% arrange(desc(PublicationDate))
        added <- added + nrow(yr_new)
        write_parquet_atomic(yr_new, file_path)
      }
    }
    
    send_discord_alert("SUCCESS", paste("Local database updated. Fetched", nrow(new_data),
                                        "records,", added, "of them new."))
    
  } else {
    send_discord_alert("COMPLETE", "No new records found in API.")
  }
  if (length(fetched$failed)) {
    send_discord_alert("PARTIAL", sprintf(
      "%d page(s) failed after retries and were skipped; the rest was stored. The next run re-fetches from %s. %s",
      length(fetched$failed), format(start_date),
      paste(utils::head(fetched$failed, 3L), collapse = "; ")))
  }
  record_health(run_info)
  invisible(NULL)
  
}, error = function(e) {
  send_discord_alert("CRITICAL FAILURE", e$message)
  # A failed run is unhealthy too, so the probe alerts even if Discord didn't.
  # Keep any resume_from a previous partial run left.
  tryCatch(write_status(list(ok = FALSE,
                             problems = paste("update failed:", substr(conditionMessage(e), 1, 300)),
                             resume_from = read_resume_from())),
           error = function(e2) NULL)  # quiet-ok: already failing and alerted; the status file is extra
  quit(save = "no", status = 1)
})

# Run when called as a script (cron); sourcing it (tests) only defines things.
if (sys.nframe() == 0L) run_update()
