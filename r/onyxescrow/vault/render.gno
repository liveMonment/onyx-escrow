package vault

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/onyxescrow/escrowmath"
)

func currentRelPath() string {
	if deployedRelPath != "" {
		return deployedRelPath
	}
	return "/r/onyxescrow/vault"
}

func currentPkgPath() string {
	if deployedPkgPath != "" {
		return deployedPkgPath
	}
	return RealmPkgPath
}

// Render serves interactive Markdown views for gnoweb and ABCI vm/qrender queries.
//
// Supported paths:
//   - "" or "/"              : Dashboard (all bounties + quick actions)
//   - "open"                 : Open bounties with claimable milestones
//   - "disputed"             : Active disputes awaiting neutral arbiter split
//   - "completed"            : Settled bounties (released/refunded/resolved)
//   - "bounty/<id>"          : Bounty detail, milestones, proofs, & gnoweb action links
//   - "stats"                : On-chain solvency proof & protocol telemetry
//   - "help"                 : Interactive usage & CLI/agent reference
func Render(path string) string {
	clean := strings.TrimSpace(path)
	clean = strings.TrimPrefix(clean, "/")

	// Support query-style filter suffixes such as "?status=open".
	if strings.HasPrefix(clean, "?") {
		q := strings.TrimPrefix(clean, "?")
		if strings.HasPrefix(q, "status=") {
			return renderList(strings.TrimPrefix(q, "status="))
		}
		if q == "help" {
			return renderHelp()
		}
		return renderList("all")
	}

	// Strip optional trailing query string after route segment.
	if idx := strings.IndexByte(clean, '?'); idx >= 0 {
		clean = clean[:idx]
	}

	switch {
	case clean == "" || clean == "all":
		return renderList("all")
	case clean == "open" || clean == "active" || clean == "disputed" || clean == "completed":
		return renderList(clean)
	case clean == "stats":
		return renderStats()
	case clean == "help":
		return renderHelp()
	case strings.HasPrefix(clean, "bounty/"):
		idStr := strings.TrimPrefix(clean, "bounty/")
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil {
			return renderNotFound("Invalid bounty ID: " + escrowmath.SanitizeMarkdownCell(idStr))
		}
		return renderBountyDetail(id)
	default:
		return renderNotFound("Unknown path: `" + escrowmath.SanitizeMarkdownCell(clean) + "`")
	}
}

func renderNav(active string) string {
	rel := currentRelPath()
	createURL := escrowmath.BuildHelpLink(
		rel,
		"CreateBounty",
		"title", "Audit Core Package",
		"description", "Deliver unit tests and invariant review",
		"milestoneAmountsCSV", "500000,500000",
		"milestoneTitlesPipe", "Spec|Delivery",
		"timeoutBlocks", "5000",
		"arbiter", "",
		".send", "1000000ugnot",
	)

	var b strings.Builder
	b.WriteString("# OnyxEscrow — DAO Micro-Bounty & Milestone Vault\n\n")
	b.WriteString("Deterministic on-chain `ugnot` milestone escrow with permissionless timeout refunds, ")
	b.WriteString("zero-fee neutral arbiter splits, and structured AI-agent inspection.\n\n")
	b.WriteString(navLink("All Bounties", rel, active == "all"))
	b.WriteString(" | ")
	b.WriteString(navLink("Open", rel+":open", active == "open"))
	b.WriteString(" | ")
	b.WriteString(navLink("Disputed", rel+":disputed", active == "disputed"))
	b.WriteString(" | ")
	b.WriteString(navLink("Completed", rel+":completed", active == "completed"))
	b.WriteString(" | ")
	b.WriteString(navLink("Stats & Solvency", rel+":stats", active == "stats"))
	b.WriteString(" | ")
	b.WriteString(navLink("Help", rel+":help", active == "help"))
	b.WriteString(" | [**+ Create Bounty**](")
	b.WriteString(createURL)
	b.WriteString(")\n\n---\n\n")
	return b.String()
}

func navLink(label, href string, isActive bool) string {
	if isActive {
		return "**[" + label + "](" + href + ")**"
	}
	return "[" + label + "](" + href + ")"
}

func renderList(filter string) string {
	st := computeStats()
	var b strings.Builder
	b.WriteString(renderNav(filter))

	// Compact summary metrics strip.
	solvencyBadge := "VERIFIED"
	if !st.Solvent {
		solvencyBadge = "ALERT"
	}
	b.WriteString("**Escrow Locked:** `")
	b.WriteString(escrowmath.FormatUgnot(st.TotalLockedUgnot))
	b.WriteString("` | **Released:** `")
	b.WriteString(escrowmath.FormatUgnot(st.TotalReleasedUgnot))
	b.WriteString("` | **Open Milestones:** `")
	b.WriteString(strconv.Itoa(st.OpenMilestones))
	b.WriteString("` | **Height:** `#")
	b.WriteString(strconv.FormatInt(st.CurrentHeight, 10))
	b.WriteString("` | **Solvency:** `")
	b.WriteString(solvencyBadge)
	b.WriteString("`\n\n")

	b.WriteString("## Bounties (`")
	b.WriteString(escrowmath.SanitizeMarkdownCell(filter))
	b.WriteString("`)\n\n")

	matched := make([]*Bounty, 0)
	for i := len(bountyOrder) - 1; i >= 0; i-- {
		bty := bounties[bountyOrder[i]]
		if bty.MatchesFilter(filter) {
			matched = append(matched, bty)
		}
	}

	if len(matched) == 0 {
		b.WriteString("_No bounties match this filter yet. Click **+ Create Bounty** above to fund the first milestone escrow._\n")
		return b.String()
	}

	b.WriteString("| ID | Bounty | Status | Funded | Remaining | Milestones | Deadline | Creator |\n")
	b.WriteString("|---:|:---|:---|---:|---:|:---|:---|:---|\n")

	for _, bty := range matched {
		idStr := strconv.FormatUint(bty.ID, 10)
		titleSafe := escrowmath.SanitizeMarkdownCell(bty.Title)
		settledCount := 0
		for _, m := range bty.Milestones {
			if m.Status.IsTerminal() {
				settledCount++
			}
		}
		deadlineText := "#" + strconv.FormatInt(bty.DeadlineHeight, 10)
		if st.CurrentHeight > bty.DeadlineHeight {
			deadlineText += " (EXPIRED)"
		} else {
			rem := bty.DeadlineHeight - st.CurrentHeight
			deadlineText += " (+" + strconv.FormatInt(rem, 10) + " blk)"
		}

		b.WriteString("| #")
		b.WriteString(idStr)
		b.WriteString(" | [")
		b.WriteString(titleSafe)
		b.WriteString("](")
		b.WriteString(currentRelPath())
		b.WriteString(":bounty/")
		b.WriteString(idStr)
		b.WriteString(") | `")
		b.WriteString(strings.ToUpper(bty.Category()))
		b.WriteString("` | ")
		b.WriteString(strconv.FormatInt(bty.TotalFunded, 10))
		b.WriteString(" ugnot | ")
		b.WriteString(strconv.FormatInt(bty.RemainingEscrow, 10))
		b.WriteString(" ugnot | ")
		b.WriteString(strconv.Itoa(settledCount))
		b.WriteByte('/')
		b.WriteString(strconv.Itoa(len(bty.Milestones)))
		b.WriteString(" settled | ")
		b.WriteString(deadlineText)
		b.WriteString(" | `")
		b.WriteString(shortAddr(bty.Creator))
		b.WriteString("` |\n")
	}

	return b.String()
}

func renderBountyDetail(id uint64) string {
	bty, ok := bounties[id]
	if !ok {
		return renderNotFound("Bounty #" + strconv.FormatUint(id, 10) + " does not exist.")
	}

	nowHeight := runtime.ChainHeight()
	idStr := strconv.FormatUint(bty.ID, 10)
	expired := nowHeight > bty.DeadlineHeight

	var b strings.Builder
	b.WriteString(renderNav(""))
	b.WriteString("## Bounty #")
	b.WriteString(idStr)
	b.WriteString(": ")
	b.WriteString(escrowmath.SanitizeMarkdownCell(bty.Title))
	b.WriteString("\n\n")

	if bty.Description != "" {
		b.WriteString("> ")
		b.WriteString(escrowmath.SanitizeMarkdownCell(bty.Description))
		b.WriteString("\n\n")
	}

	arbiterLabel := "_None (direct approval + timeout refund only)_"
	if bty.Arbiter != "" {
		arbiterLabel = "`" + string(bty.Arbiter) + "` (0% fee; grace window +" + strconv.FormatInt(ArbiterGraceBlocks, 10) + " blocks)"
	}

	deadlineState := strconv.FormatInt(bty.DeadlineHeight-nowHeight, 10) + " blocks remaining"
	if expired {
		deadlineState = "**EXPIRED** (timeout refunds unlocked)"
	}

	b.WriteString("| Field | Value |\n")
	b.WriteString("|:---|:---|\n")
	b.WriteString("| **Status** | `" + strings.ToUpper(bty.Category()) + "` |\n")
	b.WriteString("| **Creator** | `" + string(bty.Creator) + "` |\n")
	b.WriteString("| **Neutral Arbiter** | " + arbiterLabel + " |\n")
	b.WriteString("| **Total Funded** | `" + escrowmath.FormatUgnot(bty.TotalFunded) + "` |\n")
	b.WriteString("| **Remaining Escrow** | `" + escrowmath.FormatUgnot(bty.RemainingEscrow) + "` |\n")
	b.WriteString("| **Released / Refunded** | `" + strconv.FormatInt(bty.ReleasedTotal, 10) + " ugnot` / `" + strconv.FormatInt(bty.RefundedTotal, 10) + " ugnot` |\n")
	b.WriteString("| **Deadline Height** | `#" + strconv.FormatInt(bty.DeadlineHeight, 10) + "` (" + deadlineState + ", current `#" + strconv.FormatInt(nowHeight, 10) + "`) |\n\n")

	b.WriteString("### Milestones\n\n")
	b.WriteString("| # | Title | Amount | Status | Contributor | Proof / Resolution | Actions |\n")
	b.WriteString("|---:|:---|---:|:---|:---|:---|:---|\n")

	for _, m := range bty.Milestones {
		idxStr := strconv.Itoa(m.Index)
		statusText := "`" + m.Status.Badge() + "`"
		if m.Disputed {
			statusText += " `DISPUTED`"
		}

		contribText := "-"
		if m.Contributor != "" {
			contribText = "`" + shortAddr(m.Contributor) + "`"
		}

		proofText := "-"
		if m.ProofURI != "" {
			proofText = "`" + escrowmath.SanitizeMarkdownCell(m.ProofURI) + "`"
		}
		if m.ResolutionNote != "" {
			if proofText == "-" {
				proofText = escrowmath.SanitizeMarkdownCell(m.ResolutionNote)
			} else {
				proofText += " — " + escrowmath.SanitizeMarkdownCell(m.ResolutionNote)
			}
		}

		actions := buildMilestoneActions(bty, m, idStr, idxStr, nowHeight)

		b.WriteString("| ")
		b.WriteString(idxStr)
		b.WriteString(" | ")
		b.WriteString(escrowmath.SanitizeMarkdownCell(m.Title))
		b.WriteString(" | ")
		b.WriteString(strconv.FormatInt(m.Amount, 10))
		b.WriteString(" ugnot | ")
		b.WriteString(statusText)
		b.WriteString(" | ")
		b.WriteString(contribText)
		b.WriteString(" | ")
		b.WriteString(proofText)
		b.WriteString(" | ")
		b.WriteString(actions)
		b.WriteString(" |\n")
	}

	b.WriteString("\n[Back to All Bounties](")
	b.WriteString(currentRelPath())
	b.WriteString(")\n")
	return b.String()
}

func buildMilestoneActions(bty *Bounty, m *Milestone, idStr, idxStr string, nowHeight int64) string {
	if m.Status.IsTerminal() {
		return "Settled (`" + strconv.FormatInt(m.PayoutContributor, 10) + "` contrib / `" + strconv.FormatInt(m.PayoutCreator, 10) + "` creator)"
	}

	rel := currentRelPath()
	links := make([]string, 0, 4)
	switch m.Status {
	case escrowmath.StatusOpen:
		if nowHeight <= bty.DeadlineHeight {
			claimURL := escrowmath.BuildHelpLink(rel, "ClaimMilestone", "bountyID", idStr, "milestoneIdx", idxStr)
			links = append(links, "[Claim]("+claimURL+")")
		}
		cancelURL := escrowmath.BuildHelpLink(rel, "CancelOpenMilestone", "bountyID", idStr, "milestoneIdx", idxStr)
		links = append(links, "[Cancel]("+cancelURL+")")

	case escrowmath.StatusClaimed:
		if nowHeight <= bty.DeadlineHeight {
			submitURL := escrowmath.BuildHelpLink(
				rel,
				"SubmitDeliverable",
				"bountyID", idStr,
				"milestoneIdx", idxStr,
				"proofURI", "https://github.com/org/repo/commit/sha",
			)
			links = append(links, "[Submit Proof]("+submitURL+")")
		}

	case escrowmath.StatusSubmitted:
		approveURL := escrowmath.BuildHelpLink(rel, "ApproveMilestone", "bountyID", idStr, "milestoneIdx", idxStr)
		links = append(links, "[Approve & Pay]("+approveURL+")")
		if bty.Arbiter != "" && !m.Disputed {
			disputeURL := escrowmath.BuildHelpLink(
				rel,
				"OpenDispute",
				"bountyID", idStr,
				"milestoneIdx", idxStr,
				"reason", "Deliverable scope discrepancy",
			)
			links = append(links, "[Open Dispute]("+disputeURL+")")
		}
		if bty.Arbiter != "" && m.Disputed {
			resolveURL := escrowmath.BuildHelpLink(
				rel,
				"ResolveDispute",
				"bountyID", idStr,
				"milestoneIdx", idxStr,
				"contributorBps", "5000",
				"rationale", "Partial milestone completion",
			)
			links = append(links, "[Arbiter Split]("+resolveURL+")")
		}
	}

	refundUnlockHeight := bty.DeadlineHeight
	if m.Disputed {
		refundUnlockHeight += ArbiterGraceBlocks
	}
	if nowHeight > refundUnlockHeight {
		timeoutURL := escrowmath.BuildHelpLink(rel, "ClaimTimeoutRefund", "bountyID", idStr, "milestoneIdx", idxStr)
		links = append(links, "[Timeout Refund]("+timeoutURL+")")
	}

	if len(links) == 0 {
		return "_Awaiting deadline or review_"
	}
	return strings.Join(links, " · ")
}

func renderStats() string {
	st := computeStats()
	var b strings.Builder
	b.WriteString(renderNav("stats"))
	b.WriteString("## Protocol Solvency & Telemetry\n\n")
	b.WriteString("| Metric | Value |\n")
	b.WriteString("|:---|---:|\n")
	b.WriteString("| **On-Chain Realm `ugnot` Balance** | `" + escrowmath.FormatUgnot(st.RealmBalanceUgnot) + "` |\n")
	b.WriteString("| **Tracked Locked Escrow** | `" + escrowmath.FormatUgnot(st.TotalLockedUgnot) + "` |\n")
	if st.Solvent {
		b.WriteString("| **Solvency Invariant (`balance >= locked`)** | `PASS` |\n")
	} else {
		b.WriteString("| **Solvency Invariant (`balance >= locked`)** | `FAIL` |\n")
	}
	b.WriteString("| **Total Released to Contributors** | `" + escrowmath.FormatUgnot(st.TotalReleasedUgnot) + "` |\n")
	b.WriteString("| **Total Refunded to Creators** | `" + escrowmath.FormatUgnot(st.TotalRefundedUgnot) + "` |\n")
	b.WriteString("| **Total Bounties (Open / Disputed / Completed)** | `" + strconv.Itoa(st.TotalBounties) + "` (`" + strconv.Itoa(st.OpenBounties) + "` / `" + strconv.Itoa(st.DisputedBounties) + "` / `" + strconv.Itoa(st.CompletedBounties) + "`) |\n")
	b.WriteString("| **Total Milestones (Claimable Now)** | `" + strconv.Itoa(st.TotalMilestones) + "` (`" + strconv.Itoa(st.OpenMilestones) + "`) |\n")
	b.WriteString("| **Disputes Settled by Neutral Arbiters** | `" + strconv.FormatInt(st.TotalDisputesResolved, 10) + "` |\n")
	b.WriteString("| **Current Block Height** | `#" + strconv.FormatInt(st.CurrentHeight, 10) + "` |\n\n")

	pkg := currentPkgPath()
	b.WriteString("### Zero-Gas AI-Agent ABCI Query Expressions (`vm/qeval`)\n\n")
	b.WriteString("```text\n")
	b.WriteString(pkg + `.GetStatsJSON()` + "\n")
	b.WriteString(pkg + `.ListBountiesJSON("open", 0, 20)` + "\n")
	b.WriteString(pkg + `.GetOpenMilestonesJSON(20)` + "\n")
	b.WriteString(pkg + `.GetBountyJSON(1)` + "\n")
	b.WriteString("```\n")
	return b.String()
}

func renderHelp() string {
	var b strings.Builder
	b.WriteString(renderNav("help"))
	b.WriteString("## How OnyxEscrow Works\n\n")
	b.WriteString("1. **Fund a Bounty (`CreateBounty`):** Creator sends exact `ugnot` matching the sum of milestone amounts, sets a block-height deadline, and optionally assigns a neutral arbiter (who earns `0` fee and cannot be the creator or contributor).\n")
	b.WriteString("2. **Claim & Deliver (`ClaimMilestone` -> `SubmitDeliverable`):** A contributor claims an open milestone before the deadline and posts an auditable deliverable hash, commit URL, or IPFS CID.\n")
	b.WriteString("3. **Approve & Pay (`ApproveMilestone`):** Creator accepts the deliverable; the realm updates accounting first (Checks-Effects-Interactions) and releases 100% of milestone `ugnot` to the contributor.\n")
	b.WriteString("4. **Neutral Arbitration (`OpenDispute` -> `ResolveDispute`):** Either party may flag a submitted milestone for the assigned arbiter, who splits funds via basis points (`0..10000`) using overflow-proof 128-bit math (`contributor + creator == amount`, arbiter gets `0`).\n")
	b.WriteString("5. **Permissionless Timeout Refund (`ClaimTimeoutRefund`):** Once the deadline passes (plus `" + strconv.FormatInt(ArbiterGraceBlocks, 10) + "` grace blocks if disputed), anyone can trigger refund strictly back to the creator.\n\n")

	b.WriteString("### Example `gnokey` Call (Onyx Testnet `onyx-1`)\n\n")
	b.WriteString("```bash\n")
	b.WriteString("gnokey maketx call \\\n")
	b.WriteString("  -pkgpath \"" + currentPkgPath() + "\" \\\n")
	b.WriteString("  -func \"CreateBounty\" \\\n")
	b.WriteString("  -args \"Build Telemetry Indexer\" \\\n")
	b.WriteString("  -args \"Ship unit-tested ABCI indexer with docs\" \\\n")
	b.WriteString("  -args \"500000,1000000\" \\\n")
	b.WriteString("  -args \"Core Parser|CLI & Tests\" \\\n")
	b.WriteString("  -args \"5000\" \\\n")
	b.WriteString("  -args \"\" \\\n")
	b.WriteString("  -send \"1500000ugnot\" \\\n")
	b.WriteString("  -gas-fee 1000000ugnot -gas-wanted 5000000 \\\n")
	b.WriteString("  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \\\n")
	b.WriteString("  -broadcast mykey\n")
	b.WriteString("```\n")
	return b.String()
}

func renderNotFound(msg string) string {
	var b strings.Builder
	b.WriteString(renderNav(""))
	b.WriteString("## Not Found\n\n")
	b.WriteString(msg)
	b.WriteString("\n\n[Return to Dashboard](")
	b.WriteString(currentRelPath())
	b.WriteString(")\n")
	return b.String()
}

func shortAddr(a address) string {
	s := string(a)
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "..." + s[len(s)-4:]
}
