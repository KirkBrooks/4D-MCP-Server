# 4D Data MCP — Half B (in-4D component)

The 4D-side half of the Data MCP. A single `POST /mcp` HTTP request handler
authenticates a Bearer token, applies the deployment config, routes to an ORDA
operation, and returns the wire-contract envelope. Half A (the external MCP
server) talks to this over HTTP. The wire contract is the source of truth:
`ai-context/mcp_data_wire_contract.md`.

Requires **4D 20 R8+** (HTTP request handlers). Ordered-source project.

## What's here

| File | Role |
|------|------|
| `Project/Sources/HTTPHandlers.json` | Registers `POST /mcp` → `MCP_Handler.dispatch` — **standalone only**: 4D loads this file only for the main web server, never for a component's own. Embedded, the same handler is registered programmatically by `MCP_Initialize_Host` |
| `Project/Sources/Classes/MCP_Handler.4dm` | Dispatcher: gate order, envelopes, HTTP adapter |
| `Project/Sources/Classes/MCP_Auth.4dm` | Token → capability object (tokens are literals in this file) |
| `Project/Sources/Classes/MCP_Schema.4dm` | `get_schema_digest` from ORDA introspection, plus the host's structure and data file names; table and field exposure |
| `Project/Sources/Classes/MCP_DataAccess.4dm` | ORDA CRUD + query + `call_method` registry |
| `Project/Sources/Classes/MCP_Test.4dm` | In-4D self-test of the full gate chain |
| `Project/Sources/Methods/MCP_RunHeadlessTests.4dm` | Headless test entry point |
| `Project/Sources/Methods/MCP_Initialize_Host.4dm` | Host startup entry: ensures config, starts the component's own web server on `HTTP_PORT` |
| `Project/Sources/Methods/MCP_StartServer.4dm` | Runs `MCP_Initialize_Host`. Standalone it seeds the fixtures first; inside a host it never does |
| `Project/Sources/Methods/build_component.4dm` | Compiles and packages the component, in the IDE or under tool4d (see "Building the component") |
| `Project/Sources/Methods/MCP_version.4dm` | Returns the build number, build time and source checksum. Shared, so a host can call it. `build_component` rewrites it, so don't edit it by hand |
| `Project/Sources/Methods/log_worker.4dm` | Worker that appends startup messages to `Logs/4d_mcp_server_log_YYYYMMDD` |
| `Project/Sources/Methods/I_am_a_component.4dm` | True when running inside a host |
| `Project/Sources/catalog.4DCatalog` | Fixture schema: `Customer`, `Order` (+ relation) |
| `Resources/4D-mcp-config.pref` | Component's default deployment config; copied to the host's `Project/Sources/` on first read (edit it there) |
| `test/run_curl_tests.sh` | Exercises every action over real HTTP |
| `test/start_server.sh` | Launches a live headless 4D for the curl tests |

All four production classes are **shared singletons** and **stateless** — see
`design_notes_halfB.md` for why (this 4D build rejects mutable state on a shared
singleton's `This`).

## Building the component

Run `build_component` in the 4D IDE, or headless from the `4d-mcp-server/`
folder:

```bash
tool4d --project Project/4d-mcp-server.4DProject --opening-mode interpreted \
  --startup-method build_component --dataless
```

It does the following:

1. Takes a SHA-256 checksum of the source, meaning every `.4dm` file under
   `Project/Sources/` except `MCP_version.4dm`.
2. Adds one to the build number and writes it to `MCP_version`, with the time
   and the checksum.
3. Compiles the project. If that fails it logs the errors and stops.
4. Packages the component with `Settings/buildApp.4DSettings`. The ad hoc
   signed `.4dbase` goes to `4d-mcp-server_Build/Components/` and replaces the
   one there. If that fails it logs the errors.

Read `build/build_component.txt` after each run. A good build logs both
`compile success=True` and `package success=True`. Git ignores the log.

Every run changes `MCP_version.4dm`, including one that fails. Commit that file
with the source you built, so a build number leads back to a commit.

**If you use the IDE's Build Application instead, run Compile first.** The
settings have `BuildCompiled=False`, so Build Application packages whatever
compiled code is already in `Project/DerivedData/CompiledCode/`, and stale code
ships without a warning. It also leaves the build number unchanged.

To replace the component in a host, quit 4D first and keep a copy of the old
`.4dbase`. To check which build the host is running, call `MCP_version` from the
host:

```4d
var $version : Text
EXECUTE METHOD("MCP_version"; $version)  // "00015|2026-12-30T21:48:42.984Z"
```

Pass `"build"`, `"time"` or `"checksum"` as a parameter to get one value. The
checksum is only returned that way. A component built before `MCP_version` was
added doesn't have the method. Build 00015 has no checksum and returns the build
number and time instead.

To check whether a component was built from the source you have, run this in
`4d-mcp-server/` and compare the result with `MCP_version("checksum")`:

```bash
find Project/Sources -name '*.4dm' ! -name MCP_version.4dm \
  -exec shasum -a 256 {} + | sort | shasum -a 256
```

Methods that git ignores are compiled in and counted too, so a build made with one
on disk won't match any commit.

The checksum doesn't cover the catalog, `Resources/` or the build settings. It
also doesn't prove that nobody altered the component. The value is text inside
the component, and anyone can change a component and sign it ad hoc again.

## Installing the component

Compile this project and drop the component into the host's `Components/`
folder, then call `MCP_Initialize_Host` from the host's startup
(`On Startup` / `On Server Startup`). That method:

1. Ensures `4D-mcp-config.pref` exists in the host's `Project/Sources/`
   (copies the component's default on first read — same path `getConfig()` uses).
2. Starts the **component's own web server** (`WEB Server` object) on the
   config's `HTTP_PORT` (default 8044; set `0` to skip and serve `/mcp` from
   the host's web server instead), registering the `/mcp` handler
   **programmatically** in the `start()` settings — required because 4D only
   loads `HTTPHandlers.json` for the main web server, never for a component's
   (design_notes quirk 8). Returns `{success; port; message}`. If the start
   fails or throws, `message` names the port, the config file to edit and the
   4D errors.

**Set `REQUIRE_HTTPS` to `false` for local use.** It ships as `true`, and the
component then answers every plain HTTP request with 403
`CAP_DENIED: HTTPS is required`.

`HTTP_PORT` is read once at startup, so changing it needs a 4D restart. A client
on the same machine should set `FOURD_MCP_CONFIG` to the path of the host's
`4D-mcp-config.pref`; the Node bridge then takes the port from it and needs no
change of its own. A client with a fixed `FOURD_MCP_URL` must be updated to
match. That includes any client on another machine, using HTTPS, or using a host
that serves `/mcp` itself (`HTTP_PORT` 0).

When several hosts run on one machine, give each its own `HTTP_PORT`, and never
set `FOURD_MCP_URL` globally: it would send every project using the
`${FOURD_MCP_URL:-...}` pattern to one database.

Known wrinkle: after closing/reopening the host project within one 4D
instance, the start can report success without the port actually being bound;
re-run `MCP_Initialize_Host` if `/mcp` refuses connections (quirk 10,
TODO.md).

The component's classes stay internal — no exposure to the host is needed.
`MCP_Initialize_Host` (shared) is the entry point; `MCP_StartServer` is also
shared and calls it. The host's dataclasses
are reached via `ds`; the bundled `catalog.4DCatalog` (Customer/Order) is only
a fixture for the tests.

### Calling it from the host

In the host's `On Startup` (or `On Server Startup`) database method:

```4d
// On Startup
ARRAY TEXT($names; 0)
COMPONENT LIST($names)
var $mcp : Object
var $f : 4D.Function

If (Find in array($names; "4d-mcp-server")>0)
	$f:=Formula from string("MCP_Initialize_Host")
	$mcp:=$f.call()
End if 
```

The `COMPONENT LIST` guard plus `Formula from string` indirection lets the host
compile and run even when the component is not installed or has been removed —
a direct `MCP_Initialize_Host` call would fail to compile without it. Then
handle the result:

```4d
Case of
	: ($mcp=Null)
		// Component not installed — nothing to do
	: (Not(Bool($mcp.success)))
		// Config unreadable/malformed, or the web server refused to start
		// (port in use, ...). Already in the component's startup log;
		// decide here whether that's fatal for your app.
		ALERT("MCP server failed to start: "+String($mcp.message))

	: ($mcp.port=0)
		// HTTP_PORT<=0 in 4D-mcp-config.pref — deliberate opt-out; /mcp is
		// expected to be served by the host's own web server instead.

	Else
		// Up and listening: POST http://localhost:<$mcp.port>/mcp
End case
```

The call is idempotent — if the component's web server is already running it
returns `{success: True; port; message: "MCP web server already running"}` — so it's
safe to call again (e.g. from an admin "restart MCP" menu item). `port` is then
the port in use; if `HTTP_PORT` has since been changed, the message says so,
because the new port needs a 4D restart. Every outcome
is also appended (JSONL, via the `log_worker` worker) to
`Logs/4d_mcp_server_log_YYYYMMDD` in the host's Logs folder, so failed starts
are easy to find without digging through system logs.

Alternatively, lift the pieces into your app directly: copy the five `MCP_*`
classes and the `log_worker` and `I_am_a_component` methods, merge
`HTTPHandlers.json` (a JSON array — add the `/mcp` entry), and start a web server.

## Who can do what

`4D-mcp-config.pref` in the host's `Project/Sources/` decides access. The
component reads it on every request, so edits take effect at once. `HTTP_PORT`
is the exception: it needs a restart.

| Setting | Ships as | Decides |
|---------|----------|---------|
| `ENABLED` | `true` | Whether the component answers at all |
| `ALLOW_READ` | `true` | Digest, query and get |
| `ALLOW_WRITE`, `ALLOW_DELETE` | `false` | Create and update, delete |
| `ALLOW_CALL_METHOD`, `METHOD_WHITELIST` | `false`, empty | Which host methods can run |
| `RESPECT_4D_SCHEMA`, `WHITELIST_TABLES`, `BLACKLIST_TABLES` | `true`, empty, empty | Which tables and fields are visible |
| `REQUIRE_HTTPS` | `true` | Whether plain HTTP is refused |

### The port is open to the network

The component's web server listens on every interface, and 4D cannot limit it to
`127.0.0.1` (design_notes quirk 6). The shipped tokens are published in this
repo, so treat them as no protection. Any machine that can reach the port gets
whatever the config allows. Block the port in a firewall, and turn on
`ALLOW_WRITE`, `ALLOW_DELETE` and `ALLOW_CALL_METHOD` only while you need them.

### What a token adds

Half A sends `SECRET_STAR` unless told otherwise. That is the wildcard, which
adds no limit of its own. A token can only narrow what the config allows, never
widen it. Each one resolves to a **capability object** covering data access only:

```
{ token_id: Text; read: []Text | "*"; write: []Text | "*" }
```

- `read`/`write` are the wildcard `"*"` (every dataclass the config exposes) or
  an explicit collection of dataclass names. Absent, or any other string,
  normalizes to no access.
- Tokens work on whole dataclasses, not fields. Field hiding comes from the
  config: with `RESPECT_4D_SCHEMA` on, a hidden field can't be read, filtered or
  sorted on, whatever `attributes` asks for.
- **A capability says nothing about `call_method`.** There is no `call` grant.
  `ALLOW_CALL_METHOD` + `METHOD_WHITELIST` decide what the *deployment* will
  run, and that decision binds every token identically — a token that
  authenticates at all may invoke every whitelisted action. Scope what
  `call_method` can reach by editing the whitelist, never by picking tokens.
  A `call` key left on an old token definition is ignored.

### Where tokens live

`_loadTokens()`, hardcoded in this component. That is the only store — there is
no table lookup, no minting call, no expiry, and no revocation short of editing
this method and rebuilding. Keys are raw bearer strings:

```4d
$t["SECRET_FULL"]:=New object(\
    "token_id"; "tok_full"; \
    "read";  New collection("Customer"; "Order"); \
    "write"; New collection("Order"))
```

The design is deliberate, not a stage on the way to something managed. This
component opens a large hole in the host on purpose; credential machinery that
made it look administered would obscure that without closing it. What closes it
is removing the component (the host runs fine without it) or `ENABLED: false`
(effective on the next request, no restart).

Two consequences of tokens living in shared component source:

- **Every host that installs the component gets the same bearers.** Never add a
  host-specific token here — that is how `SECRET_HPC_RO`, a token for one
  deployment's tables, ended up shipping to all of them.
- **The shipped bearers are published in this repo.** `SECRET_FULL` and
  `SECRET_RO` are test fixtures for `Customer` and `Order`. `SECRET_STAR` is
  Half A's default. To use your own, replace them here, rebuild, and set
  `FOURD_MCP_TOKEN` in every client registration.

## Registering a callable action (`call_method`)

Exposing a HOST method to `call_method` needs **all** of:

1. The method's **"Shared by components and host database"** property set to
   true (Method Properties in the IDE, or `//%attributes = {"shared":true}`
   in the `.4dm` header — same setting, two ways to set it). Without this,
   `EXECUTE METHOD` from inside the component cannot see the host's method at
   all and fails with `INTERNAL: Project method not found`, even though the
   method genuinely exists in the host project — this crosses the
   component/host boundary, which 4D gates independently of anything in this
   component's own config.
2. `ALLOW_CALL_METHOD: true` in `4D-mcp-config.pref`.
3. An entry in `METHOD_WHITELIST` (below).

That is the whole list — **no token configuration is involved**. Once 1–3 hold,
the action is reachable by every valid token; there is nothing per-token left to
grant, and nothing per-token that can take it away.

Condition 1 is the one this component cannot check for you. `ALLOW_CALL_METHOD`
and `METHOD_WHITELIST` are config it reads; "shared" is a property of the host
method that only 4D sees at execution time. A whitelisted action that answers
`INTERNAL` with nothing in the host log is almost always an unshared method.

The client names an **action_name**, never a 4D method name. The map lives in
the deployment config (`METHOD_WHITELIST` in `4D-mcp-config.pref`) — each entry
exposes one HOST project method:

```json
"my_action": {
  "method": "UTIL_MyHostMethod",
  "args": [ { "name": "status", "type": "text", "required": false,
              "purpose": "filter to one order status" } ],
  "return": "object",
  "purpose": "What this action does — surfaced to clients via get_schema_digest"
}
```

The wire's `args` is a collection bound **positionally** to the host method's
parameters (`EXECUTE METHOD`); the spec's `name` is documentation, position is
what binds; optional args are trailing-only. The host method takes typed
positional params and returns a JSON-serializable value:

```4d
#DECLARE($status : Text) : Object
return New object("count"; ds.Order.query("status = :1"; $status).length)
```

Gate 4 validates arity and types against the spec (`BAD_PARAMS`); anything not
in the map is unreachable (`CAP_DENIED: Action not enabled in server config`);
a host method that throws → `INTERNAL` with the 4D message (never a stack).
Clients discover the whole whitelist — spec included, host method name stripped
— via `get_schema_digest.callable_actions`, which is the same list for every
token.
The bundled fixtures (`MCP_Fixture_Ping` / `MCP_Fixture_OrderCount` /
`MCP_Fixture_EchoUpper`) are ordinary host methods registered this way; drop
them (and their whitelist entries) when embedding.

## Running the tests

### Logic tests (headless, no web server) — verifies the whole gate chain

```bash
tool4d --project Project/4d-mcp-server.4DProject --opening-mode interpreted \
  --startup-method MCP_RunHeadlessTests --create-data --data /tmp/mcp/data.4DD
cat test_report.json     # { total, passed, failed, cases:[...] }
```

84 assertions cover all 8 action invocations, the full error taxonomy, capability
gating, the deployment-config verb gates (ENABLED, ALLOW_READ/WRITE/DELETE,
ALLOW_CALL_METHOD + METHOD_WHITELIST), the transport gates (REQUIRE_HTTPS,
MAX_BODY_SIZE, per-token rate limit), placeholder binding, pagination clamp,
and CRUD round-trips. dispatch()'s wire path (transport gates, rate limiting,
request/audit logs, host hooks) is additionally exercised over real HTTP by
the curl suite. This calls
the pure `MCP_Handler.handle($token; $body)` seam, so no HTTP is needed.

### HTTP tests (real wire path) — needs full 4D (not tool4d)

`tool4d` does **not** implement the web server, so the curl tests must run against
a real 4D (4D Server or 4D desktop). `start_server.sh` looks for `tool4d` by
default, so point `TOOL4D` at a full 4D. Start the server, then curl:

```bash
TOOL4D="/Applications/4D 21 R4/4D.app/Contents/MacOS/4D" ./test/start_server.sh
# in another shell:
./test/run_curl_tests.sh        # 8 happy paths + error taxonomy
```

The port comes from the project's own `4D-mcp-config.pref` (8044). If a host is
already using it, change it there and pass the URL to `run_curl_tests.sh`.

`run_curl_tests.sh` exercises every action with a Bearer token and JSON body and
asserts the HTTP status + response envelope for each.
