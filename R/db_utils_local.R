# db_utils_local.R
# Protocol: Local Filesystem Caching (Mimicking S3 Partitioning)

library(digest)

CACHE_DIR <- ".cache/s3_mimic/"

# Bump this whenever the SHAPE of a cached result changes: a new column, a
# renamed field, different dedup output. Old entries then hash to a different
# filename and are simply never found, instead of being served with the new
# fields missing -- which is how the clinicaltrials.gov Phase column failed to
# appear on repeat searches. Invalidating is cheap: the window is 7 days.
CACHE_SCHEMA_VERSION <- 14L  # 14: bioRxiv/medRxiv store backfilled from 2026-10-03 (daily update had been dropping most preprints)
                             # 13: trials keep other intervention names, lead sponsor, cited PMIDs, last update
if (!dir.exists(CACHE_DIR)) dir.create(CACHE_DIR, recursive = TRUE)

# --- KEY GENERATION ---
# variant: anything else that changes how records are tagged, so two searches
# that would tag differently never share an entry. The orchestrator passes the
# MeSH mode and a fingerprint of the alias lists (see cache_variant()).
get_cache_key <- function(search_term, has_elsevier = FALSE, has_uspto = FALSE, has_core = FALSE, limit = 50,
                          variant = NULL) {
  clean_term <- tolower(trimws(search_term))
  
  signature <- paste0(
    clean_term, 
    "|elsevier:", isTRUE(has_elsevier), 
    "|uspto:", isTRUE(has_uspto),
    "|core:", isTRUE(has_core),
    "|schema:", CACHE_SCHEMA_VERSION
  )
  # Deep searches (limit != 50) get their own cache entries. Standard searches keep
  # the original signature, so existing cache files stay valid.
  if (!is.null(limit) && as.integer(limit) != 50L) {
    signature <- paste0(signature, "|limit:", as.integer(limit))
  }
  if (!is.null(variant) && nzchar(variant)) {
    signature <- paste0(signature, "|", variant)
  }
  
  file_hash <- digest::digest(signature, algo = "md5")
  return(paste0(file_hash, ".rds"))
}

# --- CHECK ---
check_s3_cache <- function(search_term, elsevier_key = NULL, uspto_key = NULL, core_key = NULL, max_age_days = 7, limit = 50,
                          variant = NULL) {
  has_elsevier <- !is.null(elsevier_key) && nchar(trimws(elsevier_key)) > 0
  has_uspto    <- !is.null(uspto_key) && nchar(trimws(uspto_key)) > 0
  has_core     <- !is.null(core_key) && nchar(trimws(core_key)) > 0
  
  s3_file <- get_cache_key(search_term, has_elsevier, has_uspto, has_core, limit, variant)
  full_path <- file.path(CACHE_DIR, s3_file)
  
  if (!file.exists(full_path)) return(FALSE)
  
  # Check age of the local file
  info <- file.info(full_path)
  last_mod_date <- info$mtime
  age_in_days <- as.numeric(difftime(Sys.time(), last_mod_date, units = "days"))
  
  if (age_in_days > max_age_days) {
    message(sprintf("[LocalCache] Cache STALE (%.1f days).", age_in_days))
    return(FALSE)
  }
  return(TRUE)
}

# --- FETCH ---
fetch_from_s3 <- function(search_term, elsevier_key = NULL, uspto_key = NULL, core_key = NULL, limit = 50,
                          variant = NULL) {
  has_elsevier <- !is.null(elsevier_key) && nchar(trimws(elsevier_key)) > 0
  has_uspto    <- !is.null(uspto_key) && nchar(trimws(uspto_key)) > 0
  has_core     <- !is.null(core_key) && nchar(trimws(core_key)) > 0
  
  s3_file <- get_cache_key(search_term, has_elsevier, has_uspto, has_core, limit, variant)
  full_path <- file.path(CACHE_DIR, s3_file)
  
  message(sprintf("[LocalCache] Fetching partition: %s (E:%s U:%s C:%s)", search_term, has_elsevier, has_uspto, has_core))
  
  if (!file.exists(full_path)) return(NULL)
  
  tryCatch({
    readRDS(full_path)
  }, error = function(e) {
    warning(paste("[LocalCache] Load failed:", e$message))
    return(NULL)
  })
}

# --- SAVE ---
save_to_s3 <- function(search_term, data, elsevier_key = NULL, uspto_key = NULL, core_key = NULL, limit = 50,
                          variant = NULL) {
  has_elsevier <- !is.null(elsevier_key) && nchar(trimws(elsevier_key)) > 0
  has_uspto    <- !is.null(uspto_key) && nchar(trimws(uspto_key)) > 0 # Fixed the logic error from original if needed, but keeping consistent with pattern
  has_core     <- !is.null(core_key) && nchar(trimws(core_key)) > 0
  
  s3_file <- get_cache_key(search_term, has_elsevier, has_uspto, has_core, limit, variant)
  full_path <- file.path(CACHE_DIR, s3_file)
  
  message(sprintf("[LocalCache] Saving partition: %s (E:%s U:%s C:%s)", search_term, has_elsevier, has_uspto, has_core))
  
  tryCatch({
    # Temp file + rename: several API processes share this cache, and a rename
    # is atomic, so a reader never sees a half-written file.
    tmp <- paste0(full_path, ".tmp", Sys.getpid())
    on.exit(unlink(tmp), add = TRUE)
    saveRDS(data, file = tmp)
    file.rename(tmp, full_path)
  }, error = function(e) {
    warning(paste("[LocalCache] Save failed:", e$message))
    FALSE
  })
}
