# OnyxEscrow — 2.5-Minute Demo Video Script

> **Target Length:** 2 minutes 30 seconds  
> **Resolution:** 1920x1080 (clean dark terminal + browser split or quick tab switches)  
> **Pre-Flight Setup:**
> 1. Open browser to `https://onyx.testnets.gno.land/r/<namespace>/vault` (with 1 open bounty and 1 completed bounty live on `onyx-1`).
> 2. Open terminal in `onyx-escrow/` with font size 15pt.

---

## Segment 1 — The Problem & OnyxEscrow Overview (`0:00 – 0:25`)

- **On Screen:** Browser showing the live `OnyxEscrow` `gnoweb` dashboard (`/r/<namespace>/vault`) with the top Solvency banner (`VERIFIED`), locked `ugnot` balance, and filter tabs.
- **Voiceover:**
  > "Hi! This is **OnyxEscrow** — a deterministic on-chain DAO micro-bounty and milestone escrow realm built for Onyx Testnet, paired with a zero-gas AI-agent ABCI inspector CLI.
  > Instead of trusting off-chain spreadsheets or risking upfront lump-sum payouts, DAOs lock exact `ugnot` per milestone on-chain, contributors claim and submit auditable proofs, and every state transition is playable directly in `gnoweb`."

---

## Segment 2 — Live `gnoweb` Walkthrough (`0:25 – 1:05`)

- **On Screen:**
  1. Click `:bounty/1` to show the detailed milestone breakdown, block countdown, deliverable proof URI, and contextual `$help&func=...` action buttons (`[Claim]`, `[Submit Proof]`, `[Approve & Pay]`, `[Open Dispute]`, `[Arbiter Split]`).
  2. Click `+ Create Bounty` to show the pre-filled `gnoweb` `$help` form with exact `.send` funding.
  3. Click `:stats` to highlight the live **Solvency Invariant (`realmBalance >= totalLocked: PASS`)** and copy-paste `vm/qeval` agent queries.
- **Voiceover:**
  > "Inside a bounty view, every milestone carries its own strict state machine: Open, Claimed, Submitted, and terminal Released, Refunded, or Resolved.
  > Notice the contextual `gnoweb` action links — creators can approve and pay, either side can open a dispute for an optional neutral arbiter, and if a deadline expires, anyone can trigger a permissionless timeout refund strictly back to the creator.
  > On the Stats tab, OnyxEscrow exposes a live solvency proof verifying that the realm's actual `ugnot` balance covers 100% of tracked locked escrow."

---

## Segment 3 — Security Architecture & Native Tests (`1:05 – 1:45`)

- **On Screen:** Switch to terminal and run:
  ```bash
  gno test -root-dir ../tools/gno-src -v ./...
  gno lint -root-dir ../tools/gno-src ./...
  ```
  Briefly flash `p/onyxescrow/escrowmath/escrowmath.gno` (`ComputeArbiterSplit` using `math/bits` 128-bit math) and `r/onyxescrow/vault/vault.gno` (`cur.Previous().IsUserCall()` + Checks-Effects-Interactions).
- **Voiceover:**
  > "Under the hood, OnyxEscrow has zero third-party package dependencies.
  > Our reusable pure package `escrowmath` computes basis-point arbiter splits using 128-bit `math/bits` arithmetic — guaranteeing zero overflow even at `MaxInt64`, 100% value conservation, and strictly zero arbiter fee.
  > In `vault`, every funding call enforces EOA `IsUserCall()` to prevent cross-realm `OriginSend` phishing, follows Checks-Effects-Interactions, and never persists a `Banker` capability. All 13 contract tests and `gno lint` pass cleanly."

---

## Segment 4 — Zero-Gas AI-Agent Inspector CLI & MCP Output (`1:45 – 2:15`)

- **On Screen:** In terminal under `cli/`, run:
  ```bash
  pnpm test
  node ./dist/cli.js status
  node ./dist/cli.js open-milestones --realm gno.land/r/<namespace>/vault --mcp
  node ./dist/cli.js mcp-manifest
  ```
- **Voiceover:**
  > "To make on-chain bounties discoverable by autonomous coding agents, OnyxEscrow ships a zero-runtime-dependency TypeScript CLI that queries Onyx Testnet ABCI (`vm/qeval` and `vm/qrender`) at zero gas.
  > Passing `--mcp` returns a clean MCP-compatible `structuredContent` envelope listing directly claimable open milestones, remaining blocks, and exact `ugnot` rewards — ready to plug straight into agent workflows."

---

## Segment 5 — Closing (`2:15 – 2:30`)

- **On Screen:** Show `README.md` architecture diagram + `ci/gno-ci.yml` Ubuntu CI template + Onyx Testnet `gnoweb` link.
- **Voiceover:**
  > "Everything is MIT-licensed, CI-verified against `v1.8.1` checksummed binaries, and ready to deploy on Onyx Testnet. Check the repository README for one-command `gnokey` deployment and agent integration guides. Thanks for watching!"
