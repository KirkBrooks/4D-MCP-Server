#!/usr/bin/env node
/**
 * 4D Data MCP — Half A entry point.
 *
 * Env:
 *   FOURD_MCP_URL    endpoint URL; wins over FOURD_MCP_CONFIG (needed for a
 *                    remote host or HTTPS)
 *   FOURD_MCP_CONFIG path to the 4D side's 4D-mcp-config.pref; the URL is
 *                    http://localhost:<HTTP_PORT>/mcp, re-read on every request
 *                    (with neither set: http://localhost:8044/mcp)
 *   FOURD_MCP_TOKEN  Bearer token (default SECRET_STAR; see below)
 *   FOURD_MCP_TIMEOUT_MS  per-request timeout (default 30000)
 */
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { FourDClient } from "./client.js";
import { endpointFromEnv } from "./endpoint.js";
import { buildServer } from "./server.js";

const { resolve, notice } = endpointFromEnv(process.env);
// Access is decided by the host's 4D-mcp-config.pref, not by the token.
// SECRET_STAR is Half B's wildcard: whatever that config allows, no more.
// Set FOURD_MCP_TOKEN only for a component built with different tokens.
const token = process.env.FOURD_MCP_TOKEN || "SECRET_STAR";
const timeoutMs = Number(process.env.FOURD_MCP_TIMEOUT_MS ?? "30000");

if (!Number.isFinite(timeoutMs) || timeoutMs <= 0) {
  console.error("4d-data-mcp: FOURD_MCP_TIMEOUT_MS must be a positive number");
  process.exit(1);
}

if (notice) {
  console.error(`4d-data-mcp: ${notice}`);
}

const client = new FourDClient({ url: resolve, token, timeoutMs });
const server = buildServer(client);

const transport = new StdioServerTransport();
await server.connect(transport);
// Resolved here for display only: a config error must not stop the server, as
// each tool call reports it and the file may be corrected meanwhile.
try {
  const { url, source } = await resolve();
  console.error(`4d-data-mcp: serving MCP over stdio, forwarding to ${url} (URL from ${source})`);
} catch (err) {
  console.error(`4d-data-mcp: ${err instanceof Error ? err.message : String(err)}`);
  console.error("4d-data-mcp: serving MCP over stdio; tool calls will fail until this is corrected");
}
