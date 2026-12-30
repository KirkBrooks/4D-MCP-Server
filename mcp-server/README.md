# 4D Data MCP — Half A (external MCP server)

The MCP-facing half of the 4D Data MCP. A Node.js **stdio MCP server** that
exposes one tool per wire-contract action and forwards every call over HTTP to
Half B — the in-4D `POST /mcp` request handler. The wire contract is the source
of truth: `../ai-context/mcp_data_wire_contract.md` (v1).

```
MCP client (Claude Code / Desktop)
        │  stdio (MCP)
        ▼
  4d-data-mcp  (this package)
        │  POST /mcp — JSON envelope {v:1, action, params}, Bearer token
        ▼
  4D web server (Half B handler)
```

## What's here

| File | Role |
|------|------|
| `src/wire.ts` | Contract v1 types, error codes, `WireError` / `TransportError` |
| `src/client.ts` | `FourDClient` — envelope, auth header, response validation, error mapping |
| `src/server.ts` | `buildServer()` — the 7 MCP tools, all delegating to the client |
| `src/index.ts` | Entry point: env config (including the default token) → stdio transport |
| `test/fixture.ts` | Canned Half B stand-in (contract §5) for unit tests |
| `test/unit.test.ts` | 16 tests: envelope, full error taxonomy, tool layer over in-memory MCP, default token |
| `test/integration.test.ts` | 14 tests against a live Half B: discovery, query, CRUD round trip, call_method, gates |
| `test/stdio-smoke.ts` | Spawns `dist/index.js` over real stdio and calls a tool |

## Tools

| Tool | Wire action |
|------|-------------|
| `4d_get_schema_digest` | `get_schema_digest` — exposed dataclasses, the deployment's callable actions, and `host` (structure and data file names of the 4D that answered) |
| `4d_query_entities` | `query_entities` — ORDA filter with `:1` placeholders, offset paging (cap 80) |
| `4d_get_entity` | `get_entity` |
| `4d_create_entity` | `create_entity` |
| `4d_update_entity` | `update_entity` |
| `4d_delete_entity` | `delete_entity` |
| `4d_call_method` | `call_method` — whitelisted action names only |

Success results are the envelope's `data` as pretty-printed JSON
(`4d_query_entities` returns `{data, meta}` so the model can page). Contract
errors come back as `isError` tool results shaped `CODE: message`
(e.g. `CAP_DENIED: Access denied`); HTTP/parse failures as
`TRANSPORT: ...`. All enforcement is on the 4D side. This
server decides nothing about access.

## Configuration

| Env var | Default | Meaning |
|---------|---------|---------|
| `FOURD_MCP_URL` | `http://localhost:8044/mcp` | Half B endpoint |
| `FOURD_MCP_TOKEN` | `SECRET_STAR` | Bearer token. Only needed for a component built with different tokens |
| `FOURD_MCP_TIMEOUT_MS` | `30000` | Per-request timeout |

The host's `4D-mcp-config.pref` decides which tables, verbs and methods a client
can use. `SECRET_STAR` is Half B's wildcard token, so by default you get exactly
what that file allows. An empty `FOURD_MCP_TOKEN` counts as unset.

`npm run build` writes `dist/`, which is not in git. Rebuild after every pull,
then restart the MCP client so it starts the new process.

Claude Code registration:

```bash
npm run build
claude mcp add 4d-data \
  --env FOURD_MCP_URL=http://localhost:8044/mcp \
  -- node /path/to/mcp-server/dist/index.js
```

Or in a `mcpServers` JSON block (Claude Desktop etc.):

```json
{
  "mcpServers": {
    "4d-data": {
      "command": "node",
      "args": ["/path/to/mcp-server/dist/index.js"],
      "env": {
        "FOURD_MCP_URL": "http://localhost:8044/mcp"
      }
    }
  }
}
```

### Several 4D applications

Register one server per application, each with its own name and port:

```bash
claude mcp add 4d-filebox --env FOURD_MCP_URL=http://localhost:8044/mcp -- node /path/to/mcp-server/dist/index.js
claude mcp add 4d-orders  --env FOURD_MCP_URL=http://localhost:8045/mcp -- node /path/to/mcp-server/dist/index.js
```

Every host accepts the same tokens, so a wrong port still gets a valid answer,
from the wrong database. Check `host` in `4d_get_schema_digest`.

### When a call fails

| Result | Cause |
|--------|-------|
| `AUTH_DENIED: Missing or invalid token` | The component doesn't know the token. Check `FOURD_MCP_TOKEN` in the registration in use. Claude Code prefers a project's `.mcp.json` over your user-level entry of the same name; `claude mcp get 4d-data` shows which one applies. |
| `CAP_DENIED: HTTPS is required` | `REQUIRE_HTTPS` is `true`, the shipped default. Set it to `false` in the host's config for plain HTTP on your own machine. |
| `CAP_DENIED: Access denied` | The config doesn't expose the table, or the token doesn't cover it. |
| `CAP_DENIED: Read` / `Write` / `Delete access is disabled in server config` | That verb is off in the host's config. |
| `CAP_DENIED: Action not enabled in server config` | `ALLOW_CALL_METHOD` is off, or the method isn't in `METHOD_WHITELIST`. |
| `TRANSPORT: ...` | Nothing answered on that URL, or the reply wasn't a contract envelope. |

## Tests

```bash
npm install
npm test                    # unit — no 4D needed (canned fixture server)

# integration — needs a live Half B (see ../4d-mcp-server/test/start_server.sh)
FOURD_MCP_URL=http://localhost:8044/mcp FOURD_MCP_TOKEN=SECRET_FULL \
  npm run test:integration

# real-stdio smoke test
npm run build
FOURD_MCP_URL=http://localhost:8044/mcp FOURD_MCP_TOKEN=SECRET_FULL \
  npx tsx test/stdio-smoke.ts
```

The integration suite assumes the fixture datastore (`Customer`/`Order`), the
`SECRET_FULL` token (read Customer+Order, write Order), and the three fixture
actions `ping`/`order_count`/`echo_upper` in Half B's `METHOD_WHITELIST` —
callable by any valid token, since tokens carry no per-method grant. It
creates, updates, and deletes its own Order row and cleans up after itself.
