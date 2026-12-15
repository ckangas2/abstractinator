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

# --- 3. WORKER: FETCH NEW DATA ------------------------------------------------
get_content_data <- function(start_d, end_d) {
  date_fmt <- paste0(start_d, "/", end_d)
  servers <- c("biorxiv", "medrxiv")
  all_hits <- list()
  
  for (server in servers) {
    cursor <- 0
    keep_going <- TRUE
    
    while(keep_going) {
      url <- paste0("https://api.biorxiv.org/details/", server, "/", date_fmt, "/", cursor, "/json")
      
      req <- request(url) %>%
        req_timeout(30) %>%
        req_retry(max_tries = 3, max_seconds = 60)
      
      resp <- tryCatch({
        req_perform(req)
      }, error = function(e) NULL)
      
      # A page that fails after retries fails the whole run: storing a partial
      # window would move the newest stored date past records never fetched.
      if (is.null(resp)) {
        stop(sprintf("bioRxiv API page failed after retries: %s %s cursor %d",
                     server, date_fmt, cursor))
      }
      
      json <- fromJSON(resp_body_string(resp), simplifyVector = FALSE)
      chunk <- json$collection
      
      if (length(chunk) == 0) {
        keep_going <- FALSE
      } else {
        batch_df <- map_dfr(chunk, function(record) {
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
        })
        all_hits[[length(all_hits) + 1]] <- batch_df
        
        # FIXED PAGINATION LOGIC: 30 records maximum per page
        if (length(chunk) < 30) {
          keep_going <- FALSE 
        } else { 
          cursor <- cursor + 30 
        }
      }
    }
  }
  if (length(all_hits) == 0) return(NULL)
  bind_rows(all_hits)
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
                          overlap = OVERLAP_DAYS) {
  end <- if (nzchar(end_override)) as.Date(end_override) else as.Date(today) - 1L
  start <- if (nzchar(start_override)) as.Date(start_override) else
    as.Date(latest_stored) - overlap
  list(start = start, end = end)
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
  st$problems <- I(as.character(st$problems))   # always a JSON list, even of one
  tmp <- paste0(path, ".tmp")
  jsonlite::write_json(st, tmp, auto_unbox = TRUE, pretty = TRUE)
  if (!file.rename(tmp, path)) stop("Could not replace ", path)
  invisible(st)
}

# Check the store as it now stands, record the verdict, and say so if it's bad.
record_health <- function() {
  dates <- arrow::open_dataset(LOCAL_DB_DIR) %>% select(PublicationDate) %>%
    collect() %>% pull(PublicationDate)
  h <- biorxiv_health(dates)
  write_status(h)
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
  
  win <- update_window(latest_date_str,
                       start_override = Sys.getenv("START_DATE"),
                       end_override   = Sys.getenv("END_DATE"))
  start_date <- win$start
  end_date   <- win$end
  
  if (start_date > end_date) {
    send_discord_alert("SKIPPED", "Local Database is already up to date.")
    record_health()
    return(invisible(NULL))
  }
  
  # 2. FETCH NEW DATA
  send_discord_alert("STARTED", paste("Fetching updates from", start_date, "to", end_date))
  new_data <- get_content_data(as.character(start_date), as.character(end_date))
  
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
  record_health()
  invisible(NULL)
  
}, error = function(e) {
  send_discord_alert("CRITICAL FAILURE", e$message)
  # A failed run is unhealthy too, so the probe alerts even if Discord didn't.
  tryCatch(write_status(list(ok = FALSE,
                             problems = paste("update failed:", substr(conditionMessage(e), 1, 300)))),
           error = function(e2) NULL)
  quit(save = "no", status = 1)
})

# Run when called as a script (cron); sourcing it (tests) only defines things.
if (sys.nframe() == 0L) run_update()
