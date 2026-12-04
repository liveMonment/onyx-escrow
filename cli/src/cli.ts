#!/usr/bin/env node
import { pathToFileURL } from "node:url";
import {
  AbciRpcError,
  DEFAULT_ONYX_RPC,
  DEFAULT_REALM_PATH,
  OnyxEscrowInspector,
  getMcpToolManifest,
  validateBountyFilter,
  type FetchLike,
} from "./abci.js";

export interface ParsedCliArgs {
  command: string;
  positional: string[];
  rpcUrl: string;
  realmPath: string;
  status: string;
  offset: number;
  limit: number;
  mcp: boolean;
  help: boolean;
}

export function parseCliArgs(argv: string[]): ParsedCliArgs {
  let rpcUrl = process.env.ONYX_RPC_URL ?? DEFAULT_ONYX_RPC;
  let realmPath = process.env.ONYX_REALM_PATH ?? DEFAULT_REALM_PATH;
  let status = "open";
  let offset = 0;
  let limit = 20;
  let mcp = false;
  let help = false;
  const positional: string[] = [];

  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i]!;
    if (arg === "-h" || arg === "--help") {
      help = true;
    } else if (arg === "--mcp") {
      mcp = true;
    } else if (arg === "--rpc" && i + 1 < argv.length) {
      rpcUrl = argv[++i]!;
    } else if (arg === "--realm" && i + 1 < argv.length) {
      realmPath = argv[++i]!;
    } else if (arg === "--status" && i + 1 < argv.length) {
      status = argv[++i]!;
    } else if (arg === "--offset" && i + 1 < argv.length) {
      offset = Number(argv[++i]!);
    } else if (arg === "--limit" && i + 1 < argv.length) {
      limit = Number(argv[++i]!);
    } else if (arg.startsWith("--")) {
      throw new Error(`Unknown flag: ${arg}`);
    } else {
      positional.push(arg);
    }
  }

  const command = positional[0] ?? "help";
  return {
    command,
    positional: positional.slice(1),
    rpcUrl,
    realmPath,
    status,
    offset,
    limit,
    mcp,
    help: help || command === "help",
  };
}

export function usageText(): string {
  return [
    "OnyxEscrow Inspector CLI — Zero-Gas Read-Only ABCI & MCP Query Bridge",
    "",
    "Usage:",
    "  onyxescrow <command> [options]",
    "",
    "Commands:",
    "  stats                         Fetch protocol solvency & accounting stats (vm/qeval)",
    "  list                          List bounties filtered by --status (default: open)",
    "  open-milestones               Flat discovery feed of claimable open ugnot milestones",
    "  bounty <id>                   Inspect a single bounty and all milestones by ID",
    "  render [path]                 Fetch gnoweb Markdown via vm/qrender (e.g. '', 'stats', 'bounty/1')",
    "  status                        Check live Onyx Testnet node health & latest block height",
    "  mcp-manifest                  Print MCP-compatible tool schema for AI agent integration",
    "",
    "Options:",
    `  --rpc <url>                   RPC endpoint (default: ${DEFAULT_ONYX_RPC})`,
    `  --realm <pkgpath>             Realm path (default: ${DEFAULT_REALM_PATH})`,
    "  --status <filter>             all | open | active | disputed | completed (default: open)",
    "  --offset <n>                  Pagination offset (default: 0)",
    "  --limit <n>                   Max items 1..100 (default: 20)",
    "  --mcp                         Wrap JSON output in MCP content/structuredContent envelope",
    "  -h, --help                    Show this help message",
  ].join("\n");
}

export async function runCli(
  argv: string[],
  io: {
    stdout: (msg: string) => void;
    stderr: (msg: string) => void;
    fetchImpl?: FetchLike;
  } = {
    stdout: (m) => console.log(m),
    stderr: (m) => console.error(m),
  },
): Promise<number> {
  try {
    const parsed = parseCliArgs(argv);
    if (parsed.help) {
      io.stdout(usageText());
      return 0;
    }

    if (parsed.command === "mcp-manifest") {
      io.stdout(JSON.stringify(getMcpToolManifest(), null, 2));
      return 0;
    }

    const inspector = new OnyxEscrowInspector({
      rpcUrl: parsed.rpcUrl,
      realmPath: parsed.realmPath,
      fetchImpl: io.fetchImpl,
    });

    const emit = (toolName: string, payload: unknown) => {
      const out = parsed.mcp ? inspector.wrapMcpResult(toolName, payload) : payload;
      io.stdout(JSON.stringify(out, null, 2));
    };

    switch (parsed.command) {
      case "status": {
        const res = await inspector.getNodeStatus();
        emit("onyxescrow_node_status", res);
        return 0;
      }
      case "stats": {
        const res = await inspector.getStats();
        emit("onyxescrow_get_stats", res);
        return 0;
      }
      case "list": {
        const filter = validateBountyFilter(parsed.status);
        const res = await inspector.listBounties({
          filter,
          offset: parsed.offset,
          limit: parsed.limit,
        });
        emit("onyxescrow_list_bounties", res);
        return 0;
      }
      case "open-milestones": {
        const res = await inspector.getOpenMilestones(parsed.limit);
        emit("onyxescrow_open_milestones", res);
        return 0;
      }
      case "bounty": {
        const rawId = parsed.positional[0];
        const id = Number(rawId);
        if (!rawId || !Number.isInteger(id) || id <= 0) {
          throw new Error("Usage: onyxescrow bounty <positive-integer-id>");
        }
        const res = await inspector.getBounty(id);
        emit("onyxescrow_get_bounty", res ?? { error: "not_found", id });
        return 0;
      }
      case "render": {
        const renderPath = parsed.positional[0] ?? "";
        const res = await inspector.render(renderPath);
        if (parsed.mcp) {
          emit("onyxescrow_render_view", res);
        } else {
          io.stdout(res.markdown);
        }
        return 0;
      }
      default:
        throw new Error(`Unknown command "${parsed.command}". Run with --help for usage.`);
    }
  } catch (err) {
    const errPayload =
      err instanceof AbciRpcError
        ? { error: err.code, message: err.message }
        : { error: "CLI_ERROR", message: err instanceof Error ? err.message : String(err) };
    io.stderr(JSON.stringify(errPayload, null, 2));
    return 1;
  }
}

const isMain =
  process.argv[1] !== undefined &&
  import.meta.url === pathToFileURL(process.argv[1]).href;

if (isMain) {
  const code = await runCli(process.argv.slice(2));
  process.exitCode = code;
}
