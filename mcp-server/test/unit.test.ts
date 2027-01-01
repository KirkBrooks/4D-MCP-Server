/**
 * Unit suite — exercises Half A against the canned fixture server (no 4D).
 *   node --test --import tsx test/unit.test.ts
 */
import assert from "node:assert/strict";
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { createServer } from "node:net";
import type { AddressInfo } from "node:net";
import { tmpdir } from "node:os";
import { join, relative } from "node:path";
import { after, before, beforeEach, describe, it } from "node:test";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StdioClientTransport } from "@modelcontextprotocol/sdk/client/stdio.js";
import { InMemoryTransport } from "@modelcontextprotocol/sdk/inMemory.js";
import { FourDClient } from "../src/client.js";
import { endpointFromEnv } from "../src/endpoint.js";
import { buildServer } from "../src/server.js";
import { TransportError, WireError } from "../src/wire.js";
import { FIXTURE_TOKEN, startFixture, type FixtureServer } from "./fixture.js";

let fixture: FixtureServer;

before(async () => {
  fixture = await startFixture();
});
after(async () => {
  await fixture.close();
});
beforeEach(() => {
  fixture.reset();
});

function makeClient(overrides: Partial<{ url: string; token: string }> = {}) {
  return new FourDClient({
    url: overrides.url ?? fixture.url,
    token: overrides.token ?? FIXTURE_TOKEN,
    timeoutMs: 2000,
  });
}

describe("FourDClient envelope", () => {
  it("sends a v1 envelope with Bearer auth and JSON content type", async () => {
    const client = makeClient();
    await client.queryEntities({ dataclass: "Customer", limit: 10 });

    assert.equal(fixture.requests.length, 1);
    const req = fixture.requests[0];
    assert.equal(req.authorization, `Bearer ${FIXTURE_TOKEN}`);
    assert.match(req.contentType ?? "", /^application\/json/);
    assert.deepEqual(req.body, {
      v: 1,
      action: "query_entities",
      params: { dataclass: "Customer", limit: 10 },
    });
  });

  it("defaults params to an empty object", async () => {
    await makeClient().getSchemaDigest();
    assert.deepEqual(fixture.requests[0].body.params, {});
  });

  it("returns data and meta from a success envelope", async () => {
    const res = await makeClient().queryEntities({ dataclass: "Customer" });
    assert.deepEqual(res.data, [{ ID: 1, name: "Acme Co", email: "a@acme.test" }]);
    assert.equal((res.meta as Record<string, unknown>).total, 1);
  });
});

describe("FourDClient error mapping", () => {
  it("maps {ok:false} envelopes to WireError with the contract code", async () => {
    const client = makeClient({ token: "WRONG" });
    await assert.rejects(
      client.getSchemaDigest(),
      (err: unknown) => err instanceof WireError && err.code === "AUTH_DENIED",
    );
  });

  it("maps every contract error code", async () => {
    for (const [code, status] of [
      ["BAD_VERSION", 400],
      ["UNKNOWN_ACTION", 400],
      ["BAD_PARAMS", 400],
      ["CAP_DENIED", 403],
      ["NOT_FOUND", 404],
      ["QUERY_ERROR", 422],
      ["RATE_LIMITED", 429],
      ["INTERNAL", 500],
    ] as const) {
      fixture.respond("get_entity", status, {
        v: 1,
        ok: false,
        error: { code, message: `msg for ${code}` },
      });
      await assert.rejects(
        makeClient().getEntity({ dataclass: "Customer", key: 1 }),
        (err: unknown) =>
          err instanceof WireError && err.code === code && err.message === `msg for ${code}`,
      );
    }
  });

  it("throws TransportError on a non-JSON body", async () => {
    fixture.respond("get_entity", 502, "<html>bad gateway</html>");
    await assert.rejects(
      makeClient().getEntity({ dataclass: "Customer", key: 1 }),
      TransportError,
    );
  });

  it("throws TransportError on a wire-version mismatch", async () => {
    fixture.respond("get_entity", 200, { v: 2, ok: true, data: {} });
    await assert.rejects(
      makeClient().getEntity({ dataclass: "Customer", key: 1 }),
      (err: unknown) => err instanceof TransportError && /wire version 2/.test(err.message),
    );
  });

  it("throws TransportError on a malformed error envelope", async () => {
    fixture.respond("get_entity", 400, { v: 1, ok: false, error: { code: "NOT_A_CODE" } });
    await assert.rejects(
      makeClient().getEntity({ dataclass: "Customer", key: 1 }),
      TransportError,
    );
  });

  it("throws TransportError when the host is unreachable", async () => {
    const client = makeClient({ url: "http://127.0.0.1:1/mcp" });
    await assert.rejects(client.getSchemaDigest(), TransportError);
  });
});

describe("MCP tool layer", () => {
  async function connectedPair() {
    const server = buildServer(makeClient());
    const client = new Client({ name: "test-client", version: "0.0.0" });
    const [clientTransport, serverTransport] = InMemoryTransport.createLinkedPair();
    await Promise.all([server.connect(serverTransport), client.connect(clientTransport)]);
    return { server, client };
  }

  function resultText(result: { content?: unknown }): string {
    const content = result.content as Array<{ type: string; text: string }>;
    return content[0]?.text ?? "";
  }

  it("registers one tool per wire action", async () => {
    const { client, server } = await connectedPair();
    const { tools } = await client.listTools();
    assert.deepEqual(
      tools.map((t) => t.name).sort(),
      [
        "4d_call_method",
        "4d_create_entity",
        "4d_delete_entity",
        "4d_get_entity",
        "4d_get_schema_digest",
        "4d_query_entities",
        "4d_update_entity",
      ],
    );
    await client.close();
    await server.close();
  });

  it("returns schema digest data as JSON text", async () => {
    const { client, server } = await connectedPair();
    const result = await client.callTool({ name: "4d_get_schema_digest", arguments: {} });
    const parsed = JSON.parse(resultText(result));
    assert.equal(parsed.dataclasses[0].name, "Customer");
    assert.equal(parsed.callable_actions[0].name, "order_count");
    assert.equal(parsed.host.structure, "Shop");
    await client.close();
    await server.close();
  });

  it("query tool wraps data with meta for pagination", async () => {
    const { client, server } = await connectedPair();
    const result = await client.callTool({
      name: "4d_query_entities",
      arguments: { dataclass: "Customer", filter: "name = :1", params: ["Acme*"] },
    });
    const parsed = JSON.parse(resultText(result));
    assert.equal(parsed.meta.total, 1);
    assert.equal(parsed.data[0].name, "Acme Co");
    // and the wire request carried the filter through unchanged
    const wire = fixture.requests.at(-1)!;
    assert.equal((wire.body.params as Record<string, unknown>).filter, "name = :1");
    await client.close();
    await server.close();
  });

  it("surfaces wire errors as isError results with the contract code", async () => {
    fixture.respond("delete_entity", 403, {
      v: 1,
      ok: false,
      error: { code: "CAP_DENIED", message: "token cannot write Customer" },
    });
    const { client, server } = await connectedPair();
    const result = await client.callTool({
      name: "4d_delete_entity",
      arguments: { dataclass: "Customer", key: 1 },
    });
    assert.equal(result.isError, true);
    assert.equal(resultText(result), "CAP_DENIED: token cannot write Customer");
    await client.close();
    await server.close();
  });

  it("surfaces transport failures as isError results", async () => {
    const server = buildServer(makeClient({ url: "http://127.0.0.1:1/mcp" }));
    const client = new Client({ name: "test-client", version: "0.0.0" });
    const [ct, st] = InMemoryTransport.createLinkedPair();
    await Promise.all([server.connect(st), client.connect(ct)]);
    const result = await client.callTool({ name: "4d_get_schema_digest", arguments: {} });
    assert.equal(result.isError, true);
    assert.match(resultText(result), /^TRANSPORT: /);
    await client.close();
    await server.close();
  });
});

describe("endpoint from environment", () => {
  let dir: string;
  let count = 0;

  before(async () => {
    dir = await mkdtemp(join(tmpdir(), "4d-mcp-test-"));
  });
  after(async () => {
    await rm(dir, { recursive: true, force: true });
  });

  async function configFile(content: string): Promise<string> {
    const path = join(dir, `config-${++count}.pref`);
    await writeFile(path, content);
    return path;
  }

  function pref(port: unknown): string {
    return JSON.stringify({ HTTP_PORT: { comment: "port", value: port } });
  }

  /** A client over the environment whose fetch only records the URL. */
  function recordingClient(env: NodeJS.ProcessEnv) {
    const urls: string[] = [];
    const client = new FourDClient({
      url: endpointFromEnv(env).resolve,
      token: FIXTURE_TOKEN,
      fetchImpl: async (input) => {
        urls.push(String(input));
        return new Response(JSON.stringify({ v: 1, ok: true, data: {} }));
      },
    });
    return { client, urls };
  }

  async function assertConfigError(env: NodeJS.ProcessEnv, ...expected: string[]) {
    const { client, urls } = recordingClient(env);
    await assert.rejects(client.getSchemaDigest(), (err: unknown) => {
      assert.ok(err instanceof TransportError);
      for (const part of expected) {
        assert.ok(err.message.includes(part), `'${part}' not in: ${err.message}`);
      }
      return true;
    });
    assert.deepEqual(urls, [], "no request should have been made");
  }

  it("prefers FOURD_MCP_URL, and says so when FOURD_MCP_CONFIG is also set", async () => {
    const path = await configFile(pref(5001));
    const { resolve, notice } = endpointFromEnv({
      FOURD_MCP_URL: "https://remote.test/mcp",
      FOURD_MCP_CONFIG: path,
    });
    const endpoint = await resolve();
    assert.equal(endpoint.url, "https://remote.test/mcp");
    assert.equal(endpoint.source, "FOURD_MCP_URL");
    assert.match(notice ?? "", /both set; FOURD_MCP_URL wins and FOURD_MCP_CONFIG is ignored/);
  });

  it("uses FOURD_MCP_CONFIG when FOURD_MCP_URL is unset or blank", async () => {
    const path = await configFile(pref(5001));
    for (const url of [undefined, "", "  "]) {
      const { resolve, notice } = endpointFromEnv({ FOURD_MCP_URL: url, FOURD_MCP_CONFIG: path });
      const endpoint = await resolve();
      assert.equal(endpoint.url, "http://localhost:5001/mcp");
      assert.equal(endpoint.source, `HTTP_PORT in ${path} (FOURD_MCP_CONFIG)`);
      assert.equal(notice, undefined);
    }
  });

  it("falls back to the default when neither is set", async () => {
    const { resolve, notice } = endpointFromEnv({});
    const endpoint = await resolve();
    assert.equal(endpoint.url, "http://localhost:8044/mcp");
    assert.match(endpoint.source, /built-in default, because neither/);
    assert.equal(notice, undefined);
  });

  it("accepts a UTF-8 BOM", async () => {
    const path = await configFile(`\uFEFF${pref(5002)}`);
    const endpoint = await endpointFromEnv({ FOURD_MCP_CONFIG: path }).resolve();
    assert.equal(endpoint.url, "http://localhost:5002/mcp");
  });

  it("follows a port change between requests on one client", async () => {
    const path = await configFile(pref(5003));
    const { client, urls } = recordingClient({ FOURD_MCP_CONFIG: path });
    await client.getSchemaDigest();
    await writeFile(path, pref(5004));
    await client.getSchemaDigest();
    assert.deepEqual(urls, ["http://localhost:5003/mcp", "http://localhost:5004/mcp"]);
  });

  it("names a missing file by its absolute path", async () => {
    const path = join(dir, "absent.pref");
    await assertConfigError(
      { FOURD_MCP_CONFIG: relative(process.cwd(), path) },
      path,
      "does not exist",
    );
  });

  it("reports a file that cannot be read", async () => {
    await assertConfigError({ FOURD_MCP_CONFIG: dir }, dir, "cannot be read");
  });

  it("reports malformed content", async () => {
    for (const [content, reason] of [
      ["{ not json", "is not valid JSON"],
      ["[1]", "does not hold a JSON object"],
      ["{}", "has no HTTP_PORT setting"],
      [JSON.stringify({ HTTP_PORT: { comment: "port" } }), "has no HTTP_PORT setting"],
    ]) {
      const path = await configFile(content);
      await assertConfigError({ FOURD_MCP_CONFIG: path }, path, reason);
    }
  });

  it("rejects bad ports, showing the value", async () => {
    for (const [port, shown] of [
      ["1701", '"1701"'],
      [17.5, "17.5"],
      [70000, "70000"],
    ] as const) {
      const path = await configFile(pref(port));
      await assertConfigError(
        { FOURD_MCP_CONFIG: path },
        path,
        `invalid HTTP_PORT: ${shown}`,
      );
    }
  });

  it("explains port 0", async () => {
    const path = await configFile(pref(0));
    await assertConfigError(
      { FOURD_MCP_CONFIG: path },
      path,
      "HTTP_PORT 0",
      "host's web server serves /mcp",
      "Set FOURD_MCP_URL",
    );
  });

  it("does not fall back when FOURD_MCP_CONFIG is blank", async () => {
    await assertConfigError({ FOURD_MCP_CONFIG: " " }, "FOURD_MCP_CONFIG is set but empty");
  });

  it("says where the URL came from when the connection fails", async () => {
    // a port that was free a moment ago, so nothing is listening on it
    const probe = createServer();
    await new Promise<void>((done) => probe.listen(0, "127.0.0.1", done));
    const { port } = probe.address() as AddressInfo;
    await new Promise<void>((done) => probe.close(() => done()));

    const path = await configFile(pref(port));
    const { resolve } = endpointFromEnv({ FOURD_MCP_CONFIG: path });
    const client = new FourDClient({ url: resolve, token: FIXTURE_TOKEN, timeoutMs: 2000 });
    await assert.rejects(client.getSchemaDigest(), {
      name: "TransportError",
      message:
        `POST http://localhost:${port}/mcp failed: fetch failed (ECONNREFUSED). ` +
        `URL from HTTP_PORT in ${path} (FOURD_MCP_CONFIG). ` +
        "Check that 4D is running and has been restarted since HTTP_PORT was last changed " +
        "(4D reads it only at startup).",
    });
  });

  it("says where the URL came from on a non-JSON body", async () => {
    const client = new FourDClient({
      url: endpointFromEnv({ FOURD_MCP_URL: "http://other.test/mcp" }).resolve,
      token: FIXTURE_TOKEN,
      fetchImpl: async () => new Response("<html></html>", { status: 404 }),
    });
    await assert.rejects(
      client.getSchemaDigest(),
      /HTTP 404 with a non-JSON body\. URL from FOURD_MCP_URL\. Check that 4D is running/,
    );
  });

  it("surfaces a config error as an isError tool result", async () => {
    const path = join(dir, "absent.pref");
    const server = buildServer(recordingClient({ FOURD_MCP_CONFIG: path }).client);
    const client = new Client({ name: "test-client", version: "0.0.0" });
    const [ct, st] = InMemoryTransport.createLinkedPair();
    await Promise.all([server.connect(st), client.connect(ct)]);
    const result = await client.callTool({ name: "4d_get_schema_digest", arguments: {} });
    const content = result.content as Array<{ text: string }>;
    assert.equal(result.isError, true);
    assert.match(content[0].text, /^TRANSPORT: /);
    assert.ok(content[0].text.includes(path));
    await client.close();
    await server.close();
  });
});

describe("entry point token", () => {
  // Spawns src/index.ts as an MCP client would and reports the bearer it sends.
  async function bearerSent(env: Record<string, string>) {
    const client = new Client({ name: "entry-test", version: "0.0.0" });
    await client.connect(
      new StdioClientTransport({
        command: process.execPath,
        args: ["--import", "tsx", "src/index.ts"],
        env: { PATH: process.env.PATH ?? "", FOURD_MCP_URL: fixture.url, ...env },
        stderr: "ignore",
      }),
    );
    await client.callTool({ name: "4d_get_schema_digest", arguments: {} });
    await client.close();
    return fixture.requests[0].authorization;
  }

  it("defaults to the wildcard when FOURD_MCP_TOKEN is unset or empty", async () => {
    assert.equal(await bearerSent({}), "Bearer SECRET_STAR");
    fixture.reset();
    assert.equal(await bearerSent({ FOURD_MCP_TOKEN: "" }), "Bearer SECRET_STAR");
  });

  it("uses FOURD_MCP_TOKEN when set", async () => {
    assert.equal(await bearerSent({ FOURD_MCP_TOKEN: FIXTURE_TOKEN }), `Bearer ${FIXTURE_TOKEN}`);
  });
});
