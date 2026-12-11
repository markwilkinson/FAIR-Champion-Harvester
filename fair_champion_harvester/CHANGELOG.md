# Changelog

## [Unreleased]

## [0.1.20] - 2026-12-11

### Fixed

- **The two remaining external steps without a time limit could wedge a test server.** Kellogg's Distiller (`rdf serialize --input-format rdfa`, `distiller.rb`) ran with no limit at all, and the Apache Tika call (`curl`, `tika.rb`) only had `--connect-timeout`, so a pathological page or a stalled Tika service held the calling Puma thread, and leaked a child process, forever. tests.ostrails.eu has 6 request slots (2 workers × 3 threads) and Puma's `worker_timeout` does not free a single stuck thread, so a few of these froze the whole server until its container was restarted (as on 2026-12-11) — the same failure mode as the 2026-08 extruct outage fixed in 0.1.16, which left these two steps unbounded.
  - The Distiller now runs under the `timeout` coreutil (`-k 5`, default 30 s, `DISTILLER_TIMEOUT_SECONDS`), as argv rather than a shell string (as extruct has done since 0.1.16), with its temp file always removed; a timeout adds a `WARN` comment and the step is skipped.
  - The Tika `curl` call now has `--max-time` (default 60 s, `TIKA_TIMEOUT_SECONDS`); a timeout adds a `WARN` comment and the step is skipped.
  - New `spec/subprocess_timeouts_spec.rb`, including two real-process checks (a Distiller that sleeps; a Tika endpoint that accepts but never answers). Against 0.1.19 the first blocked for its full 30 s sleep and the second hung until killed.

Diagnosed and requested by the project lead (after restarting the wedged tests.ostrails.eu container).

## [0.1.19] - 2026-09-30

### Fixed

- 0.1.18 was built without `lib/link_hints.rb` and `lib/python/sitecustomize.py`: the gemspec packages `git ls-files` and those new files were still untracked, so every resolution raised `NameError: uninitialized constant FAIRChampionHarvester::LinkHints` in `URL.resolve_url`. Files are now tracked, and `spec/packaging_spec.rb` fails if anything under `lib/` is missing from the gem's file list. **Do not use 0.1.18.**

## [0.1.18] - 2026-09-30

### Added

- OAI-PMH harvesting (`lib/oai-pmh.rb`, replacing a commented-out prototype), run from `Core.resolveit` after whichever DOI/Handle/URI resolver matched. The endpoint is found by, in order: (1) **FAIRiCat** (https://signposting.org/FAIRiCat/) — a `Link: <...>; rel="api-catalog"` header or `/.well-known/api-catalog`, read as an `application/linkset+json` document in which the OAI-PMH endpoint is the `anchor` of an entry whose `service-doc`/`service-meta`/`service-desc` links point at the OAI protocol spec or a `?verb=Identify` URL; (2) **heuristics** over links already seen on the resource (HTTP `Link` headers and HTML `<link>` elements) — any href with an OAI-PMH `verb=` query, or a conventional path such as `/oai`, `/oai2d`, `/oai-pmh`. Every candidate is verified with an `Identify` request before it is believed. The record is then fetched with `GetRecord` (identifier taken from a `verb=GetRecord` link if present, otherwise derived from the server's `oai-identifier` scheme plus the landing-URL tail / DOI), as `oai_dc` (mapped to RDF with the GUID's final URL as subject) plus one richer format if offered (`oai_datacite`, `datacite4`, `datacite`, `oai_rdf`, `rdf`). Absence of an OAI-PMH server is normal and logs INFO, never WARN.
- `LinkHints` (`lib/link_hints.rb`) and `MetadataObject#link_hints`: every typed link (any `rel`) from `Link` headers and HTML `<link>` elements is now recorded by `URL.resolve_url`, for service discovery.
- All outbound HTTP now identifies itself with `User-Agent: fair-champion-tests-harvester` (override with `HARVESTER_USER_AGENT`), so repository operators can recognise and whitelist the harvester instead of seeing `http.rb/x.y.z`. It is deliberately unversioned, and is applied outside the `headers` argument of `Core.fetch` so it does not change cache keys. The `extruct` CLI re-fetches pages with python-requests and has no UA option, so a `sitecustomize.py` shim (`lib/python/`, enabled via `PYTHONPATH`/`EXTRUCT_USER_AGENT` for that subprocess only) replaces its default UA.

### Fixed

- `MetadataObject#merge_rdf` did `graph << triples`, but RDF.rb treats an Array as a single `[s, p, o]` triple, so a list of statements was silently collapsed or rejected with `ArgumentError` (this affected the RDF-cache-hit path in `parse_rdf`). It now adds each statement individually.

## [0.1.17] - 2026-08-11

### Fixed

- `Cache.checkCache` and `Cache.checkRDFCache` (`lib/cache.rb`) never expired anything — once a `/tmp/<md5>_*` entry was written, `harvester.rb#fetch` returned it forever, since `/tmp` inside the `communitytests` container is not a persistent volume and the only ways to clear a stale entry were a full container restart or manually deleting files over SSH. Added a `cached_at` timestamp file per entry (and per RDF graph cache entry) plus a TTL check on read, configurable via `CACHE_TTL` (default 300s / 5 minutes — short by design, since harvested DCAT/TTL records under test change frequently and testers need to see edits reflected quickly, unlike FDP-Index-Proxy's 24h `FDP_CACHE_TTL`). Also added `Cache.purge(uri, headers)` to force-evict a specific entry without waiting for TTL expiry.

## [0.1.16] - 2026-08-05

### Fixed

- `HARVESTER_VERSION` (`lib/harvester.rb`, embedded in every test's `testversion` output so users can track which harvester build produced a result) was left at `Hvst-0.1.14` when 0.1.15 shipped. Updated to `Hvst-0.1.16` and kept in lockstep with `FairChampionHarvester::VERSION` going forward.

## [0.1.15] - 2026-08-05

### Fixed

- `Extruct.do_extruct` had no timeout on the external `extruct` subprocess (`Open3.capture3`). The content-type and magic-byte checks catch most binary responses, but not all (unreliable/missing headers, formats outside `BINARY_MAGIC_BYTES`, or just very large/slow-to-parse HTML) — a single such request blocked the calling thread indefinitely and leaked an orphaned Python process, since Puma's `worker_timeout` only restarts a worker whose *every* thread has stopped responding, not one with a single permanently-stuck thread among several. Diagnosed on `tests.ostrails.eu` after multiple hours-long outages: load average 40-50, several `python3 extruct <uri>` processes pegged at high CPU for many minutes, and 68 zombie processes. Fixed by prepending the `timeout` coreutil (`-k 5`: escalate to `SIGKILL` 5s after the initial `SIGTERM` if ignored) to the invocation, configurable via `EXTRUCT_TIMEOUT_SECONDS` (default 30s).
- Same change also closes a latent command-injection hole: the subprocess was previously invoked as a single shell-interpolated string (`"#{ExtructCommand} #{uri}"`), so a crafted `uri` could inject shell metacharacters. It's now passed as separate `argv` elements (`Open3.capture3("timeout", ..., *command_parts, uri)`), which never goes through a shell.

## [0.1.14] - 2026-06-30

### Fixed

- Critical cache collision bug in `Cache.checkRDFCache`: the lookup was comparing only `File.size == body.bytesize` (byte count) against every `*_graphbody` file in `/tmp`, while `writeRDFCache` had always written files keyed by `MD5(body)`. As `/tmp` accumulated files over days of running, any two metadata bodies with identical byte counts would collide — the wrong RDF graph would be returned for a request. Symptom: a completely unrelated dataset's metadata (e.g. "Tata Motors NSE OHLCV Dataset") returned for a different resource (e.g. Glasgow University ORDA record). Problem disappeared on restart (clears `/tmp`) but returned after ~1 week. Fixed by rewriting `checkRDFCache` to look up directly by `MD5(body)` — O(1), no glob scan, and consistent with the write path. Also eliminates the parallel-access race window where a thread could match a partially-written file from another thread.

## [0.1.13] - 2026-06-30

### Fixed

- JSON-LD documents with a remote `@context` (e.g. `"@context": "http://schema.org"`) were not having their context resolved, so properties like `license` that carry `"@type": "@id"` in the schema.org context were being parsed as string literals instead of IRI resources. This caused FAIR license assessment tests to warn "Found the Schema license predicate, but it does not have a Resource as its value." Fixed by routing JSON-LD through `JSON::LD::API.expand` (processing mode 1.1) before conversion to RDF, which applies `@type: @id` coercions. `json/ld/preloaded` (already required) supplies schema.org and other common contexts without network overhead.
- Array-wrapped JSON-LD (a top-level JSON array, as returned by extruct and some APIs) no longer raises `TypeError: no implicit conversion of String into Integer` during the context debug log.
- Added graceful fallback: if JSON-LD context expansion raises `JSON::LD::JsonLdError`, the document is re-parsed without expansion and a warning is recorded rather than failing silently.

### Added

- RSpec unit tests for `parse_rdf` JSON-LD path: license IRI coercion, successful expansion comment, array-wrapped document handling.

## [0.1.12] - 2026-05-27

### Fixed

- 0.1.11 regression: `FAIRChampionHarvester::Uri` was missing from the gem because `uri_resolver.rb` was not tracked by git and the gemspec uses `git ls-files` to determine packaged files; merged the class back into `lib/uri.rb` so a single tracked file handles both stdlib forwarding and the class definition

## [0.1.11] - 2026-05-26

### Fixed

- `lib/uri.rb` was shadowing Ruby's stdlib `require "uri"` because `lib/` is on the load path; moved `FAIRChampionHarvester::Uri` class to `lib/uri_resolver.rb` and turned `lib/uri.rb` into a stdlib-forwarding shim — this was the root cause of all HTTP fetch failures (`uninitialized constant URI`)
- `parse_link_http_headers`: handle multiple separate `Link:` headers (Array input) in addition to comma-separated single-string headers, using `Array(links).flat_map { |l| l.split(",") }`
- `parse_link_http_headers`: `rel` regex `\w+` → `[\w-]+` so hyphenated rel types like `cite-as` are captured correctly rather than silently truncated
- `parse_link_http_headers`: added `next unless url` guard against nil URLs; tightened URL regex to non-greedy `<([^>]*)>`
- `parse_link_http_headers`: added `describedby` to the allowlist alongside `meta` and `alternate`
- `parse_link_body_headers`: `link_nodes << NodeSet` → `link_nodes + NodeSet` (NodeSet concatenation); the old `<<` raised `ArgumentError: node must be a Nokogiri::XML::Node`
- `simplefetch`: corrected copy-paste bug where `guid` was referenced instead of `url` parameter
- `Core.fetch`: backtrace now always logged on `StandardError` (removed `if ENV["DEBUG"]` guard)

### Added

- RSpec test suite with 14 unit tests for `parse_link_http_headers` and 6 live integration tests against `https://fairsharing.org/1547`; live tests clear stale `/tmp/*_error` cache files before each run

## [0.1.10] - 2026-05-26

- variable url was not defined, but caught by begin block so no complaints

## [0.1.0] - 2026-03-27

- Initial release
