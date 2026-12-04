# DoraHacks BUIDL Submission — OnyxEscrow

> **Hackathon:** Gnome Tavern Hackathon (DoraHacks)  
> **Project Name:** `OnyxEscrow` *(independent community submission; zero official affiliation implied)*  
> **Public Repository:** `https://github.com/liveMonment/onyx-escrow`  
> **Target Network:** Onyx Testnet (`onyx-1`, `v1.8.1`)  
> **USDC Fallback Payout Reference (EVM):** `0xd29dd4659b19fbf1db15bfa1d61f825c43eeefb6`  
> **License:** MIT  

---

## One-Line Tagline

Deterministic on-chain DAO micro-bounty & milestone `ugnot` escrow vault with 128-bit conserved arbiter splits, native `gnoweb` playability, and a zero-gas AI-agent MCP ABCI inspector CLI.

---

## Problem

Small DAOs, open-source maintainers, and AI developer agents need a lightweight way to fund multi-milestone micro-bounties without centralized custodians, opaque spreadsheets, or risky lump-sum upfront transfers. Existing generic escrow templates often miss subtle security invariants: cross-realm `OriginSend` phishing, integer overflow in basis-point splits, unresponsive arbiters freezing funds forever, or Markdown injection breaking `gnoweb` tables.

---

## Solution: OnyxEscrow

**OnyxEscrow** delivers a clean, zero-third-party-dependency smart contract stack paired with a read-only TypeScript AI-agent inspection CLI:

1. **Reusable Pure Package (`p/onyxescrow/escrowmath`):**
   - `ComputeArbiterSplit`: Uses `math/bits` 128-bit (`Mul64`/`Div64`) arithmetic so basis-point splits (`0..10000` bps) never overflow even at `math.MaxInt64` and strictly conserve `contributorAmt + creatorAmt == amount` with `0` arbiter fee.
   - Checked `SafeAdd`/`SafeSub`/`SumAmounts` via `math/overflow`.
   - Deterministic `MilestoneStatus` state machine (`OPEN -> CLAIMED -> SUBMITTED -> RELEASED | REFUNDED | RESOLVED`).
   - Markdown cell sanitizer (`SanitizeMarkdownCell`), RFC-8259 JSON string escaper, and `v1.8.1` `$help&func=...` URL generator.
2. **Stateful Escrow Realm (`r/onyxescrow/vault`):**
   - Strict EOA funding check (`cur.Previous().IsUserCall()` + exact single-denom `ugnot` `OriginSend` + live realm solvency verification).
   - Checks-Effects-Interactions on every transfer, zero persisted `Banker` capabilities, neutral arbiter separation (`arbiter != creator` and `arbiter != contributor`).
   - Permissionless `ClaimTimeoutRefund` (anyone can refund expired milestones strictly back to `Creator`, with a `1000`-block `ArbiterGraceBlocks` window so active disputes cannot be griefed yet absent arbiters cannot lock funds indefinitely).
   - Full interactive `gnoweb` `Render(path)` UI with filter views (`:open`, `:disputed`, `:completed`, `:bounty/<id>`, `:stats`, `:help`) and state-aware action links.
   - Zero-gas deterministic JSON query entrypoints (`GetStatsJSON`, `ListBountiesJSON`, `GetBountyJSON`, `GetOpenMilestonesJSON`, `VerifySolvency`) callable via `vm/qeval`.
3. **Zero-Gas AI-Agent Inspector CLI (`cli/`, `onyxescrow-cli`):**
   - Zero runtime dependencies (Node 24 native `fetch`), `<40 MB` memory footprint.
   - Queries Onyx Testnet ABCI (`vm/qeval` & `vm/qrender` + `/status`), decodes `v1.8.1` GnoVM string tuples, validates filters against injection, and supports `--mcp` structured envelopes + `mcp-manifest` for direct AI-agent / `gnomcp` tool integration.

---

## Verification & Quality Bar

- **13/13 Gno Contract Tests Passing (`gno test -v ./...`):** Full multi-milestone lifecycle, EOA/funding guards, solvency guard, role authorization, double-claim/double-submit/double-approve replay prevention, permissionless timeout + arbiter grace expiry, 128-bit value conservation (`arbiter delta == 0`), Markdown sanitization, pagination, and `Render()` assertions.
- **0 Lint Errors (`gno lint ./...`).**
- **13/13 CLI Unit Tests Passing (`pnpm test` via Vitest):** Mocked ABCI responses, GnoVM `qeval` tuple decoding, injection rejection, error propagation, MCP envelope formatting, plus live smoke verification against `https://rpc.onyx.testnets.gno.land:443` (`onyx-1`).
- **Ready-to-Enable Ubuntu Linux CI Template (`ci/gno-ci.yml`):** Verifies SHA256 checksums of official `v1.8.1` release binaries and runs `gno test`, `gno lint`, TypeScript `typecheck`, `build`, and `vitest` (copy to `.github/workflows/gno-ci.yml` on any fork/repo with `workflow` scope to activate GitHub Actions).

---

## Pre-Submission Deployment Checklist (Onyx Testnet)

- [ ] Register namespace on Onyx Testnet (`onyx-1`) and claim free `ugnot` from `https://faucet.gno.land`
- [ ] Deploy `p/onyxescrow/escrowmath` via `gnokey maketx addpkg`
- [ ] Deploy `r/onyxescrow/vault` via `gnokey maketx addpkg`
- [ ] Seed 2 sample bounties on Onyx Testnet (one open, one completed) and verify live `gnoweb` URL: `https://onyx.testnets.gno.land/r/<namespace>/vault`
- [ ] Run `node cli/dist/cli.js open-milestones --realm gno.land/r/<namespace>/vault --mcp` against live deployed realm
- [ ] Record 2.5-minute walkthrough using `DEMO-SCRIPT.md` and submit BUIDL on DoraHacks before **Dec 18, 2026 01:00 UTC**

---

## Post-Hackathon Retention Roadmap (3-Month & 6-Month Milestones)

- **Month 1–3:** Add GRC20 token escrow module alongside native `ugnot`, multi-arbiter 2-of-3 quorum resolution, and a standalone stdio MCP server wrapping `onyxescrow-cli` for autonomous coding agents.
- **Month 4–6:** Add contributor reputation indexing (on-chain completion ratio & dispute-free streak), DAO treasury sub-realm integration, and recurring milestone retainer streams.
