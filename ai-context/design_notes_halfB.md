# Half B — design notes (non-obvious 4D-side choices)

Decisions and 4D-version quirks discovered while building and verifying Half B
against `tool4d` (4D 20 R10 engine at first, 21 R4 since December 2026). The
headless suite (`MCP_RunHeadlessTests`) has 84 assertions. Notes that need the
web server were checked on full 4D, and say so.

## Architecture

- **`dispatch()` is a thin HTTP adapter; `handle($token; $body)` holds all logic.**
  `dispatch` pulls the Bearer token and parses the JSON body off the
  `4D.IncomingMessage`, then calls `handle`, which returns `{status, env}` and is
  pure (token + body in → descriptor out). This makes the entire gate chain
  unit-testable **without HTTP** — a `4D.IncomingMessage` can't be fabricated in
  code, but `handle` can be called directly. The curl script covers the real
  wire path; the headless suite covers routing/gating/ORDA through `handle`.

- **Result-descriptor convention.** `MCP_DataAccess` / `MCP_Schema` functions
  return `{data, meta?}` on success or `{error:{code,message}}` on failure — never
  raise across the boundary. `MCP_Handler` maps the error `code` to its HTTP
  status via the fixed taxonomy (§4). Any un-trapped 4D error inside gate 6 is
  caught and returned as `INTERNAL` with the 4D message (never a stack).

- **The config decides access; the token doesn't** (settled 2026-12-30).
  `4D-mcp-config.pref` sets the tables, verbs and methods. A token can only
  narrow that. Half A therefore defaults to the wildcard `SECRET_STAR` instead
  of requiring `FOURD_MCP_TOKEN`. Requiring it added a setup step and a way to
  fail: a project `.mcp.json` passing an unset variable got `AUTH_DENIED` from a
  healthy server. The cost is that the token is no barrier, so network reach
  matters (quirk 6).

## 4D-version quirks that shaped the code (important)

1. **Shared singletons must be stateless in this build.** Assigning to a shared
   singleton's `This` property — even plain text, even inside `Use(This)…End use`,
   even in the constructor — raised `-10721 "Not supported value type in a shared
   object"`, which then cascaded to `-10729`. Fix: the singletons hold **no state**.
   Config that would naturally be a property is exposed via a function instead
   (`MCP_DataAccess._HARD_CAP()`, `._registry()`; `MCP_Auth._loadTokens()`).
   Constructors are empty. Stateless shared singletons instantiate and run fine.

2. **Dynamic attribute access on a DataClass:** `ds.Customer[$attr]` and
   `OB Get(ds.Customer; $attr)` both raise `59 "4D was expecting an object"`.
   The datastore double-bracket **`ds[$dcName][$attr]` works.** Both `MCP_Schema`
   and `MCP_DataAccess._projection` enumerate attributes via
   `ds[$name][$key]` for each `$key` in `OB Keys(ds[$name])`.

3. **`OB Instance of($x; 4D.DataClassAttribute)` does not resolve** — the class
   reference raises `317 "A function was expected"`. Avoided entirely: `OB Keys`
   on a DataClass returns *only* attribute names, so we branch on `$attr.kind`
   (`"storage"` / `"relatedEntity"` / `"relatedEntities"`) and skip `Null`.

4. **`tool4d` does not implement the web server** — `WEB SET OPTION`,
   `WEB START SERVER`, `WEB Is server running` all raise `33 "Unimplemented
   command or function"`. So the HTTP/curl path can only be run under full 4D
   (4D Server / desktop). The logic layer was fully verified headless instead.
   The curl suite runs against full 4D headless: `TOOL4D="/Applications/4D 20
   R10/4D copy.app/Contents/MacOS/4D" ./test/start_server.sh`.

5. **`roles.json` with a permission action listed as an empty array blocks
   handler execution.** The project's default `roles.json` carried a datastore
   permission entry with `"execute": []` (all actions empty) — full 4D then
   refused `POST /mcp` with error 1656 *"No permission to execute the dispatch
   function in the MCP_Handler singleton class"* (HTTP 401 with an `__ERROR`
   body). Fix: `"permissions": {"allowed": []}` — an empty allowed list, not an
   entry with empty action arrays. The `exposed` keyword is NOT the fix and is
   explicitly not recommended for request handler functions.

6. **Nothing in the component limits who can connect.** Two routes were tried:

   - **Listening on loopback only.** `WebServer.start()` with
     `IPAddressToListen` set to `127.0.0.1`, `localhost`, `::1` or `127.0.0.2`
     fails with error 1029 (21 R4). It accepts a real interface address,
     `0.0.0.0`, `::` or empty.
   - **Checking the caller's address in the handler.** On 20 R10 this was
     impossible: `4D.IncomingMessage` has no peer address and `Session.info` was
     undefined. On 21 R4 `Session.info.IPAddress` has a value, and a request
     from the same machine reads `"localhost"` even when sent to the LAN
     address. Nobody has tested what a remote caller reads, so nothing relies
     on it.

   So there is no `ALLOWED_IPS` or `LISTEN_ADDRESS` setting. Use a firewall or a
   reverse proxy. `WEB Is secured connection` does work inside handlers (basis
   of `REQUIRE_HTTPS`), and `Session` + `Session.storage` are available
   (scalable sessions).

7. **Per-token rate limiting lives in the component's `Storage`** (fixed
   one-minute window). Singletons are stateless (quirk 1), and each component
   gets its own `Storage`, so `Storage.mcpRate` is invisible to the host.
   Exceeding the cap returns `RATE_LIMITED` (429) — the one code added to the
   contract's original 8-code taxonomy (contract §4 updated).

8. **`HTTPHandlers.json` is only loaded by the MAIN web server of the project
   that owns it** (4D docs, confirmed empirically on 21.1). A component's own
   `WEB Server` object never reads the file — so the compiled component in a
   host answered `405` on `POST /mcp` even though the file was inside the
   `.4DZ`. Fix: `MCP_Initialize_Host` passes the handler programmatically via
   the `handlers` collection in `webServer.start()` settings
   (`{class: "MCP_Handler"; method: "dispatch"; verbs: "post"; regexPattern: "/mcp"}`),
   which the docs support "for any web server object". The JSON file is kept
   for the standalone case (where this project IS the main project); when both
   are present the programmatic settings win. Verified compiled-in-host on
   4D 21.1 against live host data.

9. **Build Application does NOT compile when `BuildCompiled` is `False`**
   (`Settings/buildApp.4DSettings`). It packages whatever compiled code
   already sits in `Project/DerivedData/CompiledCode/` — edit source, forget
   to Compile, and the build silently ships stale code (bit us twice on
   2026-07-17). `build_component` avoids this by running `Compile project`
   first and stopping if it fails.

   `BUILD APPLICATION` does work under tool4d if you pass it the path of the
   settings file. These notes used to call it a silent no-op. Without a path it
   opens a file chooser, which tool4d cannot show, so nothing is built and `OK`
   is 0. With the path, tool4d 21 R2, 21 R3 beta and 21 R4 beta each wrote a
   complete component with a valid ad hoc signature. If packaging fails, for
   example because the destination is not writable, the command throws. Under
   tool4d an uncaught error ends the method, so `build_component` wraps the call
   in `Try`/`Catch` and logs the result.

10. **The component web server can log "listening" without actually being
    bound.** After closing/reopening the host project within the same 4D
    instance, `webServer.start()` returned success and `log_worker` recorded
    "MCP server listening", yet nothing was bound on the port (connection
    refused; the previous session's socket had not released — the bind
    appears to happen asynchronously after `start()` returns). Re-running
    `MCP_Initialize_Host` fixed it (`isRunning` was false, so it started
    cleanly). See TODO: add a post-start probe/retry.

11. **4D has no operator precedence.** It evaluates left to right, so
    `$size>1024*1024*30` compares first, then multiplies the Boolean, and raises
    error 15. `log_worker` had this in its log size check. Parenthesize any
    arithmetic beside a comparison.

12. **A `Try` without a `Catch` leaves the result variable `Null`.** In
    `MCP_Initialize_Host` that would have broken the failure path itself:
    `JSON Stringify($status.errors)` on a `Null` object raises error 59. The
    `Catch` sets `$status` to `{success: False; errors: Last errors}`. The
    pattern was checked in a scratch project, and the failure message live on
    21 R4 with a refused listen address.

## Schema digest — sourced from live ORDA, not the catalog file

`get_schema_digest` reads the running datastore (`dataClass.getInfo()` →
`{name, primaryKey, tableNumber}`, plus per-attribute `.kind` / `.type` /
`.relatedDataClass`) rather than parsing `.4DCatalog`. It always reflects the
live structure and needs no file I/O. Output matches contract §3.1. Relation
`kind`: `relatedEntities` → `"one-to-many"`, `relatedEntity` → `"many-to-one"`.

The digest also returns `host: {structure, data}`, the file names of the host's
structure and data files, never paths. Every host accepts the same tokens, so a
client on the wrong port gets valid answers about the wrong database. `host`
makes that visible. `Structure file(*)` is what returns the host's file; without
the `*` it returns the component's own.

## Fixture catalog — corrected 4D type codes

The `4d-catalog` skill's `TYPE_CODES_TO_SYMBOLIC` map is **wrong for several
codes** (verified against real catalogs with self-describing field names, e.g.
`field_bool`→1, `field_real`→6, `field_blob`→18). The generator initially
produced a boolean field as type 18 (**blob** — values read back `null`) and a
real as type 5 (**int64**). Corrected in `catalog.4DCatalog`: **boolean = `1`,
real = `6`**. (`⚠️ the skill's map needs fixing — 1=bool not int16, 6=real not
float, 5=int64 not real, 18=blob not bool, 21=object not blob.`)

## Query placeholder binding (injection-safe)

`query_entities` binds `filter` values positionally to `:1, :2 …` via ORDA
placeholders — values are **never** string-interpolated. `_query` branches on the
params-collection length and passes items as discrete `.query()` arguments
(`$dc.query($filter; $c[0]; $c[1]; …)`), which guarantees correct positional
binding. Filters with **more than 6** placeholders fall back to passing the whole
collection — the one spot to re-verify if such a filter is ever used (v1 filters
are small). Bad filter / unknown attribute → `QUERY_ERROR`.

## Pagination

`limit` default **and** hard cap are both **80** (matches 4D's internal paging).
Over-80 requests are clamped and `meta.clamped=true`. Offset pagination via
`entitySelection.slice(offset; offset+limit)`. `meta = {count, offset, limit,
total, truncated, clamped}`; `truncated = (offset+count) < total`.

## Contract ambiguities flagged

- **"8 actions"** — the contract (§3.1–3.7) defines **7** action types. Tests
  cover all 7, exercising `call_method` twice (`ping` + `order_count`) = 8
  invocations, which is the most sensible reading of "each of the 8 actions."
- **Gate 0 vs. gate 5 for config verb gates (settled 2026-07-16)** — an
  adversarial review pass on `MCP_Handler.4dm` initially escalated whether
  `ALLOW_READ` / `ALLOW_WRITE` / `ALLOW_DELETE` / `ALLOW_CALL_METHOD` /
  `METHOD_WHITELIST` belong at gate 0 (as §2's original wording grouped them,
  alongside `ENABLED`/HTTPS/rate-limit) or gate 5 (where the code actually
  checks them, via `_checkConfigGate`). Gate 0 cannot depend on which verb is
  being requested — the action isn't parsed until gate 3 — so grouping the
  config verb gates there was a contract wording bug, not a code bug. §2 has
  been corrected: gate 0 is now scoped to verb-agnostic deployment checks only
  (config readable, `ENABLED`, HTTPS, body size, rate cap); the config verb
  gates are documented as running at gate 5, ahead of the token's own
  capability list. `ENABLED` itself *was* a genuine gate-0 ordering bug in
  `dispatch()` (it ran after the rate-limit check and request hook) and was
  fixed in code (commit `75b73bd`) — that fix stands independent of this
  wording correction.
- **`BAD_PARAMS` vs. `BAD_VERSION` on a malformed/absent body (settled
  2026-07-16)** — a re-review flagged that `handle()` returns `BAD_PARAMS`
  for a `Null`/non-object body before gate 2 (`v == 1`) ever runs, and asked
  whether the contract's silence on this ordering was a gap. Resolved as
  `BAD_PARAMS`-wins by design, not by accident: `v == 1` is a claim about the
  *value* of a field that only exists once the body has parsed into an
  object, so a request that never reaches that structural precondition can't
  fail the version check — it fails a more fundamental one. §2 gate 2 now
  states this explicitly. No code change was needed; `handle()` already
  implemented this ordering.

## Table & field exposure (gate 5a) — added 2026-07-17

Config-driven exposure (`RESPECT_4D_SCHEMA` / `WHITELIST_TABLES` /
`BLACKLIST_TABLES`) plus `"*"` wildcard token grants. Non-obvious points, most
surfaced by the adversarial review of the first cut (commit `eadf28f`):

- **Exposure is a config gate (5a), before the token capability (5b).** Config
  bounds every token, wildcard included; `MCP_Schema.exposedDataclasses()` is
  the single source of the exposed set. `isExposed()` reuses it.
- **Scalar-only projection is a security boundary, not a convenience.**
  `MCP_DataAccess._projectionNames()` drops relation attributes, dotted paths
  and unknown names *always* (even with `RESPECT_4D_SCHEMA` off) — otherwise
  `attributes:["orders"]` makes `toObject` dump related entities, bypassing
  every exposure rule (contract §6). An empty projection yields `{}` via
  `_entityObject`, never `toObject("")` (which ORDA reads as "all attributes"
  — a fail-open dump of exactly the hidden fields).
- **`filter` / `orderBy` are enforced too.** The projection hides a field from
  output, but the query *engine* still reads it, so `filter:"internalNote=:1"`
  is a value oracle via `meta.total`. `MCP_Schema.forbiddenQueryField()`
  tokenizes the query string (quoted literals stripped so a quoted value isn't
  mistaken for a field), rejects unexposed-field and relation/dotted
  references under `RESPECT_4D_SCHEMA`.
- **Config table-name matching is case-insensitive.** `collection.indexOf` is
  case-sensitive but `ds[name]` resolution is not, so a `BLACKLIST_TABLES`
  entry of the wrong case would fail *open* on a deny list. `exposedDataclasses`
  canonicalizes via a lowercase→realname map of `OB Keys(ds)`.
- **Malformed config fails closed.** `_nameList` coerces a bare-string
  white/blacklist to a one-element list (charitable, still not fail-open); any
  other wrong type (object/number) → the whitelist/blacklist is treated as
  malformed and exposes nothing.
- **`hide_in_REST` is the catalog attribute** (per 4D's `base_core.dtd`), on
  both `<table>` and `<field>`; it surfaces at runtime as `getInfo().exposed` /
  `attribute.exposed` being `false`. Do **not** put it on a primary-key field —
  it drops the field's index and breaks saves. Fixtures: table `Secret` and
  field `Customer.internalNote`.
- **Denial messages are uniform.** 5a and 5b both return `CAP_DENIED` with the
  message `"Access denied"` so a valid token can't distinguish a hidden table
  from an ungranted one and enumerate the schema.

- No other contract deviations. Envelopes, gate order, and the error taxonomy
  (code+message only — no `details`/`retryable`) are implemented as written,
  with gate 5 now resolved into the 5a config-exposure / 5b token-capability
  sub-gates described above.
