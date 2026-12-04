// Package vault implements the OnyxEscrow DAO Micro-Bounty & Milestone Escrow Realm.
//
// Security invariants:
//   - Strict EOA funding verification (cur.Previous().IsUserCall() + exact ugnot OriginSend)
//   - Checks-Effects-Interactions on every coin release/refund/split
//   - Neutral arbiter split conserves 100% of milestone value (contributor + creator == amount, arbiter == 0)
//   - Permissionless timeout refund pays strictly to bounty.Creator (with grace window for active disputes)
//   - Zero persisted banker capabilities (fresh RealmSend banker constructed per payout)
package vault

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/onyxescrow/escrowmath"
)

const (
	// RealmPkgPath is the canonical deployment path used for deterministic solvency queries.
	RealmPkgPath = "gno.land/r/onyxescrow/vault"

	// ArbiterGraceBlocks gives an assigned neutral arbiter extra blocks after a
	// bounty deadline to settle an active dispute before timeout refund unblocks.
	// Prevents both premature timeout griefing and permanent fund freeze if an arbiter disappears.
	ArbiterGraceBlocks int64 = 1000
)

var (
	deployedPkgPath       string
	deployedRelPath       string
	nextBountyID          uint64
	bountyOrder           []uint64
	bounties              = make(map[uint64]*Bounty)
	totalLockedUgnot      int64
	totalReleasedUgnot    int64
	totalRefundedUgnot    int64
	totalDisputesResolved int64
)

func init() {
	p := unsafe.CurrentRealm().PkgPath()
	if p == "" {
		p = RealmPkgPath
	}
	deployedPkgPath = p
	deployedRelPath = strings.TrimPrefix(p, runtime.ChainDomain())
	if deployedRelPath == "" {
		deployedRelPath = "/r/onyxescrow/vault"
	}
}

// CreateBounty creates and funds a multi-milestone micro-bounty in ugnot.
//
// Parameters:
//   - title: concise bounty title (1..120 chars)
//   - description: bounty scope and acceptance criteria (<= 2000 chars)
//   - milestoneAmountsCSV: comma-separated positive ugnot amounts, e.g. "500000,1000000"
//   - milestoneTitlesPipe: pipe-separated titles matching amount count, or "" for defaults
//   - timeoutBlocks: positive number of blocks from current height until timeout refund unlocks
//   - arbiter: optional neutral arbiter address ("" for no arbiter; cannot equal creator)
//
// Caller MUST attach exact total ugnot via transaction send (-send <total>ugnot).
func CreateBounty(
	cur realm,
	title string,
	description string,
	milestoneAmountsCSV string,
	milestoneTitlesPipe string,
	timeoutBlocks int64,
	arbiter address,
) uint64 {
	// Reject non-EOA callers so unsafe.OriginSend() strictly describes coins
	// credited directly to this realm in this call (prevents cross-realm & maketx-run phishing).
	if !cur.Previous().IsUserCall() {
		panic("CreateBounty must be called directly by an EOA (maketx call)")
	}

	creator := cur.Previous().Address()
	if !creator.IsValid() {
		panic("invalid creator address")
	}

	if arbiter != "" {
		if !arbiter.IsValid() {
			panic("invalid arbiter address")
		}
		if arbiter == creator {
			panic("arbiter must be neutral and cannot equal creator")
		}
	}

	amounts, _, err := escrowmath.ParseMilestoneAmounts(milestoneAmountsCSV)
	if err != nil {
		panic("invalid milestone amounts: " + err.Error())
	}

	totalAmount, err := escrowmath.ValidateBountyInputs(title, description, amounts, timeoutBlocks)
	if err != nil {
		panic("invalid bounty parameters: " + err.Error())
	}

	titles, err := escrowmath.ParseMilestoneTitles(milestoneTitlesPipe, len(amounts))
	if err != nil {
		panic("invalid milestone titles: " + err.Error())
	}

	// Verify exact single-denom ugnot payment attached to transaction.
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != escrowmath.DenomUgnot || sent[0].Amount != totalAmount {
		panic("must send exact total ugnot funding: expected " + strconv.FormatInt(totalAmount, 10) + escrowmath.DenomUgnot)
	}

	nextLocked, err := escrowmath.SafeAdd(totalLockedUgnot, totalAmount)
	if err != nil {
		panic("protocol locked escrow overflow: " + err.Error())
	}

	// Solvency guard: confirm the realm's actual on-chain ugnot balance covers the new locked total.
	realmBalance := banker.NewReadonlyBanker().GetCoin(cur.Address(), escrowmath.DenomUgnot)
	if realmBalance < nextLocked {
		panic("insufficient realm ugnot balance for escrow funding")
	}

	nowHeight := runtime.ChainHeight()
	deadlineHeight, err := escrowmath.SafeAdd(nowHeight, timeoutBlocks)
	if err != nil {
		panic("deadline height overflow: " + err.Error())
	}

	nextBountyID++
	id := nextBountyID

	milestones := make([]*Milestone, len(amounts))
	for i := range amounts {
		milestones[i] = &Milestone{
			Index:  i,
			Title:  titles[i],
			Amount: amounts[i],
			Status: escrowmath.StatusOpen,
		}
	}

	bty := &Bounty{
		ID:              id,
		Title:           strings.TrimSpace(title),
		Description:     strings.TrimSpace(description),
		Creator:         creator,
		Arbiter:         arbiter,
		CreatedAtHeight: nowHeight,
		DeadlineHeight:  deadlineHeight,
		TotalFunded:     totalAmount,
		RemainingEscrow: totalAmount,
		Milestones:      milestones,
	}

	bounties[id] = bty
	bountyOrder = append(bountyOrder, id)
	totalLockedUgnot = nextLocked

	chain.Emit(
		"BountyCreated",
		"bounty_id", strconv.FormatUint(id, 10),
		"creator", string(creator),
		"arbiter", string(arbiter),
		"total_ugnot", strconv.FormatInt(totalAmount, 10),
		"milestones", strconv.Itoa(len(milestones)),
		"deadline_height", strconv.FormatInt(deadlineHeight, 10),
	)

	return id
}

// ClaimMilestone lets any eligible contributor claim an open milestone before the deadline.
func ClaimMilestone(cur realm, bountyID uint64, milestoneIdx int) {
	caller := cur.Previous().Address()
	if !caller.IsValid() {
		panic("invalid caller address")
	}

	bty, m := mustGetMilestone(bountyID, milestoneIdx)
	if caller == bty.Creator {
		panic("creator cannot claim own milestone")
	}
	if bty.Arbiter != "" && caller == bty.Arbiter {
		panic("neutral arbiter cannot claim milestone")
	}
	if err := escrowmath.ValidateTransition(m.Status, escrowmath.StatusClaimed); err != nil {
		panic("milestone cannot be claimed in status " + m.Status.String())
	}

	nowHeight := runtime.ChainHeight()
	if nowHeight > bty.DeadlineHeight {
		panic("bounty deadline has expired")
	}

	m.Status = escrowmath.StatusClaimed
	m.Contributor = caller
	m.ClaimedAtHeight = nowHeight

	chain.Emit(
		"MilestoneClaimed",
		"bounty_id", strconv.FormatUint(bountyID, 10),
		"milestone_idx", strconv.Itoa(milestoneIdx),
		"contributor", string(caller),
		"height", strconv.FormatInt(nowHeight, 10),
	)
}

// SubmitDeliverable records a deliverable commit hash, IPFS CID, or URL for a claimed milestone.
func SubmitDeliverable(cur realm, bountyID uint64, milestoneIdx int, proofURI string) {
	caller := cur.Previous().Address()
	bty, m := mustGetMilestone(bountyID, milestoneIdx)

	if caller != m.Contributor {
		panic("only assigned contributor can submit deliverable")
	}
	if err := escrowmath.ValidateTransition(m.Status, escrowmath.StatusSubmitted); err != nil {
		panic("deliverable cannot be submitted in status " + m.Status.String())
	}

	nowHeight := runtime.ChainHeight()
	if nowHeight > bty.DeadlineHeight {
		panic("bounty deadline has expired")
	}

	cleanProof, err := escrowmath.ValidateProofURI(proofURI)
	if err != nil {
		panic(err.Error())
	}

	m.Status = escrowmath.StatusSubmitted
	m.ProofURI = cleanProof
	m.SubmittedAtHeight = nowHeight

	chain.Emit(
		"DeliverableSubmitted",
		"bounty_id", strconv.FormatUint(bountyID, 10),
		"milestone_idx", strconv.Itoa(milestoneIdx),
		"contributor", string(caller),
		"proof_uri", cleanProof,
	)
}

// ApproveMilestone allows the bounty creator to accept a submitted deliverable
// and release 100% of the milestone's escrowed ugnot to the contributor.
func ApproveMilestone(cur realm, bountyID uint64, milestoneIdx int) {
	caller := cur.Previous().Address()
	bty, m := mustGetMilestone(bountyID, milestoneIdx)

	if caller != bty.Creator {
		panic("only bounty creator can approve milestone")
	}
	if err := escrowmath.ValidateTransition(m.Status, escrowmath.StatusReleased); err != nil {
		panic("milestone cannot be approved in status " + m.Status.String())
	}

	nowHeight := runtime.ChainHeight()
	payout := m.Amount
	contributor := m.Contributor

	// Effects before interactions.
	applySettlementAccounting(bty, payout, 0)
	m.Status = escrowmath.StatusReleased
	m.Disputed = false
	m.PayoutContributor = payout
	m.PayoutCreator = 0
	m.SettledAtHeight = nowHeight

	// Interaction: transfer full milestone amount to contributor.
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(cur.Address(), contributor, chain.NewCoins(chain.NewCoin(escrowmath.DenomUgnot, payout)))

	chain.Emit(
		"MilestoneApproved",
		"bounty_id", strconv.FormatUint(bountyID, 10),
		"milestone_idx", strconv.Itoa(milestoneIdx),
		"contributor", string(contributor),
		"amount_ugnot", strconv.FormatInt(payout, 10),
	)
}

// OpenDispute flags a submitted milestone for neutral arbiter resolution.
// Either the bounty creator or the assigned contributor may open a dispute.
func OpenDispute(cur realm, bountyID uint64, milestoneIdx int, reason string) {
	caller := cur.Previous().Address()
	bty, m := mustGetMilestone(bountyID, milestoneIdx)

	if bty.Arbiter == "" {
		panic("bounty has no assigned arbiter")
	}
	if caller != bty.Creator && caller != m.Contributor {
		panic("only creator or assigned contributor can open a dispute")
	}
	if m.Status != escrowmath.StatusSubmitted {
		panic("dispute can only be opened on a submitted milestone")
	}
	if m.Disputed {
		panic("milestone is already disputed")
	}

	cleanReason, err := escrowmath.ValidateNote(reason)
	if err != nil {
		panic(err.Error())
	}

	m.Disputed = true
	m.DisputeReason = cleanReason
	m.DisputeOpenedBy = caller

	chain.Emit(
		"DisputeOpened",
		"bounty_id", strconv.FormatUint(bountyID, 10),
		"milestone_idx", strconv.Itoa(milestoneIdx),
		"opened_by", string(caller),
		"arbiter", string(bty.Arbiter),
	)
}

// ResolveDispute lets the designated neutral arbiter settle a disputed milestone
// by splitting the escrowed ugnot using basis points (0..10000) to the contributor
// and the exact remainder to the creator. Arbiter receives strictly 0 ugnot.
func ResolveDispute(cur realm, bountyID uint64, milestoneIdx int, contributorBps int64, rationale string) {
	caller := cur.Previous().Address()
	bty, m := mustGetMilestone(bountyID, milestoneIdx)

	if bty.Arbiter == "" || caller != bty.Arbiter {
		panic("only designated neutral arbiter can resolve dispute")
	}
	if !m.Disputed {
		panic("milestone is not disputed")
	}
	if err := escrowmath.ValidateTransition(m.Status, escrowmath.StatusResolved); err != nil {
		panic("milestone cannot be resolved in status " + m.Status.String())
	}

	cleanNote, err := escrowmath.ValidateNote(rationale)
	if err != nil {
		panic(err.Error())
	}

	contribAmt, creatorAmt, err := escrowmath.ComputeArbiterSplit(m.Amount, contributorBps)
	if err != nil {
		panic("invalid arbiter split: " + err.Error())
	}
	if contribAmt+creatorAmt != m.Amount {
		panic("value conservation invariant failed")
	}

	nowHeight := runtime.ChainHeight()
	contributor := m.Contributor
	creator := bty.Creator

	// Effects before interactions.
	applySettlementAccounting(bty, contribAmt, creatorAmt)
	totalDisputesResolved++
	m.Status = escrowmath.StatusResolved
	m.Disputed = false
	m.PayoutContributor = contribAmt
	m.PayoutCreator = creatorAmt
	m.ResolutionNote = cleanNote
	m.SettledAtHeight = nowHeight

	// Interaction: disburse conserved split; neutral arbiter receives 0.
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if contribAmt > 0 {
		bk.SendCoins(cur.Address(), contributor, chain.NewCoins(chain.NewCoin(escrowmath.DenomUgnot, contribAmt)))
	}
	if creatorAmt > 0 {
		bk.SendCoins(cur.Address(), creator, chain.NewCoins(chain.NewCoin(escrowmath.DenomUgnot, creatorAmt)))
	}

	chain.Emit(
		"DisputeResolved",
		"bounty_id", strconv.FormatUint(bountyID, 10),
		"milestone_idx", strconv.Itoa(milestoneIdx),
		"arbiter", string(caller),
		"contributor_bps", strconv.FormatInt(contributorBps, 10),
		"contributor_ugnot", strconv.FormatInt(contribAmt, 10),
		"creator_ugnot", strconv.FormatInt(creatorAmt, 10),
	)
}

// CancelOpenMilestone lets the bounty creator cancel an unclaimed (Open) milestone
// and immediately recover 100% of its escrowed ugnot.
func CancelOpenMilestone(cur realm, bountyID uint64, milestoneIdx int) {
	caller := cur.Previous().Address()
	bty, m := mustGetMilestone(bountyID, milestoneIdx)

	if caller != bty.Creator {
		panic("only bounty creator can cancel an open milestone")
	}
	if m.Status != escrowmath.StatusOpen {
		panic("only unclaimed open milestones can be canceled")
	}

	nowHeight := runtime.ChainHeight()
	refundAmt := m.Amount
	creator := bty.Creator

	// Effects before interactions.
	applySettlementAccounting(bty, 0, refundAmt)
	m.Status = escrowmath.StatusRefunded
	m.PayoutContributor = 0
	m.PayoutCreator = refundAmt
	m.ResolutionNote = "canceled by creator prior to claim"
	m.SettledAtHeight = nowHeight

	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(cur.Address(), creator, chain.NewCoins(chain.NewCoin(escrowmath.DenomUgnot, refundAmt)))

	chain.Emit(
		"MilestoneRefunded",
		"bounty_id", strconv.FormatUint(bountyID, 10),
		"milestone_idx", strconv.Itoa(milestoneIdx),
		"creator", string(creator),
		"amount_ugnot", strconv.FormatInt(refundAmt, 10),
		"reason", "creator_cancel",
	)
}

// ClaimTimeoutRefund is permissionless: once a bounty's deadline has passed
// (plus ArbiterGraceBlocks if a dispute is active), anyone can trigger refund
// of any non-terminal milestone strictly back to bounty.Creator.
func ClaimTimeoutRefund(cur realm, bountyID uint64, milestoneIdx int) {
	bty, m := mustGetMilestone(bountyID, milestoneIdx)

	if err := escrowmath.ValidateTransition(m.Status, escrowmath.StatusRefunded); err != nil {
		panic("milestone cannot be refunded in status " + m.Status.String())
	}

	nowHeight := runtime.ChainHeight()
	requiredHeight := bty.DeadlineHeight
	if m.Disputed {
		graceDeadline, err := escrowmath.SafeAdd(bty.DeadlineHeight, ArbiterGraceBlocks)
		if err != nil {
			panic("grace deadline overflow")
		}
		requiredHeight = graceDeadline
	}

	if nowHeight <= requiredHeight {
		panic("timeout deadline not yet reached (unlocks after height " + strconv.FormatInt(requiredHeight, 10) + ")")
	}

	refundAmt := m.Amount
	creator := bty.Creator

	// Effects before interactions.
	applySettlementAccounting(bty, 0, refundAmt)
	m.Status = escrowmath.StatusRefunded
	m.Disputed = false
	m.PayoutContributor = 0
	m.PayoutCreator = refundAmt
	m.ResolutionNote = "permissionless deadline timeout refund"
	m.SettledAtHeight = nowHeight

	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(cur.Address(), creator, chain.NewCoins(chain.NewCoin(escrowmath.DenomUgnot, refundAmt)))

	chain.Emit(
		"MilestoneRefunded",
		"bounty_id", strconv.FormatUint(bountyID, 10),
		"milestone_idx", strconv.Itoa(milestoneIdx),
		"creator", string(creator),
		"amount_ugnot", strconv.FormatInt(refundAmt, 10),
		"reason", "deadline_timeout",
	)
}

func applySettlementAccounting(bty *Bounty, toContributor int64, toCreator int64) {
	settled, err := escrowmath.SafeAdd(toContributor, toCreator)
	if err != nil {
		panic("settlement sum overflow: " + err.Error())
	}

	nextRem, err := escrowmath.SafeSub(bty.RemainingEscrow, settled)
	if err != nil {
		panic("bounty remaining escrow underflow: " + err.Error())
	}
	nextLocked, err := escrowmath.SafeSub(totalLockedUgnot, settled)
	if err != nil {
		panic("protocol locked escrow underflow: " + err.Error())
	}
	nextBtyRel, err := escrowmath.SafeAdd(bty.ReleasedTotal, toContributor)
	if err != nil {
		panic("bounty released total overflow: " + err.Error())
	}
	nextBtyRef, err := escrowmath.SafeAdd(bty.RefundedTotal, toCreator)
	if err != nil {
		panic("bounty refunded total overflow: " + err.Error())
	}
	nextTotRel, err := escrowmath.SafeAdd(totalReleasedUgnot, toContributor)
	if err != nil {
		panic("protocol released total overflow: " + err.Error())
	}
	nextTotRef, err := escrowmath.SafeAdd(totalRefundedUgnot, toCreator)
	if err != nil {
		panic("protocol refunded total overflow: " + err.Error())
	}

	bty.RemainingEscrow = nextRem
	bty.ReleasedTotal = nextBtyRel
	bty.RefundedTotal = nextBtyRef
	totalLockedUgnot = nextLocked
	totalReleasedUgnot = nextTotRel
	totalRefundedUgnot = nextTotRef
}

func mustGetBounty(bountyID uint64) *Bounty {
	bty, ok := bounties[bountyID]
	if !ok {
		panic("bounty not found: " + strconv.FormatUint(bountyID, 10))
	}
	return bty
}

func mustGetMilestone(bountyID uint64, milestoneIdx int) (*Bounty, *Milestone) {
	bty := mustGetBounty(bountyID)
	if milestoneIdx < 0 || milestoneIdx >= len(bty.Milestones) {
		panic("milestone index out of bounds: " + strconv.Itoa(milestoneIdx))
	}
	return bty, bty.Milestones[milestoneIdx]
}

// -----------------------------------------------------------------------------
// Read-only AI-Agent / ABCI vm/qeval Query Entrypoints (Zero Gas)
// -----------------------------------------------------------------------------

// GetBountyCount returns the total number of bounties created in this realm.
func GetBountyCount() int {
	return len(bountyOrder)
}

// VerifySolvency checks that the realm's actual ugnot balance covers all locked escrow.
func VerifySolvency() (solvent bool, realmBalanceUgnot int64, lockedUgnot int64) {
	realmAddr := chain.PackageAddress(deployedPkgPath)
	bal := banker.NewReadonlyBanker().GetCoin(realmAddr, escrowmath.DenomUgnot)
	return bal >= totalLockedUgnot, bal, totalLockedUgnot
}

func computeStats() ProtocolStats {
	solvent, realmBal, locked := VerifySolvency()
	st := ProtocolStats{
		TotalBounties:         len(bountyOrder),
		TotalLockedUgnot:      locked,
		RealmBalanceUgnot:     realmBal,
		TotalReleasedUgnot:    totalReleasedUgnot,
		TotalRefundedUgnot:    totalRefundedUgnot,
		TotalDisputesResolved: totalDisputesResolved,
		CurrentHeight:         runtime.ChainHeight(),
		Solvent:               solvent,
	}
	for _, id := range bountyOrder {
		bty := bounties[id]
		if bty.IsCompleted() {
			st.CompletedBounties++
		} else {
			st.ActiveBounties++
			if bty.HasOpenMilestone() {
				st.OpenBounties++
			}
			if bty.HasDisputedMilestone() {
				st.DisputedBounties++
			}
		}
		for _, m := range bty.Milestones {
			st.TotalMilestones++
			if m.Status == escrowmath.StatusOpen && st.CurrentHeight <= bty.DeadlineHeight {
				st.OpenMilestones++
			}
		}
	}
	return st
}

// GetStatsJSON returns protocol accounting, counts, and solvency status as JSON.
func GetStatsJSON() string {
	return computeStats().toJSON()
}

// GetBountyJSON returns full bounty and milestone JSON for the given bounty ID,
// or `{"error":"not_found"}` if absent.
func GetBountyJSON(id uint64) string {
	bty, ok := bounties[id]
	if !ok {
		return `{"error":"not_found"}`
	}
	return bty.toJSON(runtime.ChainHeight())
}

// ListBountiesJSON returns a structured JSON envelope of bounties filtered by
// status ("all", "open", "active", "disputed", "completed") with pagination.
func ListBountiesJSON(filter string, offset int, limit int) string {
	if offset < 0 {
		offset = 0
	}
	if limit <= 0 || limit > 100 {
		limit = 50
	}
	nowHeight := runtime.ChainHeight()

	matched := make([]*Bounty, 0)
	for _, id := range bountyOrder {
		bty := bounties[id]
		if bty.MatchesFilter(filter) {
			matched = append(matched, bty)
		}
	}

	var b strings.Builder
	b.WriteString(`{"filter":"`)
	b.WriteString(escrowmath.EscapeJSONString(strings.ToLower(strings.TrimSpace(filter))))
	b.WriteString(`","currentHeight":`)
	b.WriteString(strconv.FormatInt(nowHeight, 10))
	b.WriteString(`,"totalMatched":`)
	b.WriteString(strconv.Itoa(len(matched)))
	b.WriteString(`,"offset":`)
	b.WriteString(strconv.Itoa(offset))
	b.WriteString(`,"limit":`)
	b.WriteString(strconv.Itoa(limit))
	b.WriteString(`,"bounties":[`)

	emitted := 0
	for i := offset; i < len(matched) && emitted < limit; i++ {
		if emitted > 0 {
			b.WriteByte(',')
		}
		b.WriteString(matched[i].toJSON(nowHeight))
		emitted++
	}
	b.WriteString(`]}`)
	return b.String()
}

// GetOpenMilestonesJSON returns a flat JSON feed of directly claimable, non-expired
// open milestones optimized for autonomous AI-agent discovery.
func GetOpenMilestonesJSON(limit int) string {
	if limit <= 0 || limit > 100 {
		limit = 50
	}
	nowHeight := runtime.ChainHeight()

	var b strings.Builder
	b.WriteString(`{"currentHeight":`)
	b.WriteString(strconv.FormatInt(nowHeight, 10))
	b.WriteString(`,"openMilestones":[`)

	emitted := 0
	for _, id := range bountyOrder {
		if emitted >= limit {
			break
		}
		bty := bounties[id]
		if nowHeight > bty.DeadlineHeight {
			continue
		}
		for _, m := range bty.Milestones {
			if emitted >= limit {
				break
			}
			if m.Status != escrowmath.StatusOpen {
				continue
			}
			if emitted > 0 {
				b.WriteByte(',')
			}
			b.WriteString(`{"bountyId":`)
			b.WriteString(strconv.FormatUint(bty.ID, 10))
			b.WriteString(`,"bountyTitle":"`)
			b.WriteString(escrowmath.EscapeJSONString(bty.Title))
			b.WriteString(`","milestoneIndex":`)
			b.WriteString(strconv.Itoa(m.Index))
			b.WriteString(`,"milestoneTitle":"`)
			b.WriteString(escrowmath.EscapeJSONString(m.Title))
			b.WriteString(`","amountUgnot":`)
			b.WriteString(strconv.FormatInt(m.Amount, 10))
			b.WriteString(`,"creator":"`)
			b.WriteString(escrowmath.EscapeJSONString(string(bty.Creator)))
			b.WriteString(`","arbiter":"`)
			b.WriteString(escrowmath.EscapeJSONString(string(bty.Arbiter)))
			b.WriteString(`","deadlineHeight":`)
			b.WriteString(strconv.FormatInt(bty.DeadlineHeight, 10))
			b.WriteString(`,"blocksRemaining":`)
			b.WriteString(strconv.FormatInt(bty.DeadlineHeight-nowHeight, 10))
			b.WriteByte('}')
			emitted++
		}
	}
	b.WriteString(`]}`)
	return b.String()
}
