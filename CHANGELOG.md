# Changelog

Notable changes to The Abstractinator. Format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/); versions follow
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

Development before v2.0.0 was untagged; see the git history for detail.

## [Unreleased]

### Privacy
- `deploy/cf_analytics.sh` no longer exports client IP addresses. Its
  top-clients query saved them to `top_clients.csv` (and the raw JSON), against
  the privacy page's promise not to log IPs; it now groups by network (ASN),
  country, host and browser into `top_networks.csv`. Saved copies were deleted.

### Fixed (silent failures audit)
- `get_fulltext(doi=...)` no longer tells agents a paper is "not open access"
  when Europe PMC simply couldn't be reached: a failed DOI lookup is now an
  error (HTTP 502, status "failed").
- Registry links no longer disappear until the next weekly database swap if
  one read of `registry.sqlite` fails: the failure is logged and not cached.
  A record whose matching errors is counted and logged instead of silently
  showing no programs.
- Scopus abstract lookups log how many replies had no readable abstract
  (the sign of a changed API format) instead of dropping them silently.
- The one-off bioRxiv builder (`write_parquet_bioRxiV.R`) stops on a failed
  page instead of quietly ending that server early.
- `deploy/warm_mesh.R` and `deploy/propose_aliases.R` say FAILED for a query
  that errored instead of "no records".
- The bioRxiv updater no longer prints a "cannot open file" warning when no
  status file exists yet.

### Added (checks)
- Checks that no error handler swallows an error silently
  (`tests/testthat/test-quiet-errors.R`, `tracker/tests/test_quiet_errors.py`).
  Every R `error = function(e) ...` and Python `except` must report the
  failure, pass it on, or carry `# quiet-ok: <reason>`; bare `except:` is
  banned. Prompted by the two-month bioRxiv gap and by Liu et al. 2026
  ("Debt Behind the AI Boom", arXiv:2603.28592), whose commonest finding in
  AI-written code is exactly this pattern. 43 existing handlers were reviewed:
  7 fixed above, 36 marked with why staying quiet is safe.

### Fixed
- bioRxiv update retries: a server error (500, 502, 504), timeout or dropped
  connection now gets up to 6 tries with backoff over 5 minutes per page,
  instead of failing the run at once (httr2 retries only 429 and 503 by
  default). The failure message now says why the page failed. Found by the new
  store health alert on its first morning (2026-12-15).
- One failed page no longer throws away the whole bioRxiv update. It is
  skipped and named, the pages that arrived are stored, and the run leaves
  `resume_from` in `_status.json` so the next run re-fetches that window
  (duplicates are dropped by DOI). Three failures in a row mean the server is
  down for that run. Discord gets a PARTIAL message naming the pages.

### Added
- Health check for the local bioRxiv/medRxiv store. After every run,
  `update_biorxiv_db.R` compares the last complete week with the median of the
  8 weeks before it and writes `biorxiv_local_db/_status.json`; it warns on
  Discord when the week holds under a quarter of the usual preprints or the
  newest is several days old. The uptime probe reads the file
  (`deploy/biorxiv_status.py`) and alerts when it is unhealthy, unreadable or
  over 36 hours old. The October-December 2026 gap, when every run "succeeded"
  while fetching a handful a day, would have been caught in its first week.
- MCP `send_feedback` tool (and local `POST /feedback`): an agent can report a
  wrong result, dead link, wrong tag, missing record or tool error for a human
  to review. Everything in a report is treated as untrusted: invisible and
  bidirectional characters are stripped, fields are length-capped and
  categories come from a list, the reply never echoes the report, and Discord
  receives it as a code block with mentions and link previews off. Reports go
  in the same store as the site's feedback (24-month retention), limited to 6
  a minute, 20 per session and 200 in all per day (`R/feedback.R`).
- Sort results by relevance. Every record in a merged result list gets one
  score, computed the same way whatever database it came from (a light BM25:
  search words in the title count double, rare words more than common ones,
  matching more of the search counts for more, an exact multi-word match gets
  a bonus; `R/relevance.R`). The site has Sort: Relevance (default) / Newest
  beside the source chips. The REST API and the MCP `search_literature` tool
  take `sort="relevance"` (default), `"date"` or `"balanced"` (the old
  round-robin across databases) and return each record's `relevance`.
- bioRxiv/medRxiv searches take their best matches from the newest 250
  instead of simply the newest 50, so older close matches can appear.

### Fixed
- The uptime probe's weekly checks had not run since 2026-11-11. When state
  moved to `/var/lib/abstractinator`, the probe kept looking under the checkout
  (its systemd unit never set `ABSTRACTINATOR_DATA_DIR`) and skipped a
  database it could not find without a word, so a missed trial snapshot would
  never have raised an alert. It now defaults to `/var/lib/abstractinator`
  like everything else, the unit sets the variable, and a missing or
  unreadable database is a failure rather than a skip.
- `refcheck` read only the first 200 KB of a reply, so a large
  ClinicalTrials.gov record (NCT03116113 is 726 KB) was cut short and reported
  as "not JSON". Replies are now read whole.
- `refcheck --accept` rewrote `aliases.tsv` from the rows it could parse, so a
  malformed line was silently dropped. It now refuses a file with structural
  problems, changes only the status cell of the lines it accepts, and never
  overwrites an earlier backup (backups are stamped to the second, with a
  suffix if one already exists).
- `refcheck` no longer checks the links of rejected aliases, which are kept
  only so they aren't proposed again, so a dead one can't hold up the rest;
  a backwards `--programs` range is an error instead of an empty, passing run.
- The registry validator now catches a program listing the same name twice
  when one row is accepted and the other proposed.
- bioRxiv/medRxiv preprints from 3 October 2026 on were mostly missing from
  search. The nightly update fetched "today" at 4:15am, kept the few preprints
  posted by then, and started the next run from the following day, so the rest
  of each day was never fetched. It now fetches whole days only (up to
  yesterday), re-reads the last three stored days, and treats a failed page as
  a failed run instead of storing a partial window. The missing weeks were
  backfilled, and cached searches were invalidated so the preprints show up.

## [2.2.0] - 2026-11-29

### Changed
- New Classic look, now the default: the same layout, redrawn with thin
  ruled boxes and rounded corners instead of frosted glass, Archivo headings
  over Source Serif 4 text, and no glow except a halo in the companion's
  colour on hovered and selected buttons (selected ones fill with it). It
  covers every page, table, chart and pop-up. The four feature cards show
  line drawings (`app/partials/card-*.svg`) in the Atlasinator's style.
  Settings -> Look now offers Classic (dark), Light and Gotham; Gotham is
  unchanged, and anyone who chose it keeps it. The previous Classic stays at
  `?look=old` for a while. Fonts are served from the site, like Gotham's.
- Clicking "The Abstractinator" title goes back to the home page; clicking
  the Atlasinator title opens the oncolytic virus atlas.

### Privacy
- Visitors' IP addresses are no longer written to the MCP server's access log:
  uvicorn trusted the tunnel's X-Forwarded-For header and logged the real
  address. It now trusts no proxy, so the logged address is the tunnel's.
- The Gotham theme's fonts are served from the site (`deploy/fetch_fonts.py`,
  into `www/fonts/`) instead of Google Fonts, so no page load contacts Google.
  The default theme's Google Fonts import, which never took effect, is removed.
- Search logs and feedback messages are deleted after 24 months
  (`deploy/prune_logs.sh`, daily from cron), as the privacy page now states.
- The privacy page names who runs the site and how to reach him privately (the
  in-app feedback form), and covers the registry pages. Registry pages and
  llms.txt say they are for research and information only, not medical advice.

### Changed
- Navigation and discovery files describe the registry: a generated
  `registry/sitemap.xml` lists every registry page (rebuilt weekly) and
  robots.txt points to it; the main sitemap adds the registry index and the
  changes page; the MCP server card lists all four tools; llms.txt, the README,
  robots.txt and the web manifest mention the registry, the atlas and the
  changes page. The settings menu's "Virus atlas (beta)" is now "Atlasinator
  (beta)", with a link to this week's changes beside it.

### Added
- Every target bacterium in virus.tsv now carries its NCBI Taxonomy id in
  `host_taxon`, resolved from NCBI and checked against the scientific name and
  rank it comes back with, so phage can be grouped by taxon rather than by the
  spelling of a name.

### Changed
- Every atlas layer starts switched on, on every tab and on phones too
  (routes, sponsors and AAV transgenes included), except the oncolytic tab's
  unique payloads, which start off; untick to simplify.

### Changed
- The oncolytic atlas has a "Unique payloads" tickbox (off at first): it adds
  the transgenes only one virus carries, drawn small beside their virus inside
  its family's territory. The AAV atlas has the same for unique transgenes.

### Changed
- The phage atlas groups products by the bacterium they target: each target
  bacterium is a hub with its own territory (a cocktail sits with the first
  bacterium it lists and links to the others), and the table gains a "Target
  bacterium" column. Each atlas tab now chooses what it clusters by: virus
  family for oncolytic viruses, capsid for AAV, target bacterium for phage.

### Added
- `host` and `host_taxon` in `virus.tsv` (SPEC 0.3, database schema 4): the
  organism a product is aimed at, which in practice means the target bacterium
  of a phage. All 33 phage programmes now name theirs -- eight Pseudomonas
  aeruginosa, eight Staphylococcus aureus, four Escherichia coli, four
  multi-species cocktails, two Mycobacterium abscessus, and one each for
  Shigella, Enterococcus and Achromobacter. `host_taxon` is empty for now and
  filled in a second pass. Until this, the bacterium existed only as free text
  inside `virus` and in `notes`, so nothing could group or filter by it. The
  validator requires a host on every phage row and pairs host_taxon ids with
  host names; `/program` returns both.

### Fixed
- The four phage programmes whose bacterium was recorded nowhere now name it,
  each from its own registration or protocol paper: WPP-201 (eight phages
  lytic for P. aeruginosa, S. aureus and E. coli), PGX-0100 (14 phages against
  S. aureus, P. aeruginosa and K. pneumoniae), Pyophage (staphylococci,
  streptococci and enterococci, E. coli, Proteus mirabilis, P. aeruginosa) and
  NTR-101 (cytolysin-positive Enterococcus faecalis).

### Changed
- The virus atlas is laid out by family: each virus family gets its own
  territory, named at its edge, with cancers, transgenes and the rest between
  them. Hubs joined to a single product are no longer drawn (the product's
  panel and the table still list them). Labels keep one size on screen at any
  zoom and are only drawn where they fit, so they never overlap each other or
  a dot. On a phone the map takes the screen's shape, pinch-zoom works, the
  info panel is a bottom sheet, and transgenes start switched off.

### Added
- Japanese approvals for the AAV and HSV programmes that hold one: Luxturna
  (2023-06-26), Zolgensma intravenously (2020-03-19) and intrathecally
  (2026-04-03) and Elevidys (2025-05-13, conditional and time-limited for three
  years). Dates from PMDA's list of approved regenerative medical products, with
  each row citing that product's own English review report where one is
  published.
- Relma-cel's third Chinese indication, relapsed or refractory mantle cell
  lymphoma, approved in August 2024 -- the first cell therapy approved in China
  for that disease. The registry already held its large B-cell lymphoma and
  follicular lymphoma rows.

### Fixed
- The Japanese approval date for Vyjuvek was recorded to the month from a
  patient-organisation post. PMDA's own list gives 2025-07-24, and the review
  report gives the indication, so the row now cites the agency.

### Added
- Japanese approval rows for the five CAR-T products PMDA has authorised:
  Kymriah (2019-03-26), Yescarta (2021-01-22), Breyanzi (2021-03-22), Abecma
  (2022-01-20) and Carvykti (2022-09-26). Dates come from PMDA's list of
  approved regenerative medical products and each row cites that product's own
  English review report, which is where the indication comes from. Tecartus and
  Aucatzyl are not on the Japanese list.

### Fixed
- The reference checker now tries a study's own page at ClinicalTrials.gov
  before calling its citation dead. The API sometimes refuses a record the site
  itself serves, which is what happened to NCT02140554 in the lentiviral batch
  of 2026-11-12: the API check failed while the study page was live. An API
  error, or a reply that is still not JSON after every retry, now falls through
  to the study page, and the citation counts as reached only if that page
  carries the NCT id.

### Added
- Vector and approval rows for the ten CAR-T programmes that were already in the
  registry with none. Each virus row records the vector the product is actually
  made with, taken from the FDA package insert where there is one (Kymriah,
  Yescarta, Tecartus, Breyanzi, Abecma, Carvykti, Aucatzyl) and from the
  published trial report where there is not (Carteyva, Fucaso, anito-cel):
  Yescarta and Tecartus carry a retroviral vector, the other eight a lentiviral
  one.
  With them, 17 approval rows: FDA, EMA and NMPA, including the two Chinese
  products and both of Carteyva's indications. Anitocabtagene autoleucel is not
  approved anywhere yet and gets a vector row only.

### Changed
- A trial now links to a program by an ambiguous name (one another product
  also uses, such as "AdV-tk") when the trial's lead sponsor or a collaborator
  is the program's own sponsor or originator, and the name is among its
  interventions. A development code inside an intervention name counts on the
  same second signal, as it already did when the title named it too. Candel's
  own AdV-tk trials now count for aglatimagene besadenovec; a hospital's
  unrelated ADV-TK product stays a candidate for review.
  Organisations are compared as whole words, and names are never split at
  "and" or "&", so "Roche" doesn't match the University of Rochester.

### Fixed
- The reference checker no longer calls a live study a dead citation when
  ClinicalTrials.gov answers oddly. A reply that is not JSON is retried before
  anything is concluded, and an answer carrying a different NCT id is reported
  as reached under that id, because the API resolves a superseded record to the
  one that survives it. Both cases came from the AAV batch of 2026-11-11, where
  the study pages were live in the very same pass.
- Three more AAV citations that did not resolve: EMA has renamed Durveqtix to
  Beqvez, so fidanacogene elaparvovec's EPAR links now point at
  `.../EPAR/beqvez`; and botaretigene sparoparvovec's facts moved off a J&J
  page that has gone and a Retina Today page that refuses robots, onto two
  reviews that say the same and do answer.
- The reference checker now waits out a 429 on EMA's published lists as
  patiently as it does on a citation. The whole run leans on those two files,
  so losing one to a momentary throttle cost four programs their acceptance.
- EMA links are no longer fetched one by one. Its medicine pages answer 429
  to any robot however slowly we knock, so the checker now confirms them
  against the two JSON lists EMA publishes of its medicine pages and EPAR
  documents (refreshed twice a day): two requests for a whole run instead of
  one per citation, and a stronger check than a 200, since the link has to
  appear in EMA's own data. Anything EMA does not list is still fetched
  directly, and if the lists cannot be read the checker falls back to
  fetching. Nothing from the files is stored.
- The reference checker's retry waits are capped at 30 s and announced as they
  happen, and a URL that is still throttled at the end says so rather than
  being reported like a 404. The first version doubled its wait up to 160 s in
  silence, which read as a hang.
- The reference checker treated a throttled host as a dead link: nine EMA
  pages in a row answered 429 and the AAV acceptance run refused them. It now
  spaces requests per host (further apart for hosts that throttle), obeys
  Retry-After, retries a 429 patiently, and fetches each URL once per run
  however many programs cite it.
- Three AAV citations that did not resolve: two FDA review documents were
  cited without the `www.` host and 404'd, and the Itvisma brand name rested
  on a Novartis formulary PDF that is gone. Both FDA documents now use
  `www.fda.gov`, and Itvisma cites the FDA's own product page (STN BL 125856),
  which also dates that approval to 2025-11-24.
- The registry validator now catches a program listing the same name key
  twice while the rows are still `proposed`, instead of only once they are
  accepted. Two phage rows shipped that way ("Stafal"/"STAFAL",
  "Pyophage"/"PYO phage"); the duplicates are dropped, and each name's
  evidence is still cited by the rows that remain.
- Registry pages: papers that a linked trial cites now always have a title,
  journal and year (the weekly fetch looks them up), and lab papers PubMed
  tags "Comparative", "Evaluation" or "Validation Study" are no longer listed
  as clinical.
- The Therapinator summary table errored on every search: a bare
  `validate()` resolved to jsonlite's JSON validator instead of Shiny's. Now
  `shiny::validate`, with a test that no server code uses the bare name.
- The Therapinator was empty, and the Deduplicatinator's merge log and trial
  phases missing, on the website: results are trimmed to a fixed column list
  before display, and the new columns weren't on it. They are now, with a
  test that checks the list.
- Europe PMC records without a DOI or PMID linked to `.../PMC/NA`; they now
  link by the record's own Europe PMC id (found in live testing).
- A paper abbreviating its ad libitum group as "Ad" ("Ad + HF") was tagged
  adenovirus; a bare "Ad" no longer counts in text that says "ad libitum".
- Combination trials were tagged by their chemotherapy backbone (an
  oncolytic virus trial with lymphodepleting chemotherapy came out as
  "Chemotherapy"). Chemotherapy and radiotherapy are now the main therapy only
  when nothing else scores, and "lymphodepleting chemotherapy" doesn't count.
- A database that failed part-way (an error on a later page), or that returned
  an HTTP error instead of raising one (OpenAlex, NSF, ClinicalTrials.gov, the
  bioRxiv index), was treated as a complete answer and cached for 7 days. It is
  now marked partial or failed, shown to the visitor, and not cached.
- OpenAlex open-access and retraction flags were always empty: the fields were
  read but never requested.
- The website and the API shared cache entries even though they tag
  differently (the API may look up new MeSH descriptors). Cache entries are now
  keyed by MeSH mode and by a fingerprint of the alias lists, so an alias edit
  also invalidates stale tags automatically.
- A cached result reported the time of the visit as its retrieval time; it now
  keeps the time the databases were actually queried.
- Tagging false positives found in review: "ad hoc" / "ad libitum" as
  adenovirus, "Washington, DC" and "DC current" as dendritic cells, vector
  parts ("CMV promoter", "SV40 NLS", "RSV-LTR") as viruses, negated mentions
  ("HIV-negative adults"), all-caps titles ("HEARING AIDS" as HIV), and
  "German measles" as measles (now its own Rubella category). These phrases
  are blanked before counting; the short aliases themselves stay, since in
  this field "Ad" and "DC" are overwhelmingly adenovirus and dendritic cells.

- Deduplication gaps found in review: a record without a DOI was compared
  only with other DOI-less records, by exact title, so it never merged with a
  DOI'd copy of the same paper; different NIH projects with the same generic
  title were merged; and titles differing only in hyphens, spacing or markup
  didn't match. Records now group by DOI, grants by funder project id (never
  by title), and DOI-less records by a letters-and-digits title key with a
  compatible year. Covered by new offline tests (`test-dedup.R`).

### Changed
- MCP tools describe every argument in their input schema (Field
  descriptions), instead of only in the docstring, so agent clients see what
  each parameter does when choosing values.
- The Therapinator tab is hidden on the website while it is developed further
  (`SHOW_THERAPINATOR` in `app.R`); its code and tests stay, and the therapy
  tags remain in the API and MCP results.
- The PubTator3 benchmark now leads with tag support and adds 95% confidence
  intervals, a frozen held-out set of searches that name no organism (figures
  only, no examples, so it can't be tuned on), and negative controls reported
  on their own. Disease mentions match as whole words, so "hepatitis C" no
  longer counts as support for a hepatitis B tag.

### Added
- Six ophthalmology AAV programs at phase 1/2 or later (AXP000257-AXP000262):
  surabgene lomparvovec, ixoberogene soroparvovec, 4D-150, botaretigene
  sparoparvovec, laruparetigene zovaparvovec and OCU400. First use of the new
  `suprachoroidal` route.
- Every AAV gene therapy approved anywhere, 9 programs in the registry
  (AXP000248-AXP000256) with 17 approval rows: Glybera, Luxturna, Zolgensma
  (with its intrathecal form Itvisma), Upstaza/Kebilidi, Roctavian, Hemgenix,
  Elevidys, Beqvez/Durveqtix and China's dalnacogene ponparvovec. Capsid,
  transgene and route come from each product's label; the names ship as
  `proposed`.
- 33 phage therapy programs in the registry (AXP000215-AXP000247): every
  bacteriophage product found with a registered trial or published human use,
  from Stafal (the one phage medicine with an EU marketing authorisation)
  and the Georgian Pyophage to engineered products (LBP-EC01, SNIPR001) and
  the mycobacteriophage Muddy. Their names ship as `proposed`.
- `tracker/refcheck.py`: visits every link, NCT number and PMID a set of
  programs cites, and with `--accept` promotes those programs' proposed
  aliases to `accepted` only when nothing cited is missing. A program with a
  dead reference is left alone and named in the summary.
- Registry routes for gene and cell therapy and for local phage dosing:
  `intracochlear`, `intracisternal`, `suprachoroidal`, `intramyocardial`,
  `intracoronary`, `intraarticular` and `intraurethral` (SPEC `virus.route`).
- A "Phage therapy" therapy category in `aliases.R`, for phage treatment
  only: a bare "phage" stays with the Bacteriophage virus category, and
  phage display is not a therapy.
- Oncolytic virus atlas (beta, registry/atlas.html): every oncolytic virus in
  the registry as a graph, joined to its virus family, transgenes, the cancers
  its trials enrol, routes and shared sponsors, with a searchable table below.
  Self-contained (no outside scripts); rebuilt weekly with the registry pages.
- Therapinator (beta): cards for the registered programs a search's results
  name, most-named first, with each one's virus family, stage and how many
  papers, trials, grants and preprints name it.
- Search results that name a registered program get a chip beside the title
  (name and stage, e.g. "T-VEC · approved") linking to its registry page. The
  app recognises names with the weekly linker's own rules, so a chip appears
  only where the registry would count the link as confirmed
  (`R/registry_chips.R`).
- Registry web pages at abstractinator.me/registry/: an index by virus
  family, a page per program (names, virus, approvals, trials, changes,
  papers, grants, how to cite) and a pancreatic cancer view; linked from the
  settings menu.
- Clinical papers (Europe PMC) and NIH grants (RePORTER) that name each
  program, fetched weekly; `/program` and the `program` MCP tool return them.
- 74 viral-vector products added to the registry: gene therapies, cancer
  vaccines and infectious-disease vaccines (approved or phase 3).
- The weekly trial snapshot also searches trial interventions for every name
  in the program registry, so each program's trials are followed even when
  they never say "oncolytic" (ONYX-015's, for example).
- Trial links: a development code inside an intervention name now counts when
  the trial's title names it too, and an INN or brand in a title counts (at
  lower confidence); about 50 of the first 124 links held for review were
  correct and now count. R130 is no longer marked ambiguous.
- Uncertain trial links are exported on demand into your own reports folder
  (`build_registry.py --export-review FILE`) instead of being written next to
  the database on the server.
- Oncolytic virus census: the program registry now lists 120 therapeutic
  viruses given to humans (from the 1950s to 2026, worldwide), each with its
  virus family, strain, replication, engineering, transgenes, route and
  regulatory approvals (`registry/virus.tsv`, `registry/approvals.tsv`,
  spec 0.2), returned by `/program` and the `program` MCP tool.
- `/program` and `/changes` in the API, and `program` and `changes` MCP
  tools: look up a therapy program by any of its names (its IDs, names,
  linked trials with link method and confidence, recent changes), and list
  what changed in tracked trials since a date, by program, therapy category
  or significance.
- The Therapinator is back as a beta, opened from the settings menu's new
  Beta section rather than the main tab bar.
- Trial links and a change feed for the program registry
  (`tracker/build_registry.py`, weekly after each snapshot): each tracked
  trial is linked to the programs it tests, with how the link was made and
  how confident it is; changes between weekly snapshots (status, phase,
  results, enrolment, timelines, sponsor, new trials) are recorded per
  program, and summarised at abstractinator.me/changes.html.
- The uptime probe alerts when the weekly trial snapshot is missing,
  incomplete or more than 8 days old.
- The program registry's first 32 entries: oncolytic viruses (T-VEC,
  teserpaturev, H101, pelareorep, DNX-2401, CG0070, LOAd703, VCN-01,
  TILT-123, RP1, Pexa-Vec, enadenotucirev), CAR-T therapies (the approved
  CD19 and BCMA products plus anito-cel) and KRAS-targeted agents, with 116
  names, NCIt codes, UNIIs and Wikidata items.
- Program registry groundwork (`registry/`, `tracker/`): a specification for
  stable program IDs (`AXP000001`...) and aliases, the empty registry files,
  and a validator that runs in CI. Released under CC BY 4.0.
- Weekly ClinicalTrials.gov snapshots of oncolytic-virus, CAR-T and KRAS
  trials (`tracker/snapshot_trials.py`, Sundays via cron), keeping each
  trial's status, phase, enrolment, dates, interventions and sponsor so that
  changes can be detected later. Stored in one SQLite database where each
  version of a trial is kept once. Contact details are not stored.
- Trials keep their interventions' other names (development codes, brand
  names), lead sponsor, cited PMIDs and last-update date; API/MCP results
  gain `intervention_other_names`, `lead_sponsor` and `trial_references`.
  Other names also count when tagging a trial's therapy.
- `merged_from` in API/MCP results: the copies from other databases folded
  into each record.
- Optional free OpenAlex API key (`OPENALEX_API_KEY` in `.Renviron`), sent as
  a header: 10x the keyless daily allowance, and required for deep-search
  paging. OpenAlex 429s are retried twice briefly before the source is
  reported as failed.
- The Deduplicatinator is now a search report: the search as one flow line
  (matched in the databases -> retrieved -> duplicates merged -> unique
  works), a compact table per database (retrieved, matched, kept, merged,
  status, with trial phases on one line), and a log of merged records. It reads the per-source counts stored with each
  result, so a cached search reports the same numbers. Above the results,
  only a short warning remains, shown when a database didn't respond fully.
- **Therapinator** tab, "what's been tried": for the current results, a table
  of therapy x stage (grant, preprint, paper, trial phase 1 / 2 / 3+) with
  recruiting trials counted, and the trials themselves with their
  interventions, phase, status and conditions, most advanced first. Click a
  therapy to list its trials.
- A therapy-modality tag axis, `primary_modality` (oncolytic virus, CAR-T,
  other adoptive cell therapy, checkpoint inhibitor, cancer vaccine, vaccine,
  bispecific, antibody-drug conjugate, monoclonal antibody, cytokine,
  targeted small molecule, chemotherapy, radiotherapy, gene therapy (with
  viral-vector gene therapy, gene editing and RNA therapeutics split out),
  antiviral, antibiotic, microbiome). A trial's registered interventions
  count like its title.
- Clinical trials now carry `Interventions` and `Conditions` from the
  registry, in the API, MCP tool and exports.
- Provenance in reading-list exports: each item records the search that found
  it, when the databases were queried, and the copies merged into it (CSV
  columns and Markdown lines); the Markdown header gives the app version and
  a fingerprint of the tag vocabulary.
- `MergedFrom` on every deduplicated record: the source and id of each copy
  folded into it, so merges can be audited.
- Per-source coverage: how many records each database contributed out of how
  many it matched ("Europe PMC 50 of 12,431"), shown above the results and
  returned by the API (`sources`, `retrieved_at`). The Plotinator says its
  counts are within the retrieved records, not the whole literature.
- A caption under the title saying what the app is: "A search tool for
  biomedical literature".
- A **Look** choice in Settings -> Appearance: **Classic** (the default, as
  before: the mascot sets the colours) or **Gotham** (the season sets the
  colours and the mascot rides the moon), with a season picker (Auto by date,
  Everyday, Halloween, Thanksgiving, Christmas). Remembered in the visitor's
  browser.
- A "Welcome to Gotham" look for the home page, after the 1996 Batman
  Forever site: a glowing stencil title over a city reflected in water, a moon
  carrying the mascot's silhouette, and a neon skyline line over the feature
  cards. It changes with the calendar: Halloween (Oct 1 - Nov 1) adds
  jack-o'-lanterns and bats; Thanksgiving (Nov 2 - 30) turns amber with a
  harvest moon, hay, a rooftop turkey and falling leaves; Christmas (Dec 1 -
  Jan 1) adds snow, rooftop lights, a tree under the moon and a sleigh. The
  rest of the year shows the plain city. Preview any season with
  `?season=none|halloween|thanksgiving|christmas`. Lives in `www/gotham.css`,
  `www/gotham.js` and `app/partials/`; deleting the two `gotham` lines in
  `app/ui.R` switches it off.

## [2.1.0] - 2026-11-07

A day of review-driven fixes: tag matching, record format, concurrency, a
published PubTator3 benchmark, and a phone layout.

### Fixed
- NIH dates arrived as `2024-06-01T00:00:00`; dates are now plain ISO (#7).
- OpenAlex records never carried `pmid`, `pmcid` or `is_open_access`, and
  linked to their OpenAlex page rather than the paper. All three are filled
  and the link prefers the DOI (#25). Cache schema 11.
- Deduplication's source priority misspelled the trials source and left out
  OpenAlex, NIH and NSF. A published record now wins over its preprint.
- The help menu's citation said 2025, version 1.4.0 and an old URL; the
  footer said v2.0. Both now read one version setting (#12).
- The site on phones (#17): the search box is full width with the Search
  button below it, the "search complete" narwhals are phone-sized and flank the
  button instead of covering the page, the tabs are one swipeable row, the
  table toolbar sits under the tabs, results show as cards (title, authors,
  date, a six-line abstract), and the Plotinator's legend moves under the plot.
- Tags missed when a title carried markup ("CD8<sup>+</sup> T cells") or named
  the disease rather than the organism ("influenza", "tuberculosis",
  "COVID-19", "Lyme disease"). Markup is ignored when matching, and common
  disease names now tag their organism.
- `is_bioinformatics` matched generic words anywhere ("database",
  "annotation", "simulation"), flagging clinical studies. It now needs a
  specific computational phrase, matched as whole words.
- A MeSH lookup that failed on a network error was cached as "not an
  organism" for good. Failures are no longer cached, and are retried nightly.
- The website no longer waits on NLM: it reads MeSH from the local cache, and
  new descriptors are looked up by a nightly job (`deploy/warm_mesh.R --pending`).
- MeSH subjects replaced a correct regex tag with a vaguer or non-organism
  descriptor (Measles Virus became "Oncolytic Viruses", SARS-CoV-2 became
  "Betacoronavirus"). MeSH now replaces a tag only with one of our categories;
  an unlisted organism fills in only when the regex found nothing, and broad
  groupings ("Viruses", "Bacteria", "Oncolytic Viruses") are never used.
  "Herpes simplex virus type 2" is tagged HSV-2. Found by the PubTator3
  benchmark. Cached results are refreshed (cache schema 8).
- Tags for "CD8+ T cell" and "CD4+ T cell" never matched: the `+` in each
  alias was read as a regex operator. Aliases are now literal text.
- Short acronyms matched in any case, so Alzheimer's disease ("AD") was tagged
  as adenovirus ("Ad"). Acronyms with a capital letter now match only in that
  case, and ones common in other fields (RV, MV, LV, CV, VV, AV) are removed.
- A specific category now beats the general one it contains: "CD8+ T cells"
  no longer also counts toward "T cell", and herpes zoster is no longer
  tagged as herpes simplex.
- Europe PMC outages are reported in `unavailable_sources` and are not
  cached, instead of looking like zero results.
- Preprint search matched words inside other words ("NK" in "unknown"), which
  let unrelated preprints through. Terms must now start a word, and preprints
  are returned newest first instead of in storage order.
- Full text retries once more on transient Europe PMC errors (500, 502, 504),
  not only 429 and 503.

### Added
- `CITATION.cff`, for GitHub's "Cite this repository" button.
- `is_retracted` on search results, from Europe PMC publication types,
  OpenAlex, or a "Retracted:"/"Withdrawn" title. Cache schema 9.
- `pmid` on search results (PubMed ID, from Europe PMC), kept through
  deduplication. Cached results are refreshed (cache schema 7).
- `deploy/benchmark_pubtator.py`: compares the virus and bacterium tags with
  PubTator3's species annotations and writes `benchmark/pubtator.md`.
- Markdown export of the reading list, for notes apps, GitHub and AI chats:
  title, authors, date, source, DOI link, tags and the full abstract.
- Virus tags for the major human pathogens and immunology model viruses (HBV,
  HCV, CMV, EBV, VZV, KSHV, RSV, hMPV, HPV, MERS-CoV, SIV, LCMV, dengue, Zika,
  yellow fever, chikungunya, Ebola, mpox, enteroviruses) and immune cell tags
  for microglia, gamma delta T, NKT, MAIT, Tfh, Th17, pDC and MDSC. Cached
  results are refreshed (cache schema 5).

### Changed
- Settings button and menu restyled to match the app: a round frosted-glass
  button, and a menu with the search card's glass, pill tabs, a list of
  connected sources (now including NIH and NSF), and a teal Save pill.
- The loading screen's glow is denser, and sized to the smaller narwhal on
  phones, so the line art reads clearly.
- **API record format.** Clinical-trial titles are plain text (they were a
  Markdown link), `publication_date` is the trial's start date (it was a
  "Start: … | End: … | Status: …" label), and trials carry `trial_status`,
  `trial_start`, `trial_end` and `phase`. Every record now has every key, with
  `null` for missing values, and an empty result carries the paging fields.
  The website shows trials as before. Cache schema 10.
- `app.R` (2,600 lines) is split into `app/ui.R`, `app/dt_options.R` and
  seven `app/server/*.R` parts, moved verbatim. Unused code was removed. A
  test now checks that the server starts.
- The REST API runs as three processes, and the MCP server sends each request
  to the least busy one, so one slow search no longer blocks the others.
  Cache writes are atomic, since the processes share the cache.
- Spaces and hyphens in aliases are interchangeable ("T cell" = "T-cell").
- Records are normalised across sources: DOIs are bare (`10.…`, not
  `https://doi.org/10.…`), HTML entities in titles and abstracts are decoded,
  and authors are always separated by `; `. Cached results are refreshed
  (cache schema 6).
- API errors no longer include internal details; they are logged instead.
- Retired code moved to `archive/`; line endings normalised to LF.

## [2.0.0] - 2026-10-21

First tagged release. Searches Europe PMC, OpenAlex, ClinicalTrials.gov,
bioRxiv/medRxiv, NIH RePORTER and NSF Awards in parallel, deduplicates across
them, and tags each record by immune cell type, virus and bacterium. Available
as a Shiny web app and as a remote MCP server with two tools
(`search_literature`, `get_fulltext`).

### Added
- `sources=` on search, restricting results to groups (`papers`, `grants`,
  `preprints`, `trials`) or named sources. Filters the result set rather than
  the dispatch, so one cache entry per query serves every combination.
- `offset=` paging, with `available` and `has_more` in the response.
  `total_found` is the whole deduplicated pool; `available` is what is
  pageable after a `sources=` filter.
- Organism tagging from MeSH. Europe PMC returns descriptors assigned by human
  indexers with a major-topic flag; these are now captured and classified by
  MeSH tree position (B03 bacteria, B04 virus, A11+A15 immune cell) rather
  than by a hand-maintained alias list. Lookups are cached on disk and bounded
  per search. `deploy/warm_mesh.R` pre-populates the cache;
  `deploy/propose_aliases.R` reports coverage gaps ranked by occurrence.
- Six virus and two immune cell categories, chosen by frequency in the corpus:
  Norovirus, SARS-CoV-2, Rotavirus, Bacteriophage, Influenza, Sapovirus,
  Tumor-infiltrating lymphocyte, PBMC.
- `get_fulltext` for open-access articles, with its own rate limit and cache.
- Cache keys carry a schema version, so a change to the result shape
  invalidates stale entries instead of serving records missing new fields.
- Invisible and bidirectional control characters are stripped from
  agent-facing text, and tool descriptions and `llms.txt` state that records
  are untrusted third-party data rather than instructions.

### Changed
- NSF Awards: query terms are now joined with `AND`. research.gov's keyword
  parameter defaults to OR and sorts by date, so a multi-word query returned
  the newest awards matching any single word.
- Organism tagging scores by occurrence count rather than presence. A term
  mentioned once in an abstract no longer outranks the record's actual
  subject, and must appear in the title or at least twice in the abstract to
  be called primary. Terms below that still appear in `*_hits_combined`.
- ClinicalTrials.gov records carry a trial phase, summarised in the
  Deduplicatinator.

### Fixed
- `/fulltext` returned "could not find function strip_invisible": the function
  was defined inside the plumber file while its caller lived in the global
  environment.
- Deduplication dropped trailing punctuation from titles only when followed by
  a space, so near-duplicate titles were not matched. Abstracts, PMCIDs and
  open-access flags are now cross-filled between duplicate records before a
  winner is chosen.
- Hidden result-table columns and the default sort were silently discarded by
  `modifyList`, which recurses into unnamed lists.
