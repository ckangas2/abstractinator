# relevance.R -- one relevance score for a merged result list.
#
# Each database ranks its own results, but those scores can't be compared
# across databases, and trials, grants and the local bioRxiv store give none.
# So after merging, every record is scored against the search the same way:
# a light BM25 over title and abstract.
#
#   - each search word (or "quoted phrase") found in the title counts double,
#     in the abstract once, with diminishing returns for repeats;
#   - rare words count for more than words most results contain (IDF);
#   - a record that matches more of the words scores higher;
#   - an unquoted multi-word search that appears as written gets a bonus.
#
# Words match at the start of a word, as in the bioRxiv search: "virus" matches
# "viruses" but not "antivirus" ... and "NK" matches "NKG2D" but not "unknown".
# Used by the site (Sort: Relevance) and by the REST API / MCP (sort=relevance).

RELEVANCE_STOPWORDS <- c("a", "an", "and", "as", "at", "by", "for", "from", "in",
                         "into", "of", "on", "or", "not", "the", "to", "vs", "with")

# Split a search into the terms that are scored, keeping "quoted phrases"
# together: '"oncolytic virus" melanoma' -> "oncolytic virus", "melanoma".
relevance_terms <- function(search_term) {
  if (is.null(search_term)) return(character(0))
  search_term <- as.character(search_term)
  if (length(search_term) != 1 || is.na(search_term)) return(character(0))
  phrases <- regmatches(search_term, gregexpr('"[^"]+"', search_term))[[1]]
  rest <- search_term
  for (ph in phrases) rest <- sub(ph, " ", rest, fixed = TRUE)
  phrases <- trimws(gsub('"', "", phrases))
  words <- strsplit(trimws(rest), "[[:space:]]+")[[1]]
  words <- gsub("^[][(){}\"',;:.]+|[][(){}\"',;:.]+$", "", words)
  words <- words[nzchar(words) & !tolower(words) %in% RELEVANCE_STOPWORDS]
  terms <- unique(tolower(c(phrases, words)))
  head(terms[nzchar(terms)], 12)
}

.relevance_pattern <- function(term) {
  esc <- gsub("([][{}()+*^$|\\\\?.])", "\\\\\\1", term)
  esc <- gsub("[[:space:]]+", "[[:space:]-]+", esc)   # "car t" matches "CAR-T"
  paste0("(^|[^[:alnum:]])", esc)
}

.relevance_count <- function(pattern, text) {
  m <- gregexpr(pattern, text, ignore.case = TRUE, perl = TRUE)
  vapply(m, function(x) sum(x > 0), integer(1))
}

.relevance_clean <- function(x) {
  x <- as.character(x)
  x[is.na(x) | x %in% c("NA", "NULL")] <- ""
  x <- gsub("<[^>]+>", " ", x)          # abstracts can carry <i>, <sup> ...
  tolower(x)
}

# Score each record. title and abstract are parallel vectors; returns a
# numeric vector, 0 where nothing matches. Scores compare within one result
# list only.
relevance_score <- function(title, abstract, search_term, k1 = 1.2, b = 0.75) {
  n <- length(title)
  if (n == 0) return(numeric(0))
  terms <- relevance_terms(search_term)
  if (!length(terms)) return(numeric(n))
  ti <- .relevance_clean(title)
  ab <- .relevance_clean(abstract)
  ab_len <- pmax(lengths(strsplit(ab, "[[:space:]]+")), 1L)
  avg_len <- mean(ab_len)

  score <- numeric(n)
  matched <- integer(n)
  idfs <- numeric(length(terms))
  for (j in seq_along(terms)) {
    pat <- .relevance_pattern(terms[j])
    tf_t <- .relevance_count(pat, ti)
    tf_a <- .relevance_count(pat, ab)
    has <- (tf_t + tf_a) > 0
    df_j <- sum(has)
    idf <- log(1 + (n - df_j + 0.5) / (df_j + 0.5))
    idfs[j] <- idf
    sat_t <- tf_t * (k1 + 1) / (tf_t + k1)
    sat_a <- tf_a * (k1 + 1) / (tf_a + k1 * (1 - b + b * ab_len / avg_len))
    score <- score + idf * (2 * sat_t + sat_a)
    matched <- matched + has
  }
  # Matching more of the search counts for more than repeating one word.
  score <- score * (matched / length(terms))

  # An unquoted multi-word search found as written, e.g. oncolytic virus.
  whole <- trimws(gsub('"', "", as.character(search_term)))
  if (length(strsplit(whole, "[[:space:]]+")[[1]]) > 1 && !tolower(whole) %in% terms) {
    pat <- .relevance_pattern(tolower(whole))
    bonus <- mean(idfs)
    score <- score + bonus * (1.5 * (.relevance_count(pat, ti) > 0) +
                              0.75 * (.relevance_count(pat, ab) > 0))
  }
  round(score, 4)
}

# Row order for a result list: "relevance" (highest score, then newest) or
# "date" (records with an abstract first, then newest) -- the order the site
# used before relevance sorting existed. dates: Date or parseable text.
relevance_order <- function(score, dates, has_abstract = rep(TRUE, length(score)),
                            sort = c("relevance", "date")) {
  sort <- match.arg(sort)
  d <- if (inherits(dates, "Date")) as.numeric(dates) else
    as.numeric(as.Date(lubridate::parse_date_time(
      trimws(sub("^Start: *([^|]+).*$", "\\1", as.character(dates))),
      orders = c("Ymd", "mdY", "Ym", "Y"), quiet = TRUE)))
  d[is.na(d)] <- -Inf
  if (sort == "relevance") {
    s <- score; s[is.na(s)] <- 0
    order(-s, -d, method = "radix")
  } else {
    order(-as.integer(as.logical(has_abstract) %in% TRUE), -d, method = "radix")
  }
}
