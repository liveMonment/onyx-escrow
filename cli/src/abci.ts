import type {
  AbciQueryResponse,
  BountyFilter,
  BountyListResponse,
  BountyRecord,
  McpToolResult,
  NodeStatusSummary,
  OpenMilestonesResponse,
  ProtocolStats,
  RenderQueryResponse,
} from "./types.js";

export const DEFAULT_ONYX_RPC = "https://rpc.onyx.testnets.gno.land:443";
export const DEFAULT_CHAIN_ID = "onyx-1";
export const DEFAULT_REALM_PATH = "gno.land/r/onyxescrow/vault";

const ALLOWED_FILTERS = new Set<BountyFilter>([
  "all",
  "open",
  "active",
  "disputed",
  "completed",
]);

export type FetchLike = (
  input: string | URL,
  init?: RequestInit,
) => Promise<Response>;

export class AbciRpcError extends Error {
  public readonly code: string;
  public readonly details?: unknown;

  constructor(code: string, message: string, details?: unknown) {
    super(message);
    this.name = "AbciRpcError";
    this.code = code;
    this.details = details;
  }
}

interface RawAbciResponseEnvelope {
  jsonrpc?: string;
  id?: string | number;
  error?: { code?: number; message?: string; data?: unknown };
  result?: {
    response?: {
      ResponseBase?: {
        Error?: { "@type"?: string } | Record<string, unknown> | null;
        Data?: string | null;
        Log?: string;
        Info?: string;
      };
      Height?: string | number;
    };
  };
}

interface RawStatusEnvelope {
  result?: {
    node_info?: {
      network?: string;
      moniker?: string;
      version?: string;
    };
    sync_info?: {
      latest_block_height?: string | number;
      latest_block_time?: string;
    };
  };
}

/**
 * Decodes a GnoVM `vm/qeval` string return literal of the form:
 *   `("<go-escaped-string>" string)`
 *
 * Verified live against Onyx Testnet (`onyx-1`, Gno v1.8.1).
 */
export function decodeQevalStringResult(raw: string): string {
  const trimmed = raw.trim();
  const suffix = " string)";
  if (!trimmed.startsWith('("') || !trimmed.endsWith(suffix)) {
    throw new AbciRpcError(
      "INVALID_QEVAL_RESULT",
      `Expected vm/qeval string tuple ("..." string), received: ${trimmed.slice(0, 120)}`,
    );
  }

  // Extract the Go-quoted string literal including outer quotes.
  const quotedLiteral = trimmed.slice(1, trimmed.length - suffix.length);
  if (!quotedLiteral.startsWith('"') || !quotedLiteral.endsWith('"')) {
    throw new AbciRpcError(
      "INVALID_QEVAL_RESULT",
      "Malformed quoted literal inside vm/qeval response",
    );
  }

  try {
    // Go double-quoted string escapes produced by GnoVM match JSON string escapes
    // (\n, \r, \t, \", \\, \uXXXX). Normalize any Go \xHH escapes if present.
    const jsonSafe = quotedLiteral.replace(
      /\\x([0-9a-fA-F]{2})/g,
      (_, hex: string) => `\\u00${hex}`,
    );
    const parsed: unknown = JSON.parse(jsonSafe);
    if (typeof parsed !== "string") {
      throw new Error("Parsed value is not a string");
    }
    return parsed;
  } catch (err) {
    throw new AbciRpcError(
      "DECODE_QEVAL_FAILED",
      `Failed to unescape vm/qeval string payload: ${err instanceof Error ? err.message : String(err)}`,
    );
  }
}

export function validateRealmPath(realmPath: string): string {
  const trimmed = realmPath.trim();
  if (!/^[a-z0-9.-]+\/r\/[a-z0-9_./-]+$/i.test(trimmed)) {
    throw new AbciRpcError(
      "INVALID_REALM_PATH",
      `Invalid realm package path: ${realmPath}`,
    );
  }
  return trimmed;
}

export function validateBountyFilter(filter: string): BountyFilter {
  const normalized = filter.trim().toLowerCase() as BountyFilter;
  if (!ALLOWED_FILTERS.has(normalized)) {
    throw new AbciRpcError(
      "INVALID_FILTER",
      `Unsupported status filter "${filter}". Expected one of: all, open, active, disputed, completed`,
    );
  }
  return normalized;
}

export async function queryAbci(
  rpcUrl: string,
  abciPath: "vm/qrender" | "vm/qeval" | "vm/qfile",
  queryData: string,
  fetchImpl: FetchLike = fetch,
  timeoutMs = 10_000,
): Promise<AbciQueryResponse> {
  const encodedData = Buffer.from(queryData, "utf8").toString("base64");
  const payload = JSON.stringify({
    jsonrpc: "2.0",
    id: "onyxescrow-cli",
    method: "abci_query",
    params: {
      path: abciPath,
      data: encodedData,
    },
  });

  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);

  let resp: Response;
  try {
    resp = await fetchImpl(rpcUrl, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: payload,
      signal: controller.signal,
    });
  } catch (err) {
    throw new AbciRpcError(
      "NETWORK_ERROR",
      `ABCI request to ${rpcUrl} failed: ${err instanceof Error ? err.message : String(err)}`,
    );
  } finally {
    clearTimeout(timer);
  }

  if (!resp.ok) {
    throw new AbciRpcError(
      "HTTP_ERROR",
      `RPC endpoint returned HTTP ${resp.status} ${resp.statusText}`,
    );
  }

  const body = (await resp.json()) as RawAbciResponseEnvelope;
  if (body.error) {
    throw new AbciRpcError(
      "JSONRPC_ERROR",
      body.error.message ?? "JSON-RPC error",
      body.error,
    );
  }

  const abciResp = body.result?.response;
  const base = abciResp?.ResponseBase;
  if (!abciResp || !base) {
    throw new AbciRpcError(
      "MALFORMED_RESPONSE",
      "Missing result.response.ResponseBase in ABCI response",
      body,
    );
  }

  if (base.Error) {
    const errType =
      typeof base.Error["@type"] === "string"
        ? base.Error["@type"]
        : "ABCI_ERROR";
    const firstLogLine = (base.Log ?? "").split("\n").slice(0, 4).join(" | ");
    throw new AbciRpcError(
      errType,
      `ABCI query (${abciPath}) failed with ${errType}${firstLogLine ? `: ${firstLogLine}` : ""}`,
      base.Error,
    );
  }

  const decoded = base.Data
    ? Buffer.from(base.Data, "base64").toString("utf8")
    : "";
  const height = Number(abciResp.Height ?? 0);

  return {
    height: Number.isFinite(height) ? height : 0,
    data: decoded,
    info: base.Info ?? "",
    log: base.Log ?? "",
  };
}

export async function getNodeStatus(
  rpcUrl: string = DEFAULT_ONYX_RPC,
  fetchImpl: FetchLike = fetch,
  timeoutMs = 10_000,
): Promise<NodeStatusSummary> {
  const statusUrl = rpcUrl.replace(/\/+$/, "") + "/status";
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);

  let resp: Response;
  try {
    resp = await fetchImpl(statusUrl, {
      method: "GET",
      signal: controller.signal,
    });
  } catch (err) {
    throw new AbciRpcError(
      "NETWORK_ERROR",
      `Status request to ${statusUrl} failed: ${err instanceof Error ? err.message : String(err)}`,
    );
  } finally {
    clearTimeout(timer);
  }

  if (!resp.ok) {
    throw new AbciRpcError(
      "HTTP_ERROR",
      `Status endpoint returned HTTP ${resp.status} ${resp.statusText}`,
    );
  }

  const body = (await resp.json()) as RawStatusEnvelope;
  const node = body.result?.node_info;
  const sync = body.result?.sync_info;
  if (!node || !sync) {
    throw new AbciRpcError(
      "MALFORMED_RESPONSE",
      "Missing node_info or sync_info in /status response",
      body,
    );
  }

  return {
    network: node.network ?? "unknown",
    moniker: node.moniker ?? "unknown",
    version: node.version ?? "unknown",
    latestBlockHeight: Number(sync.latest_block_height ?? 0),
    latestBlockTime: sync.latest_block_time ?? "",
  };
}

export interface InspectorOptions {
  rpcUrl?: string;
  realmPath?: string;
  chainId?: string;
  fetchImpl?: FetchLike;
  timeoutMs?: number;
}

/**
 * Zero-gas, strictly read-only client for inspecting OnyxEscrow realm state
 * over Tendermint/TM2 JSON-RPC ABCI queries (`vm/qeval` and `vm/qrender`).
 */
export class OnyxEscrowInspector {
  public readonly rpcUrl: string;
  public readonly realmPath: string;
  public readonly chainId: string;
  private readonly fetchImpl: FetchLike;
  private readonly timeoutMs: number;

  constructor(opts: InspectorOptions = {}) {
    this.rpcUrl = opts.rpcUrl ?? DEFAULT_ONYX_RPC;
    this.realmPath = validateRealmPath(opts.realmPath ?? DEFAULT_REALM_PATH);
    this.chainId = opts.chainId ?? DEFAULT_CHAIN_ID;
    this.fetchImpl = opts.fetchImpl ?? fetch;
    this.timeoutMs = opts.timeoutMs ?? 10_000;
  }

  async queryEvalJSON<T>(expr: string): Promise<T> {
    const res = await queryAbci(
      this.rpcUrl,
      "vm/qeval",
      `${this.realmPath}.${expr}`,
      this.fetchImpl,
      this.timeoutMs,
    );
    const jsonStr = decodeQevalStringResult(res.data);
    try {
      return JSON.parse(jsonStr) as T;
    } catch (err) {
      throw new AbciRpcError(
        "INVALID_JSON_PAYLOAD",
        `Realm returned invalid JSON for ${expr}: ${err instanceof Error ? err.message : String(err)}`,
      );
    }
  }

  async getStats(): Promise<ProtocolStats> {
    return this.queryEvalJSON<ProtocolStats>("GetStatsJSON()");
  }

  async listBounties(
    opts: { filter?: BountyFilter; offset?: number; limit?: number } = {},
  ): Promise<BountyListResponse> {
    const filter = validateBountyFilter(opts.filter ?? "all");
    const offset = Math.max(0, Math.trunc(opts.offset ?? 0));
    const limit = Math.min(100, Math.max(1, Math.trunc(opts.limit ?? 50)));
    return this.queryEvalJSON<BountyListResponse>(
      `ListBountiesJSON("${filter}", ${offset}, ${limit})`,
    );
  }

  async getOpenMilestones(limit = 50): Promise<OpenMilestonesResponse> {
    const safeLimit = Math.min(100, Math.max(1, Math.trunc(limit)));
    return this.queryEvalJSON<OpenMilestonesResponse>(
      `GetOpenMilestonesJSON(${safeLimit})`,
    );
  }

  async getBounty(id: number): Promise<BountyRecord | null> {
    if (!Number.isInteger(id) || id <= 0) {
      throw new AbciRpcError(
        "INVALID_BOUNTY_ID",
        `Bounty ID must be a positive integer, got: ${id}`,
      );
    }
    const raw = await this.queryEvalJSON<BountyRecord | { error: string }>(
      `GetBountyJSON(${id})`,
    );
    if ("error" in raw && raw.error === "not_found") {
      return null;
    }
    return raw as BountyRecord;
  }

  async render(renderPath = ""): Promise<RenderQueryResponse> {
    const cleanPath = renderPath.replace(/^\/+/, "");
    const res = await queryAbci(
      this.rpcUrl,
      "vm/qrender",
      `${this.realmPath}:${cleanPath}`,
      this.fetchImpl,
      this.timeoutMs,
    );
    return {
      realmPath: this.realmPath,
      renderPath: cleanPath,
      height: res.height,
      markdown: res.data,
    };
  }

  async getNodeStatus(): Promise<NodeStatusSummary> {
    return getNodeStatus(this.rpcUrl, this.fetchImpl, this.timeoutMs);
  }

  wrapMcpResult<T>(tool: string, data: T): McpToolResult<T> {
    return {
      isError: false,
      tool,
      content: [
        {
          type: "text",
          text: JSON.stringify(data, null, 2),
        },
      ],
      structuredContent: data,
      meta: {
        rpcUrl: this.rpcUrl,
        realmPath: this.realmPath,
        chainId: this.chainId,
        readOnly: true,
      },
    };
  }
}

export function getMcpToolManifest() {
  return {
    server: "onyxescrow-inspector",
    version: "1.0.0",
    readOnly: true,
    defaultNetwork: {
      chainId: DEFAULT_CHAIN_ID,
      rpcUrl: DEFAULT_ONYX_RPC,
      realmPath: DEFAULT_REALM_PATH,
    },
    tools: [
      {
        name: "onyxescrow_get_stats",
        description:
          "Read zero-gas protocol solvency, locked ugnot balance, and bounty counts from the OnyxEscrow realm via vm/qeval.",
        inputSchema: { type: "object", properties: {}, additionalProperties: false },
      },
      {
        name: "onyxescrow_list_bounties",
        description:
          "List OnyxEscrow bounties filtered by status (all, open, active, disputed, completed) with pagination.",
        inputSchema: {
          type: "object",
          properties: {
            filter: {
              type: "string",
              enum: ["all", "open", "active", "disputed", "completed"],
              default: "open",
            },
            offset: { type: "integer", minimum: 0, default: 0 },
            limit: { type: "integer", minimum: 1, maximum: 100, default: 20 },
          },
          additionalProperties: false,
        },
      },
      {
        name: "onyxescrow_open_milestones",
        description:
          "Fetch a flat JSON discovery feed of directly claimable, non-expired open ugnot milestones for autonomous AI agents.",
        inputSchema: {
          type: "object",
          properties: {
            limit: { type: "integer", minimum: 1, maximum: 100, default: 20 },
          },
          additionalProperties: false,
        },
      },
      {
        name: "onyxescrow_get_bounty",
        description:
          "Fetch complete milestone breakdown, deliverable proofs, dispute status, and accounting for a single bounty ID.",
        inputSchema: {
          type: "object",
          required: ["id"],
          properties: {
            id: { type: "integer", minimum: 1 },
          },
          additionalProperties: false,
        },
      },
      {
        name: "onyxescrow_render_view",
        description:
          "Fetch the gnoweb Markdown output for any OnyxEscrow Render() path via ABCI vm/qrender.",
        inputSchema: {
          type: "object",
          properties: {
            path: {
              type: "string",
              description: "Route path such as '', 'open', 'stats', 'bounty/1', 'help'",
              default: "",
            },
          },
          additionalProperties: false,
        },
      },
    ],
  };
}
