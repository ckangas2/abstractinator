library(arrow)
library(dplyr)
library(stringr)
# aws.s3 removed: Fully self-custodied local execution

# ==============================================================================
# bioRxiv / medRxiv Extraction - Local Partitioned Parquet
# Target: 'biorxiv_local_db' directory
# ==============================================================================

# Split a search into the pieces that must all match:
#   'IL-2 (CD25)'                -> "IL-2", "CD25"
#   '"oncolytic virus" melanoma' -> "oncolytic virus", "melanoma"
biorxiv_query_terms <- function(search_term) {
  phrases <- regmatches(search_term, gregexpr('"[^"]+"', search_term))[[1]]
  rest <- search_term
  for (ph in phrases) rest <- sub(ph, " ", rest, fixed = TRUE)
  phrases <- gsub('"', "", phrases)
  words <- strsplit(trimws(rest), "[[:space:]]+")[[1]]
  # strip surrounding brackets/quotes/punctuation from each word
  words <- gsub("^[][(){}\"',;:]+|[][(){}\"',;:]+$", "", words)
  words <- words[nzchar(words) & !toupper(words) %in% c("AND", "OR", "NOT")]
  terms <- unique(trimws(c(phrases, words)))
  head(terms[nzchar(terms)], 8)
}

# A search word must start a word in the text: "NK" matches "NK cells" and
# "NKG2D" but not "unknown" or "link". The end is left open so "cell" still
# matches "cells". Arrow evaluates this with RE2, so regex characters in the
# term are escaped.
biorxiv_term_pattern <- function(term) {
  paste0("(^|[^A-Za-z0-9])", gsub("([][{}()+*^$|\\\\?.])", "\\\\\\1", term))
}

get_biorxiv_data <- function(search_term, limit = 500) {
  
  # Defensive Input Validation
  stopifnot(
    "Search term must be a valid string" = is.character(search_term) && nchar(trimws(search_term)) > 0,
    "Limit must be numeric and positive" = is.numeric(limit) && limit > 0
  )
  
  print(paste0("    > [bioRxiv] Lazy Searching Local Parquet Directory for: ", search_term))
  
  # Map to the new local partitioned directory structure
  local_db_path <- "biorxiv_local_db"
  
  # A missing or unreadable local index, or a query error, raises: safe_source()
  # then marks bioRxiv as failed (so the search isn't cached as complete)
  # instead of reporting that no preprints matched.
  if (!dir.exists(local_db_path)) {
    stop(sprintf("bioRxiv local index '%s' not found", local_db_path))
  }
  
  # 1. MOUNT DATASET (Out-of-core memory mapping)
  ds <- arrow::open_dataset(local_db_path, format = "parquet")
  
  # 2. EXECUTE LAZY QUERY
  # Behave like the other databases: every word must appear (in the title or the
  # abstract), "quoted phrases" stay together, and AND/OR/NOT and brackets are
  # ignored. Each term must start a word (biorxiv_term_pattern), and the newest
  # preprints come first. Arrow runs this natively in C++, so the data stays
  # out of RAM.
  terms <- biorxiv_query_terms(search_term)
  if (length(terms) == 0) return(NULL)
  
  tryCatch({
    q <- ds %>%
      select(DOI, Title, Abstract, Authors, Affiliations, PublicationDate, Source, URL, Published_DOI)
    for (term in terms) {
      pat <- biorxiv_term_pattern(term)
      q <- q %>% filter(
        grepl(pat, Title, ignore.case = TRUE) |
          grepl(pat, Abstract, ignore.case = TRUE)
      )
    }
    # Take a wider pool of the newest matches, then keep the `limit` that match
    # the search best (R/relevance.R), as the other databases do with their own
    # ranking. Taking only the newest `limit` meant an older, closely matching
    # preprint never reached the results on a broad search.
    pool <- max(limit * 5L, 250L)
    hits_df <- q %>%
      arrange(desc(PublicationDate)) %>%
      head(pool) %>%
      collect() # <--- Data enters active RAM only here
    
    if (nrow(hits_df) == 0) return(NULL)
    if (nrow(hits_df) > limit && exists("relevance_score", mode = "function")) {
      rel <- relevance_score(hits_df$Title, hits_df$Abstract, search_term)
      hits_df <- hits_df[relevance_order(rel, hits_df$PublicationDate), , drop = FALSE]
      hits_df <- head(hits_df, limit)
    }
    
    print(paste0("    > [bioRxiv] Found ", nrow(hits_df), " raw hits."))
    
    # 3. SCHEMA MAPPING
    final_df <- hits_df %>%
      mutate(
        Published_DOI_biorxiv = as.character(Published_DOI), 
        PublicationDate = as.character(PublicationDate),
        Authors = as.character(Authors),
        AuthorAffiliations = if("Affiliations" %in% names(.)) as.character(Affiliations) else NA_character_,
        
        EPMC_ID = NA_character_,
        CORE_ID = NA_character_,
        NCTId = NA_character_
      ) %>%
      select(-Published_DOI) # Clean up temporary column
    
    return(final_df)
    
  }, error = function(e) {
    stop(sprintf("bioRxiv query failed: %s", conditionMessage(e)))
  })
}