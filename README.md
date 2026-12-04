# OnyxEscrow

> **Deterministic On-Chain DAO Micro-Bounty & Milestone Escrow Vault** with native `gnoweb` interaction and a zero-gas AI-Agent / MCP ABCI Inspector CLI — engineered for the **Onyx Testnet (`onyx-1`, `v1.8.1`)**.

- **Repository:** `https://github.com/liveMonment/onyx-escrow`
- **Verification:** Native `v1.8.1` `gno test` (`13/13` PASS), `gno lint` (`0` errors), `onyxescrow-cli` Vitest (`13/13` PASS), plus ready-to-enable Ubuntu CI workflow template at `ci/gno-ci.yml` (copy to `.github/workflows/gno-ci.yml` to activate GitHub Actions)
- **License:** MIT

*Independent community open-source project submitted to the Gnome Tavern Hackathon. Not officially affiliated with or endorsed by New Tendermint or Gno.land.*

---

## Why OnyxEscrow?

DAOs, small grant committees, and autonomous AI coding agents routinely coordinate multi-step deliverables (`spec -> code -> audit`) where lump-sum upfront payments create counterparty risk and off-chain spreadsheets lose accountability.

**OnyxEscrow** moves the entire milestone bounty lifecycle into a deterministic, auditable, zero-third-party-dependency on-chain realm:

1. **Exact Upfront `ugnot` Escrow:** Creators fund all milestones atomically in one `CreateBounty` transaction with strict EOA origin-send verification and exact amount matching (zero stray coins trapped).
2. **Per-Milestone State Machine:** Every milestone moves strictly through `OPEN -> CLAIMED -> SUBMITTED -> RELEASED | REFUNDED | RESOLVED`, eliminating double-claims, premature approvals, and replay payouts.
3. **Zero-Fee Neutral Arbitration (`128-bit` Conservation Math):** Optional neutral arbiters settle disputed deliverables using basis-point splits (`0..10000` bps) computed via `math/bits` 128-bit multiplication/division. **100% of milestone value is strictly conserved** (`contributor + creator == amount`) and the **arbiter receives strictly `0 ugnot`**.
4. **Permissionless Timeout Refunds + Arbiter Grace Window:** Once a bounty's block-height deadline passes (plus a `1000`-block grace window for active disputes), **any caller or keeper** can invoke `ClaimTimeoutRefund` — funds always return strictly to `bounty.Creator`, preventing permanent lockups even if an arbiter goes offline.
5. **Native `gnoweb` UI + Zero-Gas AI-Agent Feeds:** Playable directly inside `gnoweb` via clickable `$help&func=...` action links, AND queryable at zero gas by AI agents via deterministic JSON `vm/qeval` entrypoints and the companion `onyxescrow-cli` MCP-compatible inspector.

---

## Architecture

```text
+-------------------------------------------------------------------------+
|                        OnyxEscrow Architecture                          |
+-------------------------------------------------------------------------+
|                                                                         |
|  [Pure Package]  gno.land/p/onyxescrow/escrowmath  (0 external deps)    |
|   ├── 128-bit overflow-proof ComputeArbiterSplit (math/bits)            |
|   ├── Checked SafeAdd / SafeSub / SumAmounts (math/overflow)            |
|   ├── Strict MilestoneStatus transition table                           |
|   ├── CSV/Pipe parsers, Markdown cell sanitizer, JSON escaper           |
|   └── Canonical v1.8.1 gnoweb $help&func=... URL builder                |
|                             │ imported by                               |
|                             ▼                                           |
|  [Stateful Realm]  gno.land/r/onyxescrow/vault  (Onyx Testnet onyx-1)   |
|   ├── Crossing mutations (cur realm + Checks-Effects-Interactions):     |
|   │    CreateBounty, ClaimMilestone, SubmitDeliverable,                 |
|   │    ApproveMilestone, OpenDispute, ResolveDispute,                   |
|   │    CancelOpenMilestone, ClaimTimeoutRefund                          |
|   ├── Interactive gnoweb Render(path):                                  |
|   │    "", ":open", ":disputed", ":completed",                          |
|   │    ":bounty/<id>", ":stats", ":help"                                |
|   └── Zero-gas AI-Agent vm/qeval JSON views:                            |
|        GetStatsJSON, ListBountiesJSON, GetBountyJSON,                   |
|        GetOpenMilestonesJSON, VerifySolvency                            |
|                             ▲ queried via HTTPS JSON-RPC (0 gas)        |
|                             │                                           |
|  [Agent CLI]  cli/ (onyxescrow-cli — Node 24 TypeScript, 0 runtime dep) |
|   ├── Tendermint/TM2 abci_query client (vm/qeval + vm/qrender)          |
|   ├── Verified GnoVM v1.8.1 qeval string tuple decoder                  |
|   └── CLI commands + --mcp structuredContent envelope + mcp-manifest    |
+-------------------------------------------------------------------------+
```

---

## Security & Accounting Invariants

| Invariant | Enforcement Mechanism |
| :--- | :--- |
| **Strict EOA Funding Guard** | `CreateBounty` requires `cur.Previous().IsUserCall()` to block cross-realm and `maketx run` `OriginSend` envelope phishing, plus exact single-denom `ugnot` match (`len(sent) == 1 && sent[0].Denom == "ugnot" && sent[0].Amount == totalAmount`). |
| **On-Chain Solvency Proof** | `CreateBounty` verifies `banker.NewReadonlyBanker().GetCoin(cur.Address(), "ugnot") >= nextTotalLocked`; `VerifySolvency()` and `:stats` continuously expose `realmBalance >= totalLocked`. |
| **Checks-Effects-Interactions** | Every payout/refund updates milestone status and locked/released/refunded totals **before** invoking `SendCoins`. |
| **No Persisted Banker Capabilities** | Following `v1.8.1` banker security rules, no `Banker` value is ever stored in realm state; a fresh local `banker.NewBanker(banker.BankerTypeRealmSend, cur)` is instantiated per disbursement. |
| **100% Value Conservation & 0 Arbiter Fee** | `ComputeArbiterSplit` uses `bits.Mul64` + `bits.Div64` (zero overflow up to `math.MaxInt64`), returns `(contribAmt, amount - contribAmt)`, asserts `contribAmt + creatorAmt == amount`, and never transfers to `bounty.Arbiter`. |
| **Neutral Arbiter Separation** | `arbiter != creator` enforced at creation; `caller != arbiter` enforced at `ClaimMilestone`. |
| **Liveness Against Absent Arbiters** | Active disputes enjoy a `1000`-block `ArbiterGraceBlocks` shield after deadline; once exceeded, permissionless `ClaimTimeoutRefund` returns funds strictly to `bounty.Creator`. |
| **Markdown Injection Hardening** | `SanitizeMarkdownCell` escapes `|`, `[`, `]`, backticks, and control characters before rendering untrusted strings in `gnoweb` tables. |

---

## Repository Layout

```text
onyx-escrow/
├── gnowork.toml                          # Workspace root marker (v1.8.1)
├── p/onyxescrow/escrowmath/              # Pure deterministic math & validation package
│   ├── gnomod.toml
│   ├── escrowmath.gno
│   └── escrowmath_test.gno
├── r/onyxescrow/vault/                   # Stateful milestone escrow realm & gnoweb UI
│   ├── gnomod.toml
│   ├── types.gno
│   ├── vault.gno
│   ├── render.gno
│   └── vault_test.gno
├── cli/                                  # Zero-gas TypeScript ABCI & MCP inspector CLI
│   ├── package.json
│   ├── pnpm-workspace.yaml
│   ├── tsconfig.json
│   ├── vitest.config.ts
│   ├── src/
│   │   ├── types.ts
│   │   ├── abci.ts
│   │   └── cli.ts
│   └── test/
│       └── abci.test.ts
├── ci/gno-ci.yml                         # Ready-to-enable Ubuntu CI template (copy to .github/workflows/)
├── README.md
├── DORAHACKS-BUIDL.md
├── DEMO-SCRIPT.md
└── LICENSE                               # MIT
```

---

## Local Verification & Testing

### 1. Smart Contracts (`gno test` & `gno lint`)

Both `gno` and `gnokey` build natively from `gnolang/gno v1.8.1` on Linux, macOS, and Windows (Go `1.25.9+`, `CGO_ENABLED=0`), or can be downloaded as prebuilt Linux/macOS binaries from [gnolang/gno v1.8.1](https://github.com/gnolang/gno/releases/tag/v1.8.1).

```bash
# Run full test suite (13 tests across p/onyxescrow/escrowmath and r/onyxescrow/vault)
gno test -root-dir /path/to/gnolang-gno-v1.8.1 -v ./...

# Run static typecheck & linter
gno lint -root-dir /path/to/gnolang-gno-v1.8.1 ./...
```

### 2. AI-Agent ABCI Inspector CLI (`onyxescrow-cli`)

```bash
cd cli
pnpm install
pnpm run typecheck
pnpm run build
pnpm test

# Live read-only check against Onyx Testnet (onyx-1, zero gas)
node ./dist/cli.js status
node ./dist/cli.js mcp-manifest
node ./dist/cli.js open-milestones --limit 10 --mcp
node ./dist/cli.js stats --rpc https://rpc.onyx.testnets.gno.land:443
node ./dist/cli.js list --status open --limit 20
node ./dist/cli.js bounty 1
node ./dist/cli.js render stats
```

---

## Deploying to Onyx Testnet (`onyx-1`)

Verified live Onyx Testnet endpoints:
- **Chain ID:** `onyx-1`
- **RPC:** `https://rpc.onyx.testnets.gno.land:443`
- **Web Portal (`gnoweb`):** `https://onyx.testnets.gno.land`
- **Faucet:** `https://faucet.gno.land`

### Step 1: Create or import a testnet key & fund via Faucet

```bash
gnokey add deployer
# Copy your g1... address and request free testnet ugnot at https://faucet.gno.land
gnokey query bank/balances/$(gnokey list | awk '/deployer/ {print $3}') \
  -remote https://rpc.onyx.testnets.gno.land:443
```

*(Namespace & CLA note — verified live on `onyx-1`: `gno.land/r/sys/cla` enforcement is currently **disabled**, and `gno.land/r/sys/names` grants instant deploy authority to your **personal-address namespace** `gno.land/{p,r}/<your-g1-address>/*` with zero registration fee — or to any username registered in `r/sys/users`. When deploying under your `g1...` address, replace `onyxescrow` with `<your-g1-address>/onyxescrow` in both `gnomod.toml` files, the import in `r/.../vault`, and the `-pkgpath` flags below. Both `VerifySolvency()` and `Render()` dynamically detect the deployed realm path at `init()`!)*

### Step 2: Deploy Pure Package `escrowmath` First

```bash
gnokey maketx addpkg \
  -pkgpath "gno.land/p/onyxescrow/escrowmath" \
  -pkgdir "./p/onyxescrow/escrowmath" \
  -gas-fee 1000000ugnot \
  -gas-wanted 10000000 \
  -max-deposit 10000000ugnot \
  -chainid onyx-1 \
  -remote https://rpc.onyx.testnets.gno.land:443 \
  -broadcast deployer
```

*(If Onyx Testnet requires signing the on-chain CLA on your first `addpkg`, `gnokey` prints the exact one-line `gno.land/r/sys/cla` `Sign` command automatically.)*

### Step 3: Deploy Stateful Realm `vault`

```bash
gnokey maketx addpkg \
  -pkgpath "gno.land/r/onyxescrow/vault" \
  -pkgdir "./r/onyxescrow/vault" \
  -gas-fee 1000000ugnot \
  -gas-wanted 15000000 \
  -max-deposit 20000000ugnot \
  -chainid onyx-1 \
  -remote https://rpc.onyx.testnets.gno.land:443 \
  -broadcast deployer
```

### Step 4: Interact via `gnoweb` or `gnokey maketx call`

Visit `https://onyx.testnets.gno.land/r/onyxescrow/vault` in your browser, or run the full on-chain lifecycle from CLI:

```bash
# 1. Create and fund a 2-milestone bounty (1.5 GNOT = 1,500,000 ugnot)
gnokey maketx call \
  -pkgpath "gno.land/r/onyxescrow/vault" \
  -func "CreateBounty" \
  -args "Build ABCI Telemetry Indexer" \
  -args "Deliver deterministic parser + unit tests" \
  -args "500000,1000000" \
  -args "Core Parser|CLI & Tests" \
  -args "5000" \
  -args "<optional-neutral-arbiter-g1-addr>" \
  -send "1500000ugnot" \
  -gas-fee 1000000ugnot -gas-wanted 5000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  -broadcast creator

# 2. Contributor claims milestone 0
gnokey maketx call \
  -pkgpath "gno.land/r/onyxescrow/vault" \
  -func "ClaimMilestone" -args "1" -args "0" \
  -gas-fee 1000000ugnot -gas-wanted 3000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  -broadcast contributor

# 3. Contributor submits auditable deliverable proof
gnokey maketx call \
  -pkgpath "gno.land/r/onyxescrow/vault" \
  -func "SubmitDeliverable" -args "1" -args "0" \
  -args "https://github.com/org/repo/commit/abc1234" \
  -gas-fee 1000000ugnot -gas-wanted 3000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  -broadcast contributor

# 4. Creator approves and releases 500,000 ugnot
gnokey maketx call \
  -pkgpath "gno.land/r/onyxescrow/vault" \
  -func "ApproveMilestone" -args "1" -args "0" \
  -gas-fee 1000000ugnot -gas-wanted 3000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  -broadcast creator
```

---

## `gnoweb` Showcase Views

| Route | Purpose |
| :--- | :--- |
| `/r/onyxescrow/vault` | Live dashboard with solvency badge, total locked/released `ugnot`, filter tabs, bounty table, and `+ Create Bounty` action link. |
| `/r/onyxescrow/vault:open` | Filtered table of active bounties with claimable open milestones. |
| `/r/onyxescrow/vault:disputed` | Active disputes awaiting neutral arbiter basis-point split resolution. |
| `/r/onyxescrow/vault:completed` | Settled historical bounties with full audit trail. |
| `/r/onyxescrow/vault:bounty/<id>` | Detailed milestone table with proofs, block countdown, and contextual `$help&func=...` action buttons per milestone state. |
| `/r/onyxescrow/vault:stats` | Live on-chain solvency ledger (`realmBalance >= totalLocked`) and zero-gas `vm/qeval` query snippets. |
| `/r/onyxescrow/vault:help` | Interactive lifecycle guide and copy-paste `gnokey` command recipes. |

---

## License & Attribution

MIT — see [LICENSE](./LICENSE).

- **GitHub Repository:** `https://github.com/liveMonment/onyx-escrow`
- **USDC Fallback Payout Reference Address (EVM):** `0xd29dd4659b19fbf1db15bfa1d61f825c43eeefb6`
