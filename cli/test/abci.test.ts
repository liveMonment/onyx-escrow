import { describe, expect, it } from "vitest";
import {
  AbciRpcError,
  DEFAULT_ONYX_RPC,
  OnyxEscrowInspector,
  decodeQevalStringResult,
  getMcpToolManifest,
  queryAbci,
  validateBountyFilter,
  validateRealmPath,
  type FetchLike,
} from "../src/abci.js";
import { parseCliArgs, runCli } from "../src/cli.js";

function makeAbciSuccessResponse(utf8Payload: string, height = 1625600): Response {
  const encoded = Buffer.from(utf8Payload, "utf8").toString("base64");
  return new Response(
    JSON.stringify({
      jsonrpc: "2.0",
      id: "onyxescrow-cli",
      result: {
        response: {
          ResponseBase: {
            Error: null,
            Data: encoded,
            Events: null,
            Log: "",
            Info: "",
          },
          Height: String(height),
        },
      },
    }),
    { status: 200, headers: { "Content-Type": "application/json" } },
  );
}

function makeQevalStringResponse(innerText: string, height = 1625600): Response {
  const tupleLiteral = `(${JSON.stringify(innerText)} string)`;
  return makeAbciSuccessResponse(tupleLiteral, height);
}

function makeAbciErrorResponse(errType: string, log: string): Response {
  return new Response(
    JSON.stringify({
      jsonrpc: "2.0",
      id: "onyxescrow-cli",
      result: {
        response: {
          ResponseBase: {
            Error: { "@type": errType },
            Data: null,
            Events: null,
            Log: log,
            Info: "",
          },
          Height: "0",
        },
      },
    }),
    { status: 200, headers: { "Content-Type": "application/json" } },
  );
}

describe("decodeQevalStringResult", () => {
  it("decodes standard GnoVM v1.8.1 qeval string tuple with escapes", () => {
    const inner = '{"title":"Harden \\"Parser\\"","lines":"a\\nb"}';
    const raw = `(${JSON.stringify(inner)} string)\n`;
    expect(decodeQevalStringResult(raw)).toBe(inner);
  });

  it("handles Go hex escapes inside qeval strings", () => {
    const raw = '("hello\\x20world" string)';
    expect(decodeQevalStringResult(raw)).toBe("hello world");
  });

  it("rejects non-string or malformed qeval tuples", () => {
    expect(() => decodeQevalStringResult("(42 int)")).toThrow(AbciRpcError);
    expect(() => decodeQevalStringResult("plain text")).toThrow(AbciRpcError);
  });
});

describe("input validators", () => {
  it("validates realm paths and rejects malformed expressions", () => {
    expect(validateRealmPath("gno.land/r/onyxescrow/vault")).toBe(
      "gno.land/r/onyxescrow/vault",
    );
    expect(() => validateRealmPath("gno.land/p/onyxescrow/escrowmath")).toThrow(
      AbciRpcError,
    );
    expect(() =>
      validateRealmPath('gno.land/r/onyxescrow/vault"); panic("x'),
    ).toThrow(AbciRpcError);
  });

  it("strictly allowlists bounty filters to prevent qeval injection", () => {
    expect(validateBountyFilter("OPEN")).toBe("open");
    expect(validateBountyFilter("disputed")).toBe("disputed");
    expect(() => validateBountyFilter('open"); evil()')).toThrow(AbciRpcError);
  });
});

describe("OnyxEscrowInspector ABCI client", () => {
  it("fetches and parses protocol stats via vm/qeval", async () => {
    const seenRequests: Array<{ path: string; data: string }> = [];
    const mockFetch: FetchLike = async (_url, init) => {
      const parsed = JSON.parse(String(init?.body)) as {
        params: { path: string; data: string };
      };
      seenRequests.push({
        path: parsed.params.path,
        data: Buffer.from(parsed.params.data, "base64").toString("utf8"),
      });
      return makeQevalStringResponse(
        JSON.stringify({
          totalBounties: 3,
          openBounties: 2,
          activeBounties: 2,
          disputedBounties: 0,
          completedBounties: 1,
          totalMilestones: 5,
          openMilestones: 3,
          totalLockedUgnot: 1500000,
          realmBalanceUgnot: 1500000,
          totalReleasedUgnot: 500000,
          totalRefundedUgnot: 0,
          totalDisputesResolved: 0,
          currentHeight: 1625600,
          solvent: true,
        }),
      );
    };

    const inspector = new OnyxEscrowInspector({ fetchImpl: mockFetch });
    const stats = await inspector.getStats();

    expect(seenRequests).toEqual([
      {
        path: "vm/qeval",
        data: "gno.land/r/onyxescrow/vault.GetStatsJSON()",
      },
    ]);
    expect(stats.solvent).toBe(true);
    expect(stats.totalLockedUgnot).toBe(1500000);
    expect(stats.openMilestones).toBe(3);
  });

  it("lists open bounties and open milestones feed with exact ABCI query payloads", async () => {
    const mockFetch: FetchLike = async (_url, init) => {
      const parsed = JSON.parse(String(init?.body)) as {
        params: { path: string; data: string };
      };
      const decoded = Buffer.from(parsed.params.data, "base64").toString("utf8");

      if (decoded.includes("ListBountiesJSON")) {
        expect(decoded).toBe(
          'gno.land/r/onyxescrow/vault.ListBountiesJSON("open", 0, 10)',
        );
        return makeQevalStringResponse(
          JSON.stringify({
            filter: "open",
            currentHeight: 1625600,
            totalMatched: 1,
            offset: 0,
            limit: 10,
            bounties: [
              {
                id: 1,
                title: "Build Telemetry Indexer",
                description: "Ship unit tests",
                creator: "g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0",
                arbiter: "g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5",
                category: "open",
                createdAtHeight: 1625000,
                deadlineHeight: 1630000,
                expired: false,
                totalFundedUgnot: 1000000,
                remainingEscrowUgnot: 1000000,
                releasedTotalUgnot: 0,
                refundedTotalUgnot: 0,
                milestones: [],
              },
            ],
          }),
        );
      }

      expect(decoded).toBe(
        "gno.land/r/onyxescrow/vault.GetOpenMilestonesJSON(5)",
      );
      return makeQevalStringResponse(
        JSON.stringify({
          currentHeight: 1625600,
          openMilestones: [
            {
              bountyId: 1,
              bountyTitle: "Build Telemetry Indexer",
              milestoneIndex: 0,
              milestoneTitle: "Core Parser",
              amountUgnot: 500000,
              creator: "g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0",
              arbiter: "g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5",
              deadlineHeight: 1630000,
              blocksRemaining: 4400,
            },
          ],
        }),
      );
    };

    const inspector = new OnyxEscrowInspector({ fetchImpl: mockFetch });
    const list = await inspector.listBounties({ filter: "open", offset: 0, limit: 10 });
    expect(list.totalMatched).toBe(1);
    expect(list.bounties[0]?.title).toBe("Build Telemetry Indexer");

    const feed = await inspector.getOpenMilestones(5);
    expect(feed.openMilestones).toHaveLength(1);
    expect(feed.openMilestones[0]?.blocksRemaining).toBe(4400);
  });

  it("returns null for not_found bounty IDs and decodes vm/qrender Markdown", async () => {
    const mockFetch: FetchLike = async (_url, init) => {
      const parsed = JSON.parse(String(init?.body)) as {
        params: { path: string; data: string };
      };
      const decoded = Buffer.from(parsed.params.data, "base64").toString("utf8");

      if (parsed.params.path === "vm/qrender") {
        expect(decoded).toBe("gno.land/r/onyxescrow/vault:stats");
        return makeAbciSuccessResponse("# OnyxEscrow Stats\nSolvency: PASS", 1625700);
      }
      return makeQevalStringResponse('{"error":"not_found"}');
    };

    const inspector = new OnyxEscrowInspector({ fetchImpl: mockFetch });
    expect(await inspector.getBounty(999)).toBeNull();

    const rendered = await inspector.render("/stats");
    expect(rendered.height).toBe(1625700);
    expect(rendered.markdown).toContain("Solvency: PASS");
  });

  it("surfaces ABCI InvalidPkgPathError and HTTP errors cleanly", async () => {
    const errFetch: FetchLike = async () =>
      makeAbciErrorResponse(
        "/vm.InvalidPkgPathError",
        "package not found: gno.land/r/onyxescrow/vault",
      );

    await expect(
      queryAbci(DEFAULT_ONYX_RPC, "vm/qrender", "gno.land/r/onyxescrow/vault:", errFetch),
    ).rejects.toMatchObject({
      code: "/vm.InvalidPkgPathError",
    });

    const http502: FetchLike = async () =>
      new Response("Bad Gateway", { status: 502, statusText: "Bad Gateway" });
    await expect(
      queryAbci(DEFAULT_ONYX_RPC, "vm/qrender", "gno.land/r/onyxescrow/vault:", http502),
    ).rejects.toMatchObject({
      code: "HTTP_ERROR",
    });
  });

  it("fetches /status node health cleanly", async () => {
    const statusFetch: FetchLike = async (url) => {
      expect(String(url)).toBe("https://rpc.onyx.testnets.gno.land:443/status");
      return new Response(
        JSON.stringify({
          result: {
            node_info: {
              network: "onyx-1",
              moniker: "onyx-public-rpc",
              version: "v1.8.1",
            },
            sync_info: {
              latest_block_height: "1625888",
              latest_block_time: "2026-12-04T19:00:00Z",
            },
          },
        }),
        { status: 200, headers: { "Content-Type": "application/json" } },
      );
    };

    const inspector = new OnyxEscrowInspector({ fetchImpl: statusFetch });
    const status = await inspector.getNodeStatus();
    expect(status.network).toBe("onyx-1");
    expect(status.latestBlockHeight).toBe(1625888);
  });
});

describe("CLI commands and MCP envelope formatting", () => {
  it("parses CLI flags accurately", () => {
    const parsed = parseCliArgs([
      "list",
      "--status",
      "disputed",
      "--offset",
      "5",
      "--limit",
      "15",
      "--mcp",
      "--rpc",
      "https://rpc.onyx.testnets.gno.land:443",
    ]);
    expect(parsed.command).toBe("list");
    expect(parsed.status).toBe("disputed");
    expect(parsed.offset).toBe(5);
    expect(parsed.limit).toBe(15);
    expect(parsed.mcp).toBe(true);
  });

  it("emits MCP-compatible envelope for open-milestones --mcp", async () => {
    const stdout: string[] = [];
    const stderr: string[] = [];

    const mockFetch: FetchLike = async () =>
      makeQevalStringResponse(
        JSON.stringify({
          currentHeight: 1625900,
          openMilestones: [
            {
              bountyId: 2,
              bountyTitle: "Audit Escrow Math",
              milestoneIndex: 0,
              milestoneTitle: "Overflow proofs",
              amountUgnot: 750000,
              creator: "g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0",
              arbiter: "",
              deadlineHeight: 1630900,
              blocksRemaining: 5000,
            },
          ],
        }),
      );

    const code = await runCli(["open-milestones", "--limit", "5", "--mcp"], {
      stdout: (m) => stdout.push(m),
      stderr: (m) => stderr.push(m),
      fetchImpl: mockFetch,
    });

    expect(code).toBe(0);
    expect(stderr).toHaveLength(0);
    const parsed = JSON.parse(stdout[0]!) as {
      isError: boolean;
      tool: string;
      content: Array<{ type: string; text: string }>;
      structuredContent: { openMilestones: Array<{ bountyId: number }> };
      meta: { chainId: string; readOnly: boolean };
    };
    expect(parsed.isError).toBe(false);
    expect(parsed.tool).toBe("onyxescrow_open_milestones");
    expect(parsed.structuredContent.openMilestones[0]?.bountyId).toBe(2);
    expect(parsed.meta.chainId).toBe("onyx-1");
    expect(parsed.meta.readOnly).toBe(true);
  });

  it("prints MCP tool manifest and returns exit code 1 on invalid command", async () => {
    const stdout: string[] = [];
    const stderr: string[] = [];

    const okCode = await runCli(["mcp-manifest"], {
      stdout: (m) => stdout.push(m),
      stderr: (m) => stderr.push(m),
    });
    expect(okCode).toBe(0);
    const manifest = JSON.parse(stdout[0]!) as ReturnType<typeof getMcpToolManifest>;
    expect(manifest.server).toBe("onyxescrow-inspector");
    expect(manifest.tools.length).toBeGreaterThanOrEqual(5);

    const failCode = await runCli(["invalid-cmd"], {
      stdout: (m) => stdout.push(m),
      stderr: (m) => stderr.push(m),
    });
    expect(failCode).toBe(1);
    expect(stderr[0]).toContain("Unknown command");
  });
});
