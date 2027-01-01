/**
 * Where the 4D endpoint is. Either a fixed URL from the environment, or the
 * HTTP_PORT recorded in the 4D-side `4D-mcp-config.pref`, so that the port is
 * set in one place only.
 */
import { readFile } from "node:fs/promises";
import { resolve as resolvePath } from "node:path";
import { TransportError } from "./wire.js";

const DEFAULT_URL = "http://localhost:8044/mcp";

export interface Endpoint {
  url: string;
  /** Where the URL came from, for messages. */
  source: string;
  /** What to check when the URL cannot be reached. */
  hint: string;
}

export type EndpointResolver = () => Promise<Endpoint>;

const FIXED_URL_HINT =
  "Check that 4D is running and that HTTP_PORT in its 4D-mcp-config.pref matches this URL's port.";

const CONFIG_HINT =
  "Check that 4D is running and has been restarted since HTTP_PORT was last changed " +
  "(4D reads it only at startup).";

/**
 * Precedence: FOURD_MCP_URL, then FOURD_MCP_CONFIG, then the built-in default.
 * `notice` is something the user should be told at startup.
 */
export function endpointFromEnv(env: NodeJS.ProcessEnv): {
  resolve: EndpointResolver;
  notice?: string;
} {
  const url = env.FOURD_MCP_URL;
  const configPath = env.FOURD_MCP_CONFIG;

  if (url?.trim()) {
    const endpoint = { url, source: "FOURD_MCP_URL", hint: FIXED_URL_HINT };
    return {
      resolve: async () => endpoint,
      notice: configPath?.trim()
        ? "FOURD_MCP_URL and FOURD_MCP_CONFIG are both set; FOURD_MCP_URL wins and FOURD_MCP_CONFIG is ignored"
        : undefined,
    };
  }

  if (configPath !== undefined) {
    return { resolve: () => endpointFromConfig(configPath) };
  }

  const endpoint = {
    url: DEFAULT_URL,
    source: "the built-in default, because neither FOURD_MCP_URL nor FOURD_MCP_CONFIG is set",
    hint: FIXED_URL_HINT,
  };
  return { resolve: async () => endpoint };
}

/**
 * Read on every call, so that a port change needs no reconnect. Never falls
 * back to the default URL: that could reach a different database.
 */
async function endpointFromConfig(configPath: string): Promise<Endpoint> {
  if (!configPath.trim()) {
    throw new TransportError("FOURD_MCP_CONFIG is set but empty; set it to the path of 4D-mcp-config.pref");
  }

  const path = resolvePath(configPath);
  const fail = (reason: string) => new TransportError(`config file ${path} (FOURD_MCP_CONFIG) ${reason}`);

  let text: string;
  try {
    text = await readFile(path, "utf8");
  } catch (err) {
    const error = err as NodeJS.ErrnoException;
    throw fail(error.code === "ENOENT" ? "does not exist" : `cannot be read: ${error.message}`);
  }

  let config: unknown;
  try {
    config = JSON.parse(text.replace(/^\uFEFF/, ""));
  } catch (err) {
    throw fail(`is not valid JSON: ${(err as Error).message}`);
  }
  if (!isObject(config)) {
    throw fail("does not hold a JSON object at the top level");
  }

  const setting = config.HTTP_PORT;
  if (!isObject(setting) || !("value" in setting)) {
    throw fail("has no HTTP_PORT setting with a 'value'");
  }

  const port = setting.value;
  if (typeof port !== "number" || !Number.isInteger(port) || port > 65535) {
    const shown = typeof port === "number" ? String(port) : JSON.stringify(port);
    throw fail(`has an invalid HTTP_PORT: ${shown} (expected a whole number no greater than 65535)`);
  }
  if (port <= 0) {
    throw fail(
      `has HTTP_PORT ${port}: the 4D component starts no web server of its own, and the host's ` +
        "web server serves /mcp instead. Set FOURD_MCP_URL to the host's /mcp URL",
    );
  }

  return {
    url: `http://localhost:${port}/mcp`,
    source: `HTTP_PORT in ${path} (FOURD_MCP_CONFIG)`,
    hint: CONFIG_HINT,
  };
}

function isObject(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}
