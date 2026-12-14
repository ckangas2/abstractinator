# Tool reference

Read this when you need an exact parameter. The workflow and judgement are in
SKILL.md.

## search_literature

    search_literature(query, max_results=25, abstract_chars=1500, deep=false,
                      offset=0, sources="", sort="relevance")

| parameter | meaning |
|---|---|
| `query` | Concept terms. Not boolean syntax. |
| `max_results` | 1-100. The N best matches (or an even split with `sort="balanced"`). |
| `abstract_chars` | Truncate abstracts; `0` omits them. |
| `deep` | Fetch up to 250 records per database instead of 50. 20-60s. |
| `offset` | Skip this many records, to page. Ordering is deterministic. |
| `sources` | Comma-separated: `papers` (Europe PMC + OpenAlex), `grants` (NIH + NSF), `preprints`, `trials`, or exact source names. |
| `sort` | `relevance` (default; one score for every database), `date` (newest first) or `balanced` (round-robin across databases). |

Response fields: `total_found` (whole deduplicated pool), `available` (what is
pageable after a `sources` filter), `returned`, `offset`, `has_more`,
`sort`, `source_counts`, `results`.

Page against `available` or `has_more`. `total_found` does not shrink under a
`sources` filter, so paging against it overruns.

Each record: `title`, `abstract`, `authors`, `publication_date`, `doi`, `url`,
`source`, `relevance`, `primary_cell`, `primary_virus`, `primary_bacteria`, `primary_modality`,
`is_bioinformatics`, and for open-access Europe PMC articles, `pmcid` and
`is_open_access`. Records without an abstract are kept and listed last.

## get_fulltext

    get_fulltext(pmcid, doi, max_chars=20000)

Open-access articles from Europe PMC only. Prefer `pmcid` from a search
result; `doi` costs one extra lookup.

- `max_chars`: minimum 500, maximum 100000. A truncated response ends with a
  `[truncated]` marker, so `chars` can exceed `max_chars` by 13.
- The whole article is cached server-side, so reading more later costs
  nothing. Start small.
- `status: "not_open_access"` means follow the DOI by hand.

## program

    program(query)

One therapy program from the program registry. `query` is an AXP ID
(`AXP000001`) or any name or code; case, spaces and hyphens do not matter.
AXP IDs are stable; a merged ID resolves to its survivor (`merged_from`).

Returns `program` (`preferred_name`, `status`, `modality`, `platform`,
`targets`, `originator`, `sponsor`, `ncit`, `wikidata`, `unii`), `virus`
(for virus-based programs: `role`, `virus_family`, `virus`, `strain`,
`replication`, `modifications`, `transgenes`, `route`; else null),
`approvals`, `aliases`, `trials`, `papers`, `grants` and `recent_changes`. Each trial has `link_method`
(`intervention_name`, `intervention_text`, `title`), `link_confidence` and
`link_status`: `auto` links are counted, `candidate` links are unreviewed.
`papers` (clinical papers: `pmid`, `title`, `journal`, `year`, `kind`, `link_method`
`trial_reference`/`title`/`abstract`, `nct_id`; auto first, then newest, max 200) and
`grants` (NIH: `core_project_num`, `title`, `org`, `pi`, `first_fy`, `last_fy`, `url`,
`link_method` `title`/`abstract`/`terms`; newest first, max 100) carry the same
`link_confidence` and `link_status`; details not yet fetched are null.
An ambiguous name returns `program: null` and `candidates`.

## changes

    changes(since="", program="", modality="", significance="info", limit=100)

Change events from weekly ClinicalTrials.gov snapshots of the registry's
trials, newest first.

| parameter | meaning |
|---|---|
| `since` | `YYYY-MM-DD`; default 30 days ago. |
| `program` | AXP ID or name. |
| `modality` | A therapy category, e.g. `Oncolytic virus`. |
| `significance` | `major` only, `minor` (major and minor), or `info` (all). |
| `limit` | 1-500. |

Each event: `event_id`, `snapshot_date`, `previous_date`, `nct_id`,
`brief_title`, `type`, `significance`, `field`, `before`, `after`, `programs`.

## send_feedback

    send_feedback(category, message, tool="", record="")

Report a problem for the maintainer to review. Writes; nothing changes
automatically.

| parameter | meaning |
|---|---|
| `category` | `wrong_result`, `missing_result`, `dead_link`, `wrong_tag`, `tool_error`, `suggestion` or `other`. |
| `message` | Up to 2000 characters: what you called, expected and got. No personal details. |
| `tool` | Optional: `search_literature`, `get_fulltext`, `program` or `changes`. |
| `record` | Optional: one DOI, PMID, NCT number, AXP ID or URL, no spaces. |

Returns `status: "stored"`, or an `error` naming the field to fix or the
limit reached (20 reports per session per day).

## Limits

Shared across every user of the service: about 20 searches per minute, and a
separate bucket for full text. A 429 means wait about a minute -- retrying in
a loop only takes capacity from everyone else. A fresh search takes 5-10
seconds; a repeat within 7 days is instant.

## Coverage

Europe PMC (including PubMed), OpenAlex, ClinicalTrials.gov, bioRxiv and
medRxiv (about 590,000 preprints, refreshed daily), NIH RePORTER, NSF Awards.
Free, no account, MIT licensed: https://github.com/ckangas2/abstractinator
