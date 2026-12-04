package vault

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"strings"
	"testing"

	"gno.land/p/onyxescrow/escrowmath"
)

const (
	addrCreator     = address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	addrContributor = address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")
	addrArbiter     = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	addrStranger    = address("g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj")
)

func resetVaultState() {
	nextBountyID = 0
	bountyOrder = nil
	bounties = make(map[uint64]*Bounty)
	totalLockedUgnot = 0
	totalReleasedUgnot = 0
	totalRefundedUgnot = 0
	totalDisputesResolved = 0
	deployedPkgPath = RealmPkgPath
	deployedRelPath = "/r/onyxescrow/vault"
}

func realmAddress() address {
	return chain.PackageAddress(RealmPkgPath)
}

func ugnotBalance(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, escrowmath.DenomUgnot)
}

func fundAndCreateBounty(
	cur realm,
	creator address,
	title, desc, amountsCSV, titlesPipe string,
	timeoutBlocks int64,
	arbiter address,
	sendUgnot int64,
) uint64 {
	testing.SetRealm(testing.NewUserRealm(creator))
	if sendUgnot > 0 {
		coins := chain.NewCoins(chain.NewCoin(escrowmath.DenomUgnot, sendUgnot))
		testing.IssueCoins(realmAddress(), coins)
		testing.SetOriginSend(coins)
	} else {
		testing.SetOriginSend(nil)
	}
	return CreateBounty(cross(cur), title, desc, amountsCSV, titlesPipe, timeoutBlocks, arbiter)
}

func expectPanicContains(t *testing.T, want string, fn func()) {
	rec := revive(fn)
	if rec == nil {
		t.Fatalf("expected abort containing %q, but did not abort", want)
	}
	var msg string
	switch v := rec.(type) {
	case string:
		msg = v
	case error:
		msg = v.Error()
	default:
		msg = "unknown panic type"
	}
	if !strings.Contains(msg, want) {
		t.Fatalf("abort %q does not contain %q", msg, want)
	}
}

func TestHappyPathMultiMilestoneLifecycle(cur realm, t *testing.T) {
	resetVaultState()
	testing.SetHeight(100)

	contribBefore := ugnotBalance(addrContributor)
	creatorBefore := ugnotBalance(addrCreator)
	realmBefore := ugnotBalance(realmAddress())

	id := fundAndCreateBounty(
		cur,
		addrCreator,
		"Build Indexer Pipeline",
		"Two milestones with deterministic test coverage",
		"400000,600000",
		"Spec & Parser|ABCI Client & Tests",
		500,
		addrArbiter,
		1000000,
	)

	if id != 1 {
		t.Fatalf("expected bounty id 1, got %d", id)
	}
	if GetBountyCount() != 1 {
		t.Fatalf("expected bounty count 1, got %d", GetBountyCount())
	}

	solvent, bal, locked := VerifySolvency()
	if !solvent || locked != 1000000 || bal < realmBefore+1000000 {
		t.Fatalf("solvency mismatch after create: solvent=%v bal=%d locked=%d", solvent, bal, locked)
	}

	// Contributor claims milestone 0 and submits deliverable.
	testing.SetRealm(testing.NewUserRealm(addrContributor))
	ClaimMilestone(cross(cur), id, 0)
	SubmitDeliverable(cross(cur), id, 0, "https://github.com/org/repo/commit/1111aaaa")

	// Creator approves milestone 0 -> 400000 ugnot released.
	testing.SetRealm(testing.NewUserRealm(addrCreator))
	ApproveMilestone(cross(cur), id, 0)

	if got := ugnotBalance(addrContributor) - contribBefore; got != 400000 {
		t.Fatalf("expected contributor +400000 ugnot, got %d", got)
	}
	if totalLockedUgnot != 600000 || totalReleasedUgnot != 400000 {
		t.Fatalf("unexpected totals after m0: locked=%d released=%d", totalLockedUgnot, totalReleasedUgnot)
	}

	// Contributor claims & submits milestone 1; creator approves -> 600000 ugnot released.
	testing.SetRealm(testing.NewUserRealm(addrContributor))
	ClaimMilestone(cross(cur), id, 1)
	SubmitDeliverable(cross(cur), id, 1, "ipfs://bafybeigdyrzt5sfp7udm7hu76uh7y26nf3efuylqabf3oclgtqy55fbzdi")

	testing.SetRealm(testing.NewUserRealm(addrCreator))
	ApproveMilestone(cross(cur), id, 1)

	if got := ugnotBalance(addrContributor) - contribBefore; got != 1000000 {
		t.Fatalf("expected contributor +1000000 ugnot total, got %d", got)
	}
	if got := ugnotBalance(addrCreator) - creatorBefore; got != 0 {
		t.Fatalf("expected creator delta 0, got %d", got)
	}
	if totalLockedUgnot != 0 || totalReleasedUgnot != 1000000 {
		t.Fatalf("expected 0 locked and 1000000 released, got locked=%d released=%d", totalLockedUgnot, totalReleasedUgnot)
	}

	bty := mustGetBounty(id)
	if !bty.IsCompleted() || bty.Category() != "completed" || bty.RemainingEscrow != 0 {
		t.Fatalf("bounty should be completed with 0 remaining escrow")
	}

	solvent, _, locked = VerifySolvency()
	if !solvent || locked != 0 {
		t.Fatalf("expected solvent with 0 locked, got solvent=%v locked=%d", solvent, locked)
	}
}

func TestFundingAndOriginGuards(cur realm, t *testing.T) {
	resetVaultState()
	testing.SetHeight(200)

	// Zero funding rejected.
	expectPanicContains(t, "must send exact total ugnot funding", func() {
		fundAndCreateBounty(cur, addrCreator, "Zero Fund", "desc", "500000", "M1", 100, "", 0)
	})

	// Underfunding rejected.
	testing.SetRealm(testing.NewUserRealm(addrCreator))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 499999)))
	expectPanicContains(t, "must send exact total ugnot funding", func() {
		CreateBounty(cross(cur), "Underfund", "desc", "500000", "M1", 100, "")
	})

	// Overfunding rejected (prevents stray trapped coins).
	testing.SetRealm(testing.NewUserRealm(addrCreator))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 500001)))
	expectPanicContains(t, "must send exact total ugnot funding", func() {
		CreateBounty(cross(cur), "Overfund", "desc", "500000", "M1", 100, "")
	})

	// Wrong denom rejected.
	testing.SetRealm(testing.NewUserRealm(addrCreator))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("uatom", 500000)))
	expectPanicContains(t, "must send exact total ugnot funding", func() {
		CreateBounty(cross(cur), "Wrong Denom", "desc", "500000", "M1", 100, "")
	})

	// Multi-denom rejected.
	testing.SetRealm(testing.NewUserRealm(addrCreator))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 500000), chain.NewCoin("ufoo", 1)))
	expectPanicContains(t, "must send exact total ugnot funding", func() {
		CreateBounty(cross(cur), "Multi Denom", "desc", "500000", "M1", 100, "")
	})

	// Creator cannot appoint self as neutral arbiter.
	expectPanicContains(t, "arbiter must be neutral", func() {
		fundAndCreateBounty(cur, addrCreator, "Self Arbiter", "desc", "500000", "M1", 100, addrCreator, 500000)
	})

	// Non-EOA caller (code realm) rejected to prevent OriginSend phishing.
	// Call SetRealm in the frame owning `cur` so cross(cur) carries the code-realm caller.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/attacker/proxy"))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 500000)))
	expectPanicContains(t, "must be called directly by an EOA", func() {
		CreateBounty(cross(cur), "Phish", "desc", "500000", "M1", 100, "")
	})
}

func TestAuthorizationAndDoubleClaimGuards(cur realm, t *testing.T) {
	resetVaultState()
	testing.SetHeight(300)

	id := fundAndCreateBounty(
		cur,
		addrCreator,
		"Auth Test Bounty",
		"Verify strict role boundaries",
		"300000,200000",
		"M1|M2",
		400,
		addrArbiter,
		500000,
	)

	// Creator cannot claim own milestone.
	testing.SetRealm(testing.NewUserRealm(addrCreator))
	expectPanicContains(t, "creator cannot claim own milestone", func() {
		ClaimMilestone(cross(cur), id, 0)
	})

	// Neutral arbiter cannot claim milestone.
	testing.SetRealm(testing.NewUserRealm(addrArbiter))
	expectPanicContains(t, "neutral arbiter cannot claim milestone", func() {
		ClaimMilestone(cross(cur), id, 0)
	})

	// Contributor claims milestone 0.
	testing.SetRealm(testing.NewUserRealm(addrContributor))
	ClaimMilestone(cross(cur), id, 0)

	// Double-claim rejected (both by same contributor and by stranger).
	expectPanicContains(t, "milestone cannot be claimed", func() {
		ClaimMilestone(cross(cur), id, 0)
	})
	testing.SetRealm(testing.NewUserRealm(addrStranger))
	expectPanicContains(t, "milestone cannot be claimed", func() {
		ClaimMilestone(cross(cur), id, 0)
	})

	// Stranger cannot submit deliverable for contributor's milestone.
	expectPanicContains(t, "only assigned contributor", func() {
		SubmitDeliverable(cross(cur), id, 0, "https://example.com/fake")
	})

	// Creator cannot cancel milestone once claimed.
	testing.SetRealm(testing.NewUserRealm(addrCreator))
	expectPanicContains(t, "only unclaimed open milestones", func() {
		CancelOpenMilestone(cross(cur), id, 0)
	})

	// Creator cannot approve before deliverable is submitted.
	expectPanicContains(t, "milestone cannot be approved", func() {
		ApproveMilestone(cross(cur), id, 0)
	})

	// Contributor submits valid deliverable.
	testing.SetRealm(testing.NewUserRealm(addrContributor))
	SubmitDeliverable(cross(cur), id, 0, "sha256:abcdef0123456789")

	// Double-submit rejected.
	expectPanicContains(t, "deliverable cannot be submitted", func() {
		SubmitDeliverable(cross(cur), id, 0, "sha256:second")
	})

	// Stranger & contributor cannot approve milestone.
	expectPanicContains(t, "only bounty creator", func() {
		ApproveMilestone(cross(cur), id, 0)
	})
	testing.SetRealm(testing.NewUserRealm(addrStranger))
	expectPanicContains(t, "only bounty creator", func() {
		ApproveMilestone(cross(cur), id, 0)
	})

	// Creator approves milestone 0 -> double-approve rejected.
	testing.SetRealm(testing.NewUserRealm(addrCreator))
	ApproveMilestone(cross(cur), id, 0)
	expectPanicContains(t, "milestone cannot be approved", func() {
		ApproveMilestone(cross(cur), id, 0)
	})

	// Creator can still cleanly cancel unclaimed milestone 1.
	creatorBefore := ugnotBalance(addrCreator)
	CancelOpenMilestone(cross(cur), id, 1)
	if got := ugnotBalance(addrCreator) - creatorBefore; got != 200000 {
		t.Fatalf("expected creator refund 200000 ugnot on cancel, got %d", got)
	}
	// Double cancel rejected.
	expectPanicContains(t, "only unclaimed open milestones", func() {
		CancelOpenMilestone(cross(cur), id, 1)
	})
}

func TestPermissionlessTimeoutRefundAndArbiterGrace(cur realm, t *testing.T) {
	resetVaultState()
	testing.SetHeight(1000)

	id := fundAndCreateBounty(
		cur,
		addrCreator,
		"Timeout & Grace Test",
		"Ensure permissionless refund strictly pays creator",
		"250000,750000",
		"Undisputed|Disputed",
		50, // deadline = 1050
		addrArbiter,
		1000000,
	)

	// Claim and submit milestone 1, then open a dispute.
	testing.SetRealm(testing.NewUserRealm(addrContributor))
	ClaimMilestone(cross(cur), id, 1)
	SubmitDeliverable(cross(cur), id, 1, "https://github.com/org/repo/pull/42")
	OpenDispute(cross(cur), id, 1, "Creator unresponsive on PR")

	// Before deadline (height 1050 inclusive), timeout refund MUST revert.
	testing.SetHeight(1050)
	testing.SetRealm(testing.NewUserRealm(addrStranger))
	expectPanicContains(t, "timeout deadline not yet reached", func() {
		ClaimTimeoutRefund(cross(cur), id, 0)
	})

	// Advance past deadline (1051): stranger triggers permissionless refund on milestone 0.
	// Funds MUST go strictly to addrCreator, NOT addrStranger.
	testing.SetHeight(1051)
	creatorBefore := ugnotBalance(addrCreator)
	strangerBefore := ugnotBalance(addrStranger)
	testing.SetRealm(testing.NewUserRealm(addrStranger))
	ClaimTimeoutRefund(cross(cur), id, 0)

	if got := ugnotBalance(addrCreator) - creatorBefore; got != 250000 {
		t.Fatalf("expected creator +250000 ugnot on timeout, got %d", got)
	}
	if got := ugnotBalance(addrStranger) - strangerBefore; got != 0 {
		t.Fatalf("permissionless keeper must receive 0 ugnot, got %d", got)
	}

	// Disputed milestone 1 is protected during ArbiterGraceBlocks (until 1050 + 1000 = 2050).
	expectPanicContains(t, "timeout deadline not yet reached", func() {
		ClaimTimeoutRefund(cross(cur), id, 1)
	})

	// Once height exceeds 2050 (unresponsive arbiter), permissionless refund unblocks creator!
	testing.SetHeight(1050 + ArbiterGraceBlocks + 1)
	creatorBefore2 := ugnotBalance(addrCreator)
	testing.SetRealm(testing.NewUserRealm(addrStranger))
	ClaimTimeoutRefund(cross(cur), id, 1)

	if got := ugnotBalance(addrCreator) - creatorBefore2; got != 750000 {
		t.Fatalf("expected creator +750000 ugnot after arbiter grace expiry, got %d", got)
	}
	if totalLockedUgnot != 0 || totalRefundedUgnot != 1000000 {
		t.Fatalf("expected locked=0 refunded=1000000, got locked=%d refunded=%d", totalLockedUgnot, totalRefundedUgnot)
	}
}

func TestNeutralArbiterSplitValueConservation(cur realm, t *testing.T) {
	resetVaultState()
	testing.SetHeight(500)

	// Three milestones testing partial split (3333 bps), odd 1-ugnot split (5000 bps), and 100% creator (0 bps).
	id := fundAndCreateBounty(
		cur,
		addrCreator,
		"Arbitration Conservation Suite",
		"Verify 100% value conservation and 0 arbiter fee",
		"1000000,1,333333",
		"Partial 33.33%|Odd 1 ugnot|Full Creator Refund",
		500,
		addrArbiter,
		1333334,
	)

	// Claim and submit all 3 milestones, then open disputes.
	for i := 0; i < 3; i++ {
		testing.SetRealm(testing.NewUserRealm(addrContributor))
		ClaimMilestone(cross(cur), id, i)
		SubmitDeliverable(cross(cur), id, i, "https://github.com/org/repo/commit/m"+string(rune('0'+i)))
	}

	// Stranger cannot open dispute.
	testing.SetRealm(testing.NewUserRealm(addrStranger))
	expectPanicContains(t, "only creator or assigned contributor", func() {
		OpenDispute(cross(cur), id, 0, "spam")
	})

	// Arbiter cannot resolve before dispute is opened.
	testing.SetRealm(testing.NewUserRealm(addrArbiter))
	expectPanicContains(t, "milestone is not disputed", func() {
		ResolveDispute(cross(cur), id, 0, 5000, "premature")
	})

	// Creator opens disputes on 0 & 2; contributor opens dispute on 1.
	testing.SetRealm(testing.NewUserRealm(addrCreator))
	OpenDispute(cross(cur), id, 0, "Partial scope delivered")
	OpenDispute(cross(cur), id, 2, "Deliverable failed acceptance tests")
	testing.SetRealm(testing.NewUserRealm(addrContributor))
	OpenDispute(cross(cur), id, 1, "Requesting neutral review")

	// Non-arbiter cannot resolve.
	testing.SetRealm(testing.NewUserRealm(addrCreator))
	expectPanicContains(t, "only designated neutral arbiter", func() {
		ResolveDispute(cross(cur), id, 0, 1000, "biased")
	})

	contribStart := ugnotBalance(addrContributor)
	creatorStart := ugnotBalance(addrCreator)
	arbiterStart := ugnotBalance(addrArbiter)

	// Arbiter resolves:
	// m0: 1000000 @ 3333 bps -> contrib 333300, creator 666700
	// m1: 1 @ 5000 bps -> contrib 0, creator 1
	// m2: 333333 @ 0 bps -> contrib 0, creator 333333
	testing.SetRealm(testing.NewUserRealm(addrArbiter))
	expectPanicContains(t, "invalid arbiter split", func() {
		ResolveDispute(cross(cur), id, 0, 10001, "bps overflow")
	})

	ResolveDispute(cross(cur), id, 0, 3333, "33.33% milestone credit")
	ResolveDispute(cross(cur), id, 1, 5000, "1 ugnot rounding check")
	ResolveDispute(cross(cur), id, 2, 0, "0% credit, full refund")

	// Double resolution rejected.
	expectPanicContains(t, "milestone is not disputed", func() {
		ResolveDispute(cross(cur), id, 0, 5000, "replay")
	})

	contribDelta := ugnotBalance(addrContributor) - contribStart
	creatorDelta := ugnotBalance(addrCreator) - creatorStart
	arbiterDelta := ugnotBalance(addrArbiter) - arbiterStart

	if contribDelta != 333300 {
		t.Fatalf("expected contributor delta 333300, got %d", contribDelta)
	}
	if creatorDelta != 666700+1+333333 {
		t.Fatalf("expected creator delta 1000034, got %d", creatorDelta)
	}
	if arbiterDelta != 0 {
		t.Fatalf("neutral arbiter MUST receive strictly 0 ugnot, got %d", arbiterDelta)
	}
	if contribDelta+creatorDelta != 1333334 {
		t.Fatalf("100%% value conservation violated: %d + %d != 1333334", contribDelta, creatorDelta)
	}
	if totalLockedUgnot != 0 || totalDisputesResolved != 3 {
		t.Fatalf("unexpected final accounting: locked=%d disputes=%d", totalLockedUgnot, totalDisputesResolved)
	}
}

func TestRenderAndStructuredAgentJSONQueries(cur realm, t *testing.T) {
	resetVaultState()
	testing.SetHeight(42)

	// Empty state renders cleanly.
	empty := Render("")
	if !strings.Contains(empty, "OnyxEscrow") || !strings.Contains(empty, "No bounties match") {
		t.Fatalf("unexpected empty render:\n%s", empty)
	}

	// Create bounty with Markdown-hostile characters to verify cell sanitization.
	id := fundAndCreateBounty(
		cur,
		addrCreator,
		"Harden | [Evil] `Parser`",
		"Ensure zero table break",
		"500000,250000",
		"Audit|Fix",
		200,
		addrArbiter,
		750000,
	)

	// Claim & submit m0, open dispute on m0; keep m1 open.
	testing.SetRealm(testing.NewUserRealm(addrContributor))
	ClaimMilestone(cross(cur), id, 0)
	SubmitDeliverable(cross(cur), id, 0, "https://github.com/org/repo/commit/deadbeef")
	OpenDispute(cross(cur), id, 0, "Scope clarification")

	root := Render("")
	if !strings.Contains(root, `Harden \| \[Evil\] 'Parser'`) {
		t.Fatalf("expected sanitized title in root render:\n%s", root)
	}
	if !strings.Contains(root, "$help&func=CreateBounty") {
		t.Fatalf("missing gnoweb CreateBounty action link in root render")
	}

	openView := Render("open")
	if !strings.Contains(openView, "#1") {
		t.Fatalf("expected bounty #1 in /open view:\n%s", openView)
	}

	disputedView := Render("disputed")
	if !strings.Contains(disputedView, "#1") {
		t.Fatalf("expected bounty #1 in /disputed view:\n%s", disputedView)
	}

	queryFilterView := Render("?status=disputed")
	if !strings.Contains(queryFilterView, "#1") {
		t.Fatalf("expected bounty #1 in ?status=disputed view:\n%s", queryFilterView)
	}

	detail := Render("bounty/1")
	if !strings.Contains(detail, "ResolveDispute") || !strings.Contains(detail, "ClaimMilestone") {
		t.Fatalf("expected gnoweb ResolveDispute & ClaimMilestone action links in detail view:\n%s", detail)
	}

	stats := Render("stats")
	if !strings.Contains(stats, "Solvency Invariant") || !strings.Contains(stats, "PASS") {
		t.Fatalf("expected PASS solvency proof in /stats:\n%s", stats)
	}

	help := Render("help")
	if !strings.Contains(help, "gnokey maketx call") || !strings.Contains(help, "onyx-1") {
		t.Fatalf("expected onyx-1 gnokey instructions in /help:\n%s", help)
	}

	missing := Render("bounty/999")
	if !strings.Contains(missing, "does not exist") {
		t.Fatalf("expected not found message for bounty/999:\n%s", missing)
	}

	// Verify structured AI-agent JSON outputs.
	statsJSON := GetStatsJSON()
	if !strings.Contains(statsJSON, `"totalBounties":1`) || !strings.Contains(statsJSON, `"openMilestones":1`) || !strings.Contains(statsJSON, `"solvent":true`) {
		t.Fatalf("unexpected GetStatsJSON: %s", statsJSON)
	}

	listJSON := ListBountiesJSON("open", 0, 10)
	if !strings.Contains(listJSON, `"totalMatched":1`) || !strings.Contains(listJSON, `"totalFundedUgnot":750000`) {
		t.Fatalf("unexpected ListBountiesJSON: %s", listJSON)
	}

	bountyJSON := GetBountyJSON(1)
	if !strings.Contains(bountyJSON, `"disputed":true`) || !strings.Contains(bountyJSON, `"proofURI":"https://github.com/org/repo/commit/deadbeef"`) {
		t.Fatalf("unexpected GetBountyJSON: %s", bountyJSON)
	}

	notFoundJSON := GetBountyJSON(999)
	if notFoundJSON != `{"error":"not_found"}` {
		t.Fatalf("unexpected GetBountyJSON(999): %s", notFoundJSON)
	}

	openFeedJSON := GetOpenMilestonesJSON(10)
	if !strings.Contains(openFeedJSON, `"milestoneIndex":1`) || !strings.Contains(openFeedJSON, `"amountUgnot":250000`) {
		t.Fatalf("unexpected GetOpenMilestonesJSON: %s", openFeedJSON)
	}
	if strings.Contains(openFeedJSON, `"milestoneIndex":0`) {
		t.Fatalf("claimed/submitted milestone 0 must not appear in open milestones feed: %s", openFeedJSON)
	}

	// Verify current height matches test context.
	if runtime.ChainHeight() != 42 {
		t.Fatalf("unexpected chain height %d", runtime.ChainHeight())
	}
}

func TestNoArbiterAndExpiredActionGuards(cur realm, t *testing.T) {
	resetVaultState()
	testing.SetHeight(700)

	// Solvency guard rejects funding when realm balance does not cover declared OriginSend.
	testing.SetRealm(testing.NewUserRealm(addrCreator))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 999999999)))
	expectPanicContains(t, "insufficient realm ugnot balance", func() {
		CreateBounty(cross(cur), "Unsolvent Send", "desc", "999999999", "M1", 100, "")
	})

	// Bounty with no arbiter rejects OpenDispute cleanly.
	id := fundAndCreateBounty(
		cur,
		addrCreator,
		"No Arbiter Bounty",
		"Direct approve or timeout only",
		"100000,100000",
		"M0|M1",
		20, // deadline = 720
		"",
		200000,
	)

	testing.SetRealm(testing.NewUserRealm(addrContributor))
	ClaimMilestone(cross(cur), id, 0)
	SubmitDeliverable(cross(cur), id, 0, "sha256:deliverable0")

	expectPanicContains(t, "bounty has no assigned arbiter", func() {
		OpenDispute(cross(cur), id, 0, "no arbiter")
	})

	// Advance past deadline (721): claiming open M1 or submitting after deadline panics.
	testing.SetRealm(testing.NewUserRealm(addrContributor))
	ClaimMilestone(cross(cur), id, 1)
	testing.SetHeight(721)
	expectPanicContains(t, "bounty deadline has expired", func() {
		SubmitDeliverable(cross(cur), id, 1, "sha256:late")
	})

	id2 := fundAndCreateBounty(cur, addrCreator, "Short Window", "desc", "50000", "M0", 5, "", 50000)
	testing.SetHeight(727)
	testing.SetRealm(testing.NewUserRealm(addrContributor))
	expectPanicContains(t, "bounty deadline has expired", func() {
		ClaimMilestone(cross(cur), id2, 0)
	})
}

func TestPaginationAndMultiStateFiltering(cur realm, t *testing.T) {
	resetVaultState()
	testing.SetHeight(100)

	// Bounty 1: completed
	b1 := fundAndCreateBounty(cur, addrCreator, "Bounty One", "completed", "100000", "Only", 500, "", 100000)
	testing.SetRealm(testing.NewUserRealm(addrContributor))
	ClaimMilestone(cross(cur), b1, 0)
	SubmitDeliverable(cross(cur), b1, 0, "https://example.com/1")
	testing.SetRealm(testing.NewUserRealm(addrCreator))
	ApproveMilestone(cross(cur), b1, 0)

	// Bounty 2: disputed
	b2 := fundAndCreateBounty(cur, addrCreator, "Bounty Two", "disputed", "200000", "Only", 500, addrArbiter, 200000)
	testing.SetRealm(testing.NewUserRealm(addrContributor))
	ClaimMilestone(cross(cur), b2, 0)
	SubmitDeliverable(cross(cur), b2, 0, "https://example.com/2")
	OpenDispute(cross(cur), b2, 0, "Need split")

	// Bounty 3: open (2 open milestones)
	fundAndCreateBounty(cur, addrCreator, "Bounty Three", "open", "150000,250000", "Part A|Part B", 500, "", 400000)

	// Bounty 4: open (1 open milestone)
	fundAndCreateBounty(cur, addrCreator, "Bounty Four", "open2", "300000", "Sole", 500, addrArbiter, 300000)

	allPage := ListBountiesJSON("all", 1, 2)
	if !strings.Contains(allPage, `"totalMatched":4`) || !strings.Contains(allPage, `"id":2`) || !strings.Contains(allPage, `"id":3`) {
		t.Fatalf("unexpected paginated ListBountiesJSON: %s", allPage)
	}
	if strings.Contains(allPage, `"id":1`) || strings.Contains(allPage, `"id":4`) {
		t.Fatalf("pagination window leaked out-of-page bounties: %s", allPage)
	}

	compView := Render("completed")
	if !strings.Contains(compView, "Bounty One") || strings.Contains(compView, "Bounty Three") {
		t.Fatalf("completed view filter mismatch:\n%s", compView)
	}

	openFeedLimited := GetOpenMilestonesJSON(2)
	if !strings.Contains(openFeedLimited, `"Part A"`) || !strings.Contains(openFeedLimited, `"Part B"`) {
		t.Fatalf("open milestones feed missing expected items: %s", openFeedLimited)
	}
	if strings.Contains(openFeedLimited, `"Sole"`) {
		t.Fatalf("open milestones feed exceeded limit=2: %s", openFeedLimited)
	}

	statsJSON := GetStatsJSON()
	if !strings.Contains(statsJSON, `"totalBounties":4`) ||
		!strings.Contains(statsJSON, `"openBounties":2`) ||
		!strings.Contains(statsJSON, `"disputedBounties":1`) ||
		!strings.Contains(statsJSON, `"completedBounties":1`) ||
		!strings.Contains(statsJSON, `"openMilestones":3`) ||
		!strings.Contains(statsJSON, `"totalLockedUgnot":900000`) ||
		!strings.Contains(statsJSON, `"totalReleasedUgnot":100000`) {
		t.Fatalf("stats JSON mismatch: %s", statsJSON)
	}
}
