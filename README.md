# 4D Data MCP

An [MCP (Model Context Protocol)](https://modelcontextprotocol.io) server for 4D databases. It lets an MCP client — Claude Code, Claude Desktop, or any other MCP-capable tool — discover a 4D application's schema, query and modify its data through ORDA, and call whitelisted project methods — all within limits set by a config file in the 4D application and enforced inside 4D.

The system is built as two cooperating halves joined by a versioned HTTP wire contract:

```
MCP client (Claude Code / Claude Desktop / ...)
        │  stdio (MCP protocol)
        ▼
Half A — mcp-server/            Node.js stdio MCP server
        │  POST /mcp — JSON envelope {v:1, action, params}, Bearer token
        ▼
Half B — 4d-mcp-server/         4D component: HTTP handler + ORDA
        │
        ▼
   Host 4D application's datastore (ds)
```

## How the two halves work together

**Half A** (`mcp-server/`) is a thin Node.js translator. It speaks MCP over stdio to the client and exposes one tool per wire action (`4d_get_schema_digest`, `4d_query_entities`, `4d_get_entity`, `4d_create_entity`, `4d_update_entity`, `4d_delete_entity`, `4d_call_method`). Every tool call is wrapped in a JSON envelope and forwarded as `POST /mcp` with a Bearer token, by default the wildcard that allows whatever the host's config allows. It holds no logic of its own beyond envelope construction, response validation, and error mapping — it surfaces exactly what Half B allows.

**Half B** (`4d-mcp-server/`) is a 4D component installed in the host application. Its `POST /mcp` handler authenticates the Bearer token, then applies the deployment config: enable flags, HTTPS requirement, body-size limit, rate limiting, table exposure and callable methods. A token can narrow that access but never widen it. The handler then routes to the matching ORDA operation against the host's `ds`. All security enforcement lives here, on the 4D side.

The contract between them — envelope shape, the eight actions, the error taxonomy, pagination rules — is specified in **`ai-context/mcp_data_wire_contract.md` (v1)**, which is the source of truth for both halves. Either half can be tested against it independently: Half A's unit tests run against a canned fixture standing in for 4D, and Half B's curl suite exercises the real HTTP path without any MCP client.

A typical session: the client calls `4d_get_schema_digest` to learn which 4D answered, which dataclasses it can see and which actions the deployment exposes, then queries/creates/updates entities or invokes whitelisted methods. Contract errors come back as typed codes (`CAP_DENIED`, `BAD_PARAMS`, `NOT_FOUND`, ...) so the model can react sensibly.

## Repository layout

| Path | What it is |
|------|-----------|
| `mcp-server/` | Half A — Node.js/TypeScript stdio MCP server ([README](mcp-server/README.md)) |
| `4d-mcp-server/` | Half B — 4D component project ([README](ai-context/README_halfB.md)) |
| `4d-mcp-server_Build/` | Built component output |
| `ai-context/` | Wire contract, design notes, per-half docs |

## Installation & setup

### Half B — the 4D component

Requires **4D 20 R8+** (HTTP request handlers).

1. **Build the component.** Open `4d-mcp-server` in the 4D IDE and run the `build_component` method. It compiles the project, then writes the component to `4d-mcp-server_Build/Components/`. It also runs headless under tool4d. Check `4d-mcp-server/build/build_component.txt` for `compile success=True` and `package success=True`. If you use the IDE's Build Application instead, run Compile first, or you package stale code. See the [Half B README](ai-context/README_halfB.md#building-the-component).

2. **Install into the host.** Drop the built component into the host application's `Components/` folder.

3. **Start it.** Call `MCP_Initialize_Host` from the host's `On Startup` / `On Server Startup` database method, or manually:

   ```4d
		ARRAY TEXT($names; 0)
		COMPONENT LIST($names)
		
		If(Find in array($names; "4d-mcp-server")>0)
		  EXECUTE METHOD("MCP_Initialize_Host")
		End if
   ```

   The `COMPONENT LIST` guard plus calling by name with `EXECUTE METHOD` means the host compiles and runs cleanly even when the component is not installed (or later removed) — a direct call to `MCP_Initialize_Host` would fail to compile without it.

   > On first run this copies the default deployment config `4D-mcp-config.pref` into the host's `Project/Sources/`, then starts the component's own web server on the config's `HTTP_PORT` (default **8044**; set `0` to serve `/mcp` from the host's main web server instead). The call is idempotent and safe to re-run.

4. **Configure exposure and method access.** Edit `4D-mcp-config.pref` in the host's `Project/Sources/`:
   - Table exposure and verb gates (`ENABLED`, `ALLOW_READ/WRITE/DELETE`, `ALLOW_CALL_METHOD`).
   - `METHOD_WHITELIST` — maps client-facing action names to host project methods for `4d_call_method`.
   - `REQUIRE_HTTPS` — ships as `true`, which refuses `http://localhost`. Set it to `false` for local use.

5. **Know who can reach the port.** The config file decides what a client may do; the token does not. Half A sends the wildcard `SECRET_STAR` by default, and that token is published in this repo. The component's web server listens on every network interface and 4D cannot restrict it to `127.0.0.1`, so any machine that can reach the port gets everything the config allows. Block the port in a firewall, and leave `ALLOW_WRITE`, `ALLOW_DELETE` and `ALLOW_CALL_METHOD` off when you don't need them. For anything beyond local development, also replace the tokens in `MCP_Auth._loadTokens()` and set `FOURD_MCP_TOKEN` to match. See [Tokens & capabilities](#tokens--capabilities).

### Half A — the Node MCP server

Requires **Node 18.17+**.

```bash
cd mcp-server
npm install
npm run build
```

Configuration is via environment variables:

| Env var | Default | Meaning |
|---------|---------|---------|
| `FOURD_MCP_CONFIG` | — | Path to the host's `4D-mcp-config.pref`. Use this when 4D runs on the same machine: the endpoint becomes `http://localhost:<HTTP_PORT>/mcp`, so the port is set in one place |
| `FOURD_MCP_URL` | `http://localhost:8044/mcp` if neither variable is set | Full endpoint URL. Needed when 4D is on another machine, is reached over HTTPS, or serves `/mcp` from the host's own web server (`HTTP_PORT` 0). Overrides `FOURD_MCP_CONFIG` |
| `FOURD_MCP_TOKEN` | `SECRET_STAR` | Bearer token. Only needed for a component built with different tokens |
| `FOURD_MCP_TIMEOUT_MS` | `30000` | Per-request timeout |

Register with Claude Code:

```bash
claude mcp add 4d-data \
  --env FOURD_MCP_CONFIG="/path/to/host/Project/Sources/4D-mcp-config.pref" \
  -- node /path/to/mcp-server/dist/index.js
```

Or in an `mcpServers` JSON block (Claude Desktop and similar):

```json
{
  "mcpServers": {
    "4d-data": {
      "command": "node",
      "args": ["/path/to/mcp-server/dist/index.js"],
      "env": {
        "FOURD_MCP_CONFIG": "/path/to/host/Project/Sources/4D-mcp-config.pref"
      }
    }
  }
}
```

### Changing the port, and running several servers

With `FOURD_MCP_CONFIG`, change `HTTP_PORT` in `4D-mcp-config.pref` and restart 4D. The bridge reads the file on every request, so the MCP client needs no change and no reconnect. If the file is missing, malformed or has no usable port, each tool call returns an error naming the file and the reason; the bridge never falls back to 8044, which could belong to a different database.

With `FOURD_MCP_URL`, the port is fixed in the client's configuration and has to be changed there as well.

To run several 4D MCP servers on one machine:

- Give each host database its own `HTTP_PORT`.
- In each project's `.mcp.json`, point `FOURD_MCP_CONFIG` at that host's own `4D-mcp-config.pref`.
- Never set `FOURD_MCP_URL` globally (in a shell profile, for example). It overrides `FOURD_MCP_CONFIG`, and every project whose `.mcp.json` uses `${FOURD_MCP_URL:-...}` would be sent to the same database.

### Verifying the setup

With the host 4D app running (Half B up on port 8044):

```bash
# Half B alone, over real HTTP:
cd 4d-mcp-server && ./test/run_curl_tests.sh

# Half A against the live Half B:
cd mcp-server
FOURD_MCP_URL=http://localhost:8044/mcp FOURD_MCP_TOKEN=SECRET_FULL \
  npm run test:integration
```

Half A's unit tests (`npm test`) and Half B's logic tests (`MCP_RunHeadlessTests` under tool4d) need no running server at all.

## Exposing 4D Methods

You can expose methods in the 4D host via the MCP server. This can be particularly useful for testing during development or as a way to provide output that is more than simple data transfer. 

To be exposed a method must:
- have the 'Shared with components and Host' property set to true
- set `ALLOW_CALL_METHOD` to `true` in `4D-mcp-config.pref`
- be listed in `METHOD_WHITELIST` in `4D-mcp-config.pref`

That is the entire permission model, and all three conditions are properties of the *deployment*, not of the caller. **No token grant is involved.** Any Bearer token that authenticates — including a read-only one — may invoke every whitelisted action. Scope what `call_method` reaches by editing the whitelist; there is no way to hand one token a narrower set of methods than another.

The first condition is the one the component cannot check for you: `ALLOW_CALL_METHOD` and `METHOD_WHITELIST` are config it reads, while 'shared' is a property of the host method that only 4D sees at execution time. A whitelisted action whose method is not shared fails at `EXECUTE METHOD` and comes back as `INTERNAL`, not `CAP_DENIED` — if an action you just added answers `INTERNAL` with nothing in the host log, check the shared property first.

Enabling methods is not quick and easy and that's a good thing. It's an incredibly powerful option and you really want to be careful when you do it. 

### Defining methods in METHOD_WHITELIST

 `4D-mcp-config.pref` is a JSON document and `METHOD_WHITELIST` is a property of it. Each method you want to expose is added as an object to this JSON file. 

As an example let's add a method built into the component: `MCP_Fixture_Ping`. The object we need to create looks like this: 

```json
{
    "method": "MCP_Fixture_Ping",
    "args": [
     {
      "name": "echo",
      "type": "text",
      "required": false,
      "purpose": "text echoed back in the response"
      }
}
```

This is added to the config json with a name to use with the AI. You can use the method name or something else, as in this case: 

```json
...
 "ALLOW_CALL_METHOD": {
  "comment": "Global gate for call_method. When false, METHOD_WHITELIST is ignored entirely.",
  "value": true
 "METHOD_WHITELIST": {
  "comment": "Map of client-visible action name ...",
  "value": {
	   "ping": {
	    "method": "MCP_Fixture_Ping",
	    "args": [
		     {
		      "name": "echo",
		      "type": "text",
		      "required": false,
		      "purpose": "text echoed back in the response"
		     }
	    ],
	    "return": "object",
	    "purpose": "Liveness check; returns {pong:true} plus the echo if given"
	   },
	   "order_count": {
	    "method": "MCP_Fixture_OrderCount",
	    "args": [
		     {
		      "name": "status",
		      "type": "text",
		      "required": false,
		      "purpose": "filter to one order status"
		     }
	    ],
	    "return": "object",
	    "purpose": "Count orders, optionally filtered by status"
	   }
   }, 
   ...
```

## Working with probe methods

The data tools let an agent look at a 4D application. The method whitelist lets it *run code inside* one. In practice that is how this server gets used most: the agent writes a small project method — a probe — runs it against real data, reads what came back, and adjusts. The loop is:

1. **Write** a project method in the host. The agent writes the code; you, or the agent with file access to the project, put it in `Project/Sources/Methods/`.
2. **Share it.** Set *Shared with components and host* (`//%attributes = {"shared":true}` on the first line of the `.4dm`). Skip this and the call fails with `INTERNAL` — see [Exposing 4D Methods](#exposing-4d-methods).
3. **Whitelist it.** Add an entry to `METHOD_WHITELIST` in `4D-mcp-config.pref` (see [Defining methods in METHOD_WHITELIST](#defining-methods-in-method_whitelist)). The agent can confirm it is live: the action appears in `4d_get_schema_digest`'s `callable_actions`.
4. **Run it** with `4d_call_method`.
5. **Check both halves of the result:** the method's return value, *and* the data it wrote, read back independently with `4d_query_entities` / `4d_get_entity`. A method that says it updated 40 records and a query that finds 40 updated records are two different pieces of evidence.
6. Edit the method and go again.

Two rules hold for every probe:

- **Return a structured object, not just side effects.** `call_method` hands back whatever the method returns, so make that an account of what happened: `{read; created; updated; skipped; errors}`, a list of mismatches, a pass/fail summary. An agent can reason about `{updated: 38, skipped: 2, errors: [...]}`; it cannot reason about a method that returned nothing and changed something.
- **Run probes on a development or copied datafile, never production.** Every authenticated token — including a read-only one — can call every whitelisted method (see [Tokens & capabilities](#tokens--capabilities)). A probe that writes is a write path open to anyone holding a bearer. Take whitelist entries out when the work is done.

The same loop supports four kinds of work.

### Tests that report pass/fail

A test method runs its cases and returns the results as data, so the agent reads the outcome rather than a log:

```4d
//%attributes = {"shared":true}
// TEST_TaxCalc — exposed as "test_tax_calc"
#DECLARE() : Object
var $out : Object
var $case : Object
var $got : Real
$out:=New object("passed"; 0; "failed"; 0; "failures"; New collection)

For each ($case; New collection(\
    New object("amount"; 100; "state"; "OK"; "expect"; 4.5); \
    New object("amount"; 0; "state"; "OK"; "expect"; 0); \
    New object("amount"; 100; "state"; "TX"; "expect"; 6.25)))
	$got:=Tax_Calc($case.amount; $case.state)
	If ($got=$case.expect)
		$out.passed+=1
	Else 
		$out.failed+=1
		$out.failures.push(New object("case"; $case; "got"; $got))
	End if 
End for each 

return $out
```

`4d_call_method("test_tax_calc")` → `{passed: 2, failed: 1, failures: [{case: {...}, got: 4.5}]}`. The agent fixes `Tax_Calc` and calls again until `failed` is 0.

### Characterizing existing code against a real datafile

This is the use that justifies the whole thing. When you inherit a 4D application whose behavior is undocumented — or whose source you don't have — the stored data is the specification. Every invoice in the datafile is a record of what the old code computed. A probe recomputes the value from the record's inputs and compares it to what's stored, across every record:

```4d
//%attributes = {"shared":true}
// PROBE_InvoiceTotals — exposed as "probe_invoice_totals"
#DECLARE($limit : Integer) : Object
var $out : Object
var $inv : cs.InvoiceEntity
var $calc : Real
$out:=New object("read"; 0; "matched"; 0; "mismatched"; 0; "samples"; New collection)

For each ($inv; ds.Invoice.all())
	$out.read+=1
	$calc:=Invoice_RecalcTotal($inv)  // the agent's reconstruction of the rule
	If (Abs($calc-$inv.total)<0.005)
		$out.matched+=1
	Else 
		$out.mismatched+=1
		If ($out.samples.length<$limit)
			$out.samples.push(New object("id"; $inv.ID; "stored"; $inv.total; "calc"; $calc))
		End if 
	End if 
End for each 

return $out
```

The agent runs it, pulls a few of the `samples` with `4d_get_entity` to see what they have in common, refines `Invoice_RecalcTotal`, and runs it again. Each pass shrinks the mismatch set. What is left at the end is the interesting part: either a rule the reconstruction still hasn't captured, or a bug in the original code. On one engagement, rebuilt invoice calculations were run against roughly 23,600 real invoices; the residual mismatches clustered on invoices with returns and turned out to be a cost bug in the legacy system, not in the reconstruction.

This is read-only work, which makes it the safest kind of probe — but it still runs with access to every record, so it still belongs on a copy.

### Developing new code

The same loop works forwards. The agent writes the new method, a probe that exercises it against real records, and iterates on the result. For code that writes, return the before-and-after so the agent can check the change without trusting the method's own report:

```4d
//%attributes = {"shared":true}
// PROBE_ApplyPricing — exposed as "probe_apply_pricing"
#DECLARE($orderID : Integer) : Object
var $order : cs.WorkOrderEntity
$order:=ds.WorkOrder.get($orderID)
If ($order=Null)
	return New object("errors"; New collection("no work order "+String($orderID)))
End if 
var $before : Real
$before:=$order.price
Pricing_Apply($order)  // the method under development
return New object("id"; $orderID; "before"; $before; "after"; $order.price; "saved"; $order.save().success)
```

Then `4d_get_entity("WorkOrder", <id>)` confirms the stored price matches `after`. Seeding a demo or test datafile is the same pattern at scale: a probe that creates records and returns `{created; skipped; errors}`.

### Code that runs in a form

Form code is the hardest to test from outside, because it is written to run with a form loaded. A probe can load the form itself and capture it as an image with `FORM SCREENSHOT`, which gives the agent something to look at.

What 4D's documentation establishes about this:

- `FORM SCREENSHOT(formPict)` captures the current page of a form that is executing **or was loaded with `FORM LOAD`** — the form doesn't need to be open in a window. The picture includes the objects' current field and variable values, subforms, and the whole form regardless of window size. This syntax **works only with input forms**.
- `FORM SCREENSHOT({aTable;} formName; formPict {; pageNum})` captures a form *as it appears in the Form editor* — the design, not live values. It works for table and project forms, page 1 by default.
- Web areas are not rendered in either syntax.
- When `FORM LOAD` is called outside a print job (offscreen), **form events are not executed** — `On Load` doesn't run — so a probe that wants the form populated has to set the form's data itself before the screenshot. Call `FORM UNLOAD` when done.
- `FORM SCREENSHOT` and `FORM LOAD` are **not thread-safe**, so they cannot run in a preemptive process. `call_method` runs in a web process. Per 4D's [preemptive web processes](https://developer.4d.com/docs/WebServer/preemptiveWeb) table, web processes are cooperative when the host runs interpreted, but in compiled mode they follow the web setting — and with scalable sessions they are preemptive. On a compiled host, do the form work in a cooperative process (a worker started with `CALL WORKER`, say) rather than in the method `call_method` invokes directly.

`call_method` returns JSON, not pictures, so the probe writes the image to disk and returns where it put it:

```4d
//%attributes = {"shared":true}
// PROBE_InvoiceForm — exposed as "probe_invoice_form"
#DECLARE($invoiceID : Integer) : Object
var $pict : Picture
var $path : Text
Form_SetUpInvoice($invoiceID)  // whatever the form's On Load would normally do
FORM LOAD([Invoice]; "Input")
FORM SCREENSHOT($pict)
FORM UNLOAD
$path:=Get 4D folder(Logs folder)+"probe_invoice_"+String($invoiceID)+".png"
WRITE PICTURE FILE($path; $pict; ".png")
return New object("id"; $invoiceID; "image"; $path)
```

An agent with file access to that machine opens the PNG and checks the layout and the values on it; the record behind it is still there to cross-check with `4d_get_entity`.

## Tokens & capabilities

Every request carries a Bearer token, which `MCP_Auth` resolves to a capability object:

```
{ token_id: Text; read: []Text | "*"; write: []Text | "*" }
```

- **`read`/`write`** are either the wildcard `"*"` (every dataclass the deployment config exposes) or an explicit list of dataclass names. An absent verb normalizes to no access.

**A capability covers data access only.** It says nothing about `call_method`: there is no `call` grant, and a token needs none. Which methods are reachable is settled entirely by `ALLOW_CALL_METHOD` + `METHOD_WHITELIST` (see [Exposing 4D Methods](#exposing-4d-methods)), and that answer is the same for every valid token. A refusal reads `CAP_DENIED: Method calls are disabled in server config` or `CAP_DENIED: Action not enabled in server config`. Both mean the config, never the caller.

### Where tokens live

In `MCP_Auth._loadTokens()`, hardcoded in the component. That is the only store.
The bearer string is the object key:

```4d
$t["SECRET_FULL"]:=New object(\
    "token_id"; "tok_full"; \
    "read";  New collection("Customer"; "Order"); \
    "write"; New collection("Order"))
```

There is no generation step, no expiry, no revocation short of editing this
method and rebuilding the component. It is a short list of shared API keys, not
session tokens, and it is meant to be read that way.

**This is deliberate.** The MCP endpoint is a large, obvious hole in the host
application. Wrapping its credentials in a table, a minting call, and a
lifecycle would make it *look* smaller than it is without making it smaller —
that machinery buys a sophisticated operator a little and everyone else nothing
but a false impression. The controls that actually matter here are blunt and
immediate:

- **Remove the component.** The host runs fine without it — the
  `COMPONENT LIST` guard in the startup snippet above means nothing breaks and
  nothing fails to compile.
- **Set `ENABLED` to `false`** in `4D-mcp-config.pref`. The component answers
  nothing from the next request onward. No restart, no redeploy.

Two consequences follow from tokens living in shared component source, and both
matter more than the store's shape:

- **Every host that installs this component gets the same bearer strings.**
  Never add a host-specific token to `_loadTokens()`.
- **The bearers that ship are demo fixtures, published in this repository.**
  `SECRET_STAR`, the one Half A sends by default, is a read/write wildcard over
  every exposed dataclass, and `ALLOW_READ` defaults to `true`. If you need the
  token to keep anyone out, replace these and set `FOURD_MCP_TOKEN` to match.

## Documentation

- **Wire contract (source of truth):** [`ai-context/mcp_data_wire_contract.md`](ai-context/mcp_data_wire_contract.md)
- **Half A details:** [`mcp-server/README.md`](mcp-server/README.md)
- **Half B details:** [`ai-context/README_halfB.md`](ai-context/README_halfB.md)
- **Design notes:** [`ai-context/design_notes_halfB.md`](ai-context/design_notes_halfB.md)
