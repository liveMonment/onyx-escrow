package vault

import (
	"strconv"
	"strings"

	"gno.land/p/onyxescrow/escrowmath"
)

// Milestone represents a single funded deliverable unit inside a Bounty.
type Milestone struct {
	Index             int
	Title             string
	Amount            int64
	Status            escrowmath.MilestoneStatus
	Contributor       address
	ProofURI          string
	Disputed          bool
	DisputeReason     string
	DisputeOpenedBy   address
	ResolutionNote    string
	PayoutContributor int64
	PayoutCreator     int64
	ClaimedAtHeight   int64
	SubmittedAtHeight int64
	SettledAtHeight   int64
}

// Bounty represents an escrowed multi-milestone DAO micro-bounty funded in ugnot.
type Bounty struct {
	ID              uint64
	Title           string
	Description     string
	Creator         address
	Arbiter         address // Optional neutral dispute resolver (receives 0 fee)
	CreatedAtHeight int64
	DeadlineHeight  int64
	TotalFunded     int64
	RemainingEscrow int64
	ReleasedTotal   int64
	RefundedTotal   int64
	Milestones      []*Milestone
}

// ProtocolStats summarizes realm-wide accounting and solvency state.
type ProtocolStats struct {
	TotalBounties         int
	OpenBounties          int
	ActiveBounties        int
	DisputedBounties      int
	CompletedBounties     int
	TotalMilestones       int
	OpenMilestones        int
	TotalLockedUgnot      int64
	RealmBalanceUgnot     int64
	TotalReleasedUgnot    int64
	TotalRefundedUgnot    int64
	TotalDisputesResolved int64
	CurrentHeight         int64
	Solvent               bool
}

// HasOpenMilestone reports whether at least one milestone is unclaimed and open.
func (b *Bounty) HasOpenMilestone() bool {
	for _, m := range b.Milestones {
		if m.Status == escrowmath.StatusOpen {
			return true
		}
	}
	return false
}

// HasDisputedMilestone reports whether any milestone currently has an open dispute.
func (b *Bounty) HasDisputedMilestone() bool {
	for _, m := range b.Milestones {
		if m.Disputed && !m.Status.IsTerminal() {
			return true
		}
	}
	return false
}

// IsCompleted reports whether every milestone has reached a terminal state.
func (b *Bounty) IsCompleted() bool {
	for _, m := range b.Milestones {
		if !m.Status.IsTerminal() {
			return false
		}
	}
	return true
}

// Category returns the high-level status bucket for filtering and UI badges.
func (b *Bounty) Category() string {
	if b.IsCompleted() {
		return "completed"
	}
	if b.HasDisputedMilestone() {
		return "disputed"
	}
	if b.HasOpenMilestone() {
		return "open"
	}
	return "active"
}

// MatchesFilter returns true if bounty matches one of: "", "all", "open", "active", "disputed", "completed".
func (b *Bounty) MatchesFilter(filter string) bool {
	f := strings.ToLower(strings.TrimSpace(filter))
	switch f {
	case "", "all":
		return true
	case "open":
		return !b.IsCompleted() && b.HasOpenMilestone()
	case "active":
		return !b.IsCompleted()
	case "disputed":
		return b.HasDisputedMilestone()
	case "completed":
		return b.IsCompleted()
	default:
		return false
	}
}

func (m *Milestone) toJSON() string {
	var b strings.Builder
	b.WriteString(`{"index":`)
	b.WriteString(strconv.Itoa(m.Index))
	b.WriteString(`,"title":"`)
	b.WriteString(escrowmath.EscapeJSONString(m.Title))
	b.WriteString(`","amountUgnot":`)
	b.WriteString(strconv.FormatInt(m.Amount, 10))
	b.WriteString(`,"status":"`)
	b.WriteString(m.Status.String())
	b.WriteString(`","contributor":"`)
	b.WriteString(escrowmath.EscapeJSONString(string(m.Contributor)))
	b.WriteString(`","proofURI":"`)
	b.WriteString(escrowmath.EscapeJSONString(m.ProofURI))
	b.WriteString(`","disputed":`)
	if m.Disputed {
		b.WriteString("true")
	} else {
		b.WriteString("false")
	}
	b.WriteString(`,"disputeReason":"`)
	b.WriteString(escrowmath.EscapeJSONString(m.DisputeReason))
	b.WriteString(`","disputeOpenedBy":"`)
	b.WriteString(escrowmath.EscapeJSONString(string(m.DisputeOpenedBy)))
	b.WriteString(`","resolutionNote":"`)
	b.WriteString(escrowmath.EscapeJSONString(m.ResolutionNote))
	b.WriteString(`","payoutContributorUgnot":`)
	b.WriteString(strconv.FormatInt(m.PayoutContributor, 10))
	b.WriteString(`,"payoutCreatorUgnot":`)
	b.WriteString(strconv.FormatInt(m.PayoutCreator, 10))
	b.WriteString(`,"claimedAtHeight":`)
	b.WriteString(strconv.FormatInt(m.ClaimedAtHeight, 10))
	b.WriteString(`,"submittedAtHeight":`)
	b.WriteString(strconv.FormatInt(m.SubmittedAtHeight, 10))
	b.WriteString(`,"settledAtHeight":`)
	b.WriteString(strconv.FormatInt(m.SettledAtHeight, 10))
	b.WriteByte('}')
	return b.String()
}

func (bty *Bounty) toJSON(currentHeight int64) string {
	var b strings.Builder
	expired := currentHeight > bty.DeadlineHeight
	b.WriteString(`{"id":`)
	b.WriteString(strconv.FormatUint(bty.ID, 10))
	b.WriteString(`,"title":"`)
	b.WriteString(escrowmath.EscapeJSONString(bty.Title))
	b.WriteString(`","description":"`)
	b.WriteString(escrowmath.EscapeJSONString(bty.Description))
	b.WriteString(`","creator":"`)
	b.WriteString(escrowmath.EscapeJSONString(string(bty.Creator)))
	b.WriteString(`","arbiter":"`)
	b.WriteString(escrowmath.EscapeJSONString(string(bty.Arbiter)))
	b.WriteString(`","category":"`)
	b.WriteString(bty.Category())
	b.WriteString(`","createdAtHeight":`)
	b.WriteString(strconv.FormatInt(bty.CreatedAtHeight, 10))
	b.WriteString(`,"deadlineHeight":`)
	b.WriteString(strconv.FormatInt(bty.DeadlineHeight, 10))
	b.WriteString(`,"expired":`)
	if expired {
		b.WriteString("true")
	} else {
		b.WriteString("false")
	}
	b.WriteString(`,"totalFundedUgnot":`)
	b.WriteString(strconv.FormatInt(bty.TotalFunded, 10))
	b.WriteString(`,"remainingEscrowUgnot":`)
	b.WriteString(strconv.FormatInt(bty.RemainingEscrow, 10))
	b.WriteString(`,"releasedTotalUgnot":`)
	b.WriteString(strconv.FormatInt(bty.ReleasedTotal, 10))
	b.WriteString(`,"refundedTotalUgnot":`)
	b.WriteString(strconv.FormatInt(bty.RefundedTotal, 10))
	b.WriteString(`,"milestones":[`)
	for i, m := range bty.Milestones {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(m.toJSON())
	}
	b.WriteString(`]}`)
	return b.String()
}

func (s ProtocolStats) toJSON() string {
	var b strings.Builder
	b.WriteString(`{"totalBounties":`)
	b.WriteString(strconv.Itoa(s.TotalBounties))
	b.WriteString(`,"openBounties":`)
	b.WriteString(strconv.Itoa(s.OpenBounties))
	b.WriteString(`,"activeBounties":`)
	b.WriteString(strconv.Itoa(s.ActiveBounties))
	b.WriteString(`,"disputedBounties":`)
	b.WriteString(strconv.Itoa(s.DisputedBounties))
	b.WriteString(`,"completedBounties":`)
	b.WriteString(strconv.Itoa(s.CompletedBounties))
	b.WriteString(`,"totalMilestones":`)
	b.WriteString(strconv.Itoa(s.TotalMilestones))
	b.WriteString(`,"openMilestones":`)
	b.WriteString(strconv.Itoa(s.OpenMilestones))
	b.WriteString(`,"totalLockedUgnot":`)
	b.WriteString(strconv.FormatInt(s.TotalLockedUgnot, 10))
	b.WriteString(`,"realmBalanceUgnot":`)
	b.WriteString(strconv.FormatInt(s.RealmBalanceUgnot, 10))
	b.WriteString(`,"totalReleasedUgnot":`)
	b.WriteString(strconv.FormatInt(s.TotalReleasedUgnot, 10))
	b.WriteString(`,"totalRefundedUgnot":`)
	b.WriteString(strconv.FormatInt(s.TotalRefundedUgnot, 10))
	b.WriteString(`,"totalDisputesResolved":`)
	b.WriteString(strconv.FormatInt(s.TotalDisputesResolved, 10))
	b.WriteString(`,"currentHeight":`)
	b.WriteString(strconv.FormatInt(s.CurrentHeight, 10))
	b.WriteString(`,"solvent":`)
	if s.Solvent {
		b.WriteString("true")
	} else {
		b.WriteString("false")
	}
	b.WriteByte('}')
	return b.String()
}
