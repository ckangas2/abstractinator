library(httr)
library(jsonlite)
library(dplyr)
library(purrr)

# --- Interventions and conditions ---------------------------------------------
# What a trial tests, as "Pembrolizumab (Drug); SBRT (Radiation)". The registry
# sends a table of interventions per study (jsonlite turns it into a data
# frame); the type says drug, biological, radiation, procedure and so on.
format_ctgov_interventions <- function(x) {
  if (is.null(x) || !is.data.frame(x) || nrow(x) == 0 || !"name" %in% names(x)) return(NA_character_)
  nm <- trimws(as.character(x$name))
  type <- if ("type" %in% names(x)) as.character(x$type) else rep(NA_character_, length(nm))
  type <- ifelse(is.na(type) | !nzchar(type), "",
                 paste0(" (", sub("^(.)", "\\U\\1", tolower(gsub("_", " ", type)), perl = TRUE), ")"))
  out <- unique(paste0(nm, type)[!is.na(nm) & nzchar(nm)])
  if (length(out)) paste(out, collapse = "; ") else NA_character_
}

# Other names the registry lists for the interventions, as "Pexa-Vec; JX-594".
# Development codes and brand names often appear only here, so they are the
# best free source of a therapy's aliases (and the program registry's).
format_ctgov_other_names <- function(x) {
  if (is.null(x) || !is.data.frame(x) || nrow(x) == 0 || !"otherNames" %in% names(x)) return(NA_character_)
  nm <- trimws(as.character(unlist(x$otherNames)))
  nm <- unique(nm[!is.na(nm) & nzchar(nm)])
  if (length(nm)) paste(nm, collapse = "; ") else NA_character_
}

# Papers the registration cites, as "PMID 12345678 (Result); PMID 2345678
# (Background)". RESULT and DERIVED references report the trial itself;
# BACKGROUND ones are earlier work the sponsor cited when registering it.
format_ctgov_references <- function(x) {
  if (is.null(x) || !is.data.frame(x) || nrow(x) == 0 || !"pmid" %in% names(x)) return(NA_character_)
  pmid <- trimws(as.character(x$pmid))
  type <- if ("type" %in% names(x)) as.character(x$type) else rep(NA_character_, length(pmid))
  keep <- !is.na(pmid) & nzchar(pmid)
  if (!any(keep)) return(NA_character_)
  type <- ifelse(is.na(type[keep]) | !nzchar(type[keep]), "",
                 paste0(" (", sub("^(.)", "\\U\\1", tolower(type[keep]), perl = TRUE), ")"))
  paste(unique(paste0("PMID ", pmid[keep], type)), collapse = "; ")
}

# The conditions a trial studies, as "Pancreatic Cancer; Metastatic Disease".
format_ctgov_conditions <- function(x) {
  x <- trimws(as.character(unlist(x)))
  x <- unique(x[!is.na(x) & nzchar(x)])
  if (length(x)) paste(x, collapse = "; ") else NA_character_
}

get_clinical_trials_data <- function(search_term, limit = 10000) {
  
  api_url <- "https://clinicaltrials.gov/api/v2/studies"
  print(paste0("clinicaltrials.gov: Searching for '", search_term, "' (Target Limit: ", limit, ")..."))
  
  all_studies_list <- list() # Store batches here
  next_token <- NULL         # The cursor
  total_fetched <- 0
  page_size_max <- 1000      # API Limit is usually 1000
  incomplete <- FALSE        # a later page failed: partial set, not cached
  total_hits <- NA_real_     # the registry's own count (countTotal = true)
  
  # --- THE PAGINATION LOOP ---
  while (total_fetched < limit) {
    
    # 1. Calculate safe page size (don't over-fetch on the last batch)
    remaining_needed <- limit - total_fetched
    current_page_size <- min(page_size_max, remaining_needed)
    
    # 2. Construct Query
    query_params <- list(
      format = "json",
      markupFormat = "markdown",
      `query.term` = search_term,
      countTotal = "true",
      pageSize = current_page_size
    )
    
    # Add token if this isn't the first loop
    if (!is.null(next_token)) {
      query_params$pageToken <- next_token
    }
    
    # 3. Fetch Data
    # We use tryCatch to prevent one bad page from crashing the whole pipeline
    response <- tryCatch({
      GET(url = api_url, query = query_params, add_headers(`accept` = "application/json"), httr::timeout(60))
    }, error = function(e) NULL)  # quiet-ok: handled below: stop() or marked incomplete
    
    if (is.null(response) || http_status(response)$category != "Success") {
      status <- if (is.null(response)) "network error" else http_status(response)$message
      # Nothing fetched yet: raise, so safe_source() marks the source as failed
      # instead of reporting that no trials matched.
      if (total_fetched == 0) stop(sprintf("clinicaltrials.gov request failed (%s)", status))
      warning(paste("clinicaltrials.gov API Error on a later batch:", status))
      incomplete <- TRUE
      break
    }
    
    # 4. Parse JSON
    api_data_raw <- content(response, "text", encoding = "UTF-8")
    api_data_parsed <- fromJSON(api_data_raw)
    if (is.na(total_hits)) total_hits <- suppressWarnings(as.numeric(api_data_parsed$totalCount %||% NA))
    
    # 5. Check if studies exist in this batch
    # Zero results come back as an empty list, where nrow() is NULL, so check
    # the shape explicitly instead of trusting nrow()
    studies <- api_data_parsed$studies
    if (is.null(studies) || length(studies) == 0 || !is.data.frame(studies) || nrow(studies) == 0) {
      break # No more data
    }
    
    studies_chunk <- api_data_parsed$studies
    
    # --- DATA EXTRACTION LOGIC (Vectorized for the Batch) ---
    # We extract columns safely using standard dplyr/base vectors
    
    # Helper to safely extract vector or return NAs of correct length
    safe_extract <- function(data, path_vec) {
      # This is a simplification; for deep JSON, vectors are safest
      # But since we have the dataframe 'studies_chunk', we access columns directly
      return(NULL) 
    }
    
    # Direct column access is safer than the deep list indexing
    # Note: jsonlite flattens these into a dataframe structure
    
    nct_ids <- studies_chunk$protocolSection$identificationModule$nctId
    official_titles <- studies_chunk$protocolSection$identificationModule$officialTitle
    brief_summaries <- studies_chunk$protocolSection$descriptionModule$briefSummary
    detailed_descriptions <- studies_chunk$protocolSection$descriptionModule$detailedDescription
    start_dates <- studies_chunk$protocolSection$statusModule$studyFirstPostDateStruct$date
    completion_dates <- studies_chunk$protocolSection$statusModule$completionDateStruct$date
    overall_statuses <- studies_chunk$protocolSection$statusModule$overallStatus

    # Phase arrives in the same response - designModule sits beside the status
    # and description modules above - so this costs no extra request. It is a
    # list column: a trial can be registered as PHASE1/PHASE2, and observational
    # studies legitimately carry no phase at all.
    phases_list <- studies_chunk$protocolSection$designModule$phases
    if (is.null(phases_list)) phases_list <- vector("list", nrow(studies_chunk))
    # What each trial tests and in which conditions (same response, no extra request)
    interventions_list <- studies_chunk$protocolSection$armsInterventionsModule$interventions
    if (is.null(interventions_list)) interventions_list <- vector("list", nrow(studies_chunk))
    conditions_list <- studies_chunk$protocolSection$conditionsModule$conditions
    if (is.null(conditions_list)) conditions_list <- vector("list", nrow(studies_chunk))
    references_list <- studies_chunk$protocolSection$referencesModule$references
    if (is.null(references_list)) references_list <- vector("list", nrow(studies_chunk))
    last_updates <- studies_chunk$protocolSection$statusModule$lastUpdatePostDateStruct$date
    
    # "PHASE2" -> "Phase 2"; "EARLY_PHASE1" -> "Early Phase 1"; a registration
    # of c("PHASE1","PHASE2") -> "Phase 1/Phase 2". CT.gov also uses the literal
    # string "NA" for studies with no phase, which is not the same as missing
    # and would otherwise read as a phase called NA.
    format_ctgov_phase <- function(x) {
      if (is.null(x) || length(x) == 0) return(NA_character_)
      x <- toupper(trimws(as.character(x)))
      x <- x[nzchar(x) & x != "NA"]
      if (!length(x)) return(NA_character_)
      pretty <- vapply(x, function(v) {
        if (identical(v, "EARLY_PHASE1")) "Early Phase 1"
        else if (grepl("^PHASE[0-9]$", v)) paste("Phase", sub("^PHASE", "", v))
        else gsub("_", " ", v)
      }, character(1), USE.NAMES = FALSE)
      paste(unique(pretty), collapse = "/")
    }

    # Process Row-by-Row for this batch
    batch_df <- map_dfr(1:nrow(studies_chunk), function(i) {
      
      # Extract IDs
      id_val <- if (!is.null(nct_ids[i])) as.character(nct_ids[i]) else NA_character_
      url_val <- paste0("https://clinicaltrials.gov/study/", id_val)
      
      # Title
      title_raw <- if (!is.null(official_titles[i])) as.character(official_titles[i]) else "Untitled Study"
      
      # Abstract
      bs <- if (!is.null(brief_summaries[i])) brief_summaries[i] else ""
      dd <- if (!is.null(detailed_descriptions[i])) detailed_descriptions[i] else ""
      abs_text <- trimws(paste(bs, dd, sep = " "))
      if (nchar(abs_text) == 0) abs_text <- NA_character_
      
      # Authors / Sponsor
      # Navigating the nested lists for this specific row
      protocol <- studies_chunk$protocolSection[i, ]
      
      lead_sponsor_name <- NA_character_
      # Deep dive for sponsor
      try({
        lead_sponsor_name <- protocol$sponsorCollaboratorsModule$leadSponsor$name
      }, silent = TRUE)
      
      # Officials
      officials_name <- NA_character_
      try({
        # Check if overallOfficials exists and is a dataframe/list
        offs <- protocol$contactsLocationsModule$overallOfficials[[1]]
        if (!is.null(offs) && "name" %in% names(offs)) {
          officials_name <- paste(offs$name, collapse = "; ")
        }
      }, silent = TRUE)
      
      final_authors <- if (!is.na(officials_name) && nchar(officials_name) > 0) officials_name else lead_sponsor_name
      if (is.null(final_authors)) final_authors <- NA_character_
      
      # Dates & Status
      s_date <- if (!is.null(start_dates[i])) start_dates[i] else NA_character_
      c_date <- if (!is.null(completion_dates[i])) completion_dates[i] else NA_character_
      stat   <- if (!is.null(overall_statuses[i])) overall_statuses[i] else NA_character_
      phase_val <- format_ctgov_phase(
        tryCatch(phases_list[[i]], error = function(e) NULL)  # quiet-ok: field absent on this trial -> NA
      )
      iv_i <- tryCatch(interventions_list[[i]], error = function(e) NULL)  # quiet-ok: field absent on this trial -> NA
      interventions_val <- format_ctgov_interventions(iv_i)
      other_names_val <- format_ctgov_other_names(iv_i)
      references_val <- format_ctgov_references(
        tryCatch(references_list[[i]], error = function(e) NULL))  # quiet-ok: field absent on this trial -> NA
      last_update_val <- if (!is.null(last_updates) && length(last_updates) >= i) as.character(last_updates[i]) else NA_character_
      conditions_val <- format_ctgov_conditions(
        tryCatch(conditions_list[[i]], error = function(e) NULL))  # quiet-ok: field absent on this trial -> NA
      
      # Data stays plain: the start date is the record's date, and status and
      # end date get their own fields. The website builds its
      # "Start: ... | End: ... | Status: ..." label from these (trial_date_label).
      # Build Tibble
      tibble(
        Title = title_raw,
        Abstract = abs_text,
        Authors = as.character(final_authors),
        Affiliations = NA_character_, # Difficult to extract consistently from CT.gov
        PublicationDate = as.character(s_date),
        TrialStart = as.character(s_date),
        TrialEnd = as.character(c_date),
        TrialStatus = as.character(stat),
        URL = url_val,
        NCTId = id_val,
        Phase = phase_val,
        Interventions = interventions_val,
        InterventionOtherNames = other_names_val,
        Conditions = conditions_val,
        LeadSponsor = if (length(lead_sponsor_name) == 1) as.character(lead_sponsor_name) else NA_character_,
        TrialReferences = references_val,
        TrialLastUpdate = last_update_val,
        AdverseEvents = NA_character_, # Keeping simple for speed
        SeriousAdverseEvents = NA_character_,
        Source = "clinicaltrials.gov"
      )
    })
    
    # 6. Append Batch
    all_studies_list[[length(all_studies_list) + 1]] <- batch_df
    total_fetched <- total_fetched + nrow(batch_df)
    
    print(paste("    > CT.gov Batch: Fetched", total_fetched, "records..."))
    
    # 7. Advance Cursor
    next_token <- api_data_parsed$nextPageToken
    
    # If no next token, we are done
    if (is.null(next_token)) {
      break
    }
    
    # Polite sleep
    Sys.sleep(0.2)
  }
  
  # --- FINALIZE ---
  if (length(all_studies_list) > 0) {
    final_df <- bind_rows(all_studies_list)
    print(paste("clinicaltrials.gov: Total retrieved:", nrow(final_df)))
  } else {
    print("clinicaltrials.gov: No studies found.")
    final_df <- data.frame()
  }
  attr(final_df, "total_hits") <- total_hits
  if (incomplete) attr(final_df, "source_failed") <- TRUE
  final_df
}