// Package escrowmath provides pure, deterministic accounting, state-machine
// validation, input sanitization, and gnoweb link helpers for OnyxEscrow.
package escrowmath

import (
	"errors"
	"math/bits"
	"math/overflow"
	"net/url"
	"strconv"
	"strings"
)

const (
	// DenomUgnot is the canonical micro-GNOT denomination on Onyx Testnet.
	DenomUgnot = "ugnot"

	// MaxBps represents 100.00% in basis points (1 bps = 0.01%).
	MaxBps int64 = 10000

	// MaxMilestones caps milestones per bounty to bound gas and render size.
	MaxMilestones = 16

	// MinTimeoutBlocks and MaxTimeoutBlocks bound bounty deadline durations.
	MinTimeoutBlocks int64 = 1
	MaxTimeoutBlocks int64 = 10000000

	// Input length bounds.
	MaxTitleLen = 120
	MaxDescLen  = 2000
	MaxProofLen = 512
	MaxNoteLen  = 500
)

var (
	ErrInvalidAmount      = errors.New("amount must be positive")
	ErrNegativeOperand    = errors.New("operand must be non-negative")
	ErrOverflow           = errors.New("integer overflow")
	ErrUnderflow          = errors.New("integer underflow")
	ErrInvalidBps         = errors.New("basis points must be in [0, 10000]")
	ErrEmptyMilestones    = errors.New("at least one milestone is required")
	ErrTooManyMilestones  = errors.New("milestone count exceeds maximum")
	ErrInvalidTitle       = errors.New("title must be non-empty and <= 120 chars")
	ErrInvalidDescription = errors.New("description exceeds 2000 chars")
	ErrInvalidTimeout     = errors.New("timeout blocks out of allowed bounds")
	ErrInvalidProof       = errors.New("proof URI must be non-empty, <= 512 chars, and contain no control characters")
	ErrInvalidNote        = errors.New("note exceeds 500 chars or contains invalid control characters")
	ErrTitleCountMismatch = errors.New("milestone title count does not match milestone amount count")
	ErrInvalidTransition  = errors.New("invalid milestone state transition")
)

// MilestoneStatus represents the lifecycle state of a single funded milestone.
type MilestoneStatus uint8

const (
	StatusOpen      MilestoneStatus = iota // Funded, unclaimed
	StatusClaimed                          // Claimed by contributor, work in progress
	StatusSubmitted                        // Deliverable proof submitted, awaiting review
	StatusReleased                         // Terminal: 100% released to contributor
	StatusRefunded                         // Terminal: 100% refunded to creator (cancel or timeout)
	StatusResolved                         // Terminal: neutral arbiter split settled (arbiter gets 0)
)

// String returns the canonical lowercase status string used in JSON and events.
func (s MilestoneStatus) String() string {
	switch s {
	case StatusOpen:
		return "open"
	case StatusClaimed:
		return "claimed"
	case StatusSubmitted:
		return "submitted"
	case StatusReleased:
		return "released"
	case StatusRefunded:
		return "refunded"
	case StatusResolved:
		return "resolved"
	default:
		return "unknown"
	}
}

// Badge returns a compact Markdown-safe status label for gnoweb tables.
func (s MilestoneStatus) Badge() string {
	switch s {
	case StatusOpen:
		return "OPEN"
	case StatusClaimed:
		return "CLAIMED"
	case StatusSubmitted:
		return "SUBMITTED"
	case StatusReleased:
		return "RELEASED"
	case StatusRefunded:
		return "REFUNDED"
	case StatusResolved:
		return "RESOLVED"
	default:
		return "UNKNOWN"
	}
}

// IsTerminal reports whether the milestone has reached a final settled state.
func (s MilestoneStatus) IsTerminal() bool {
	return s == StatusReleased || s == StatusRefunded || s == StatusResolved
}

// CanTransition validates whether moving a milestone from `from` to `to`
// is allowed by the OnyxEscrow state machine.
func CanTransition(from, to MilestoneStatus) bool {
	switch from {
	case StatusOpen:
		return to == StatusClaimed || to == StatusRefunded
	case StatusClaimed:
		return to == StatusSubmitted || to == StatusRefunded
	case StatusSubmitted:
		return to == StatusReleased || to == StatusRefunded || to == StatusResolved
	default:
		// Terminal states (Released, Refunded, Resolved) cannot transition.
		return false
	}
}

// ValidateTransition returns nil if from -> to is valid, else ErrInvalidTransition.
func ValidateTransition(from, to MilestoneStatus) error {
	if !CanTransition(from, to) {
		return ErrInvalidTransition
	}
	return nil
}

// SafeAdd adds two non-negative int64 amounts without overflow.
func SafeAdd(a, b int64) (int64, error) {
	if a < 0 || b < 0 {
		return 0, ErrNegativeOperand
	}
	sum, ok := overflow.Add64(a, b)
	if !ok {
		return 0, ErrOverflow
	}
	return sum, nil
}

// SafeSub subtracts non-negative b from non-negative a without underflow.
func SafeSub(a, b int64) (int64, error) {
	if a < 0 || b < 0 {
		return 0, ErrNegativeOperand
	}
	if b > a {
		return 0, ErrUnderflow
	}
	diff, ok := overflow.Sub64(a, b)
	if !ok {
		return 0, ErrUnderflow
	}
	return diff, nil
}

// SumAmounts validates a slice of milestone amounts and returns their exact sum.
func SumAmounts(amounts []int64) (int64, error) {
	if len(amounts) == 0 {
		return 0, ErrEmptyMilestones
	}
	if len(amounts) > MaxMilestones {
		return 0, ErrTooManyMilestones
	}
	var total int64
	for _, amt := range amounts {
		if amt <= 0 {
			return 0, ErrInvalidAmount
		}
		next, err := SafeAdd(total, amt)
		if err != nil {
			return 0, err
		}
		total = next
	}
	return total, nil
}

// ComputeArbiterSplit splits `amount` between contributor and creator according
// to `contributorBps` in [0, 10000]. Uses 128-bit intermediate multiplication
// and division (math/bits) so even math.MaxInt64 never overflows.
//
// Invariant: contributorAmt >= 0, creatorAmt >= 0, contributorAmt + creatorAmt == amount.
// Neutral arbiter fee is strictly 0.
func ComputeArbiterSplit(amount int64, contributorBps int64) (contributorAmt int64, creatorAmt int64, err error) {
	if amount <= 0 {
		return 0, 0, ErrInvalidAmount
	}
	if contributorBps < 0 || contributorBps > MaxBps {
		return 0, 0, ErrInvalidBps
	}
	if contributorBps == 0 {
		return 0, amount, nil
	}
	if contributorBps == MaxBps {
		return amount, 0, nil
	}

	// Because 0 < contributorBps < MaxBps, hi < uint64(MaxBps), so Div64 cannot overflow
	// and quo <= uint64(amount) <= math.MaxInt64.
	hi, lo := bits.Mul64(uint64(amount), uint64(contributorBps))
	quo, _ := bits.Div64(hi, lo, uint64(MaxBps))

	contributorAmt = int64(quo)
	creatorAmt = amount - contributorAmt
	return contributorAmt, creatorAmt, nil
}

// ParseMilestoneAmounts parses a comma-separated list of positive ugnot integers
// (e.g. "500000,1000000,500000") and validates count and overflow bounds.
func ParseMilestoneAmounts(csv string) ([]int64, int64, error) {
	trimmed := strings.TrimSpace(csv)
	if trimmed == "" {
		return nil, 0, ErrEmptyMilestones
	}
	parts := strings.Split(trimmed, ",")
	if len(parts) > MaxMilestones {
		return nil, 0, ErrTooManyMilestones
	}
	amounts := make([]int64, len(parts))
	for i, raw := range parts {
		s := strings.TrimSpace(raw)
		if s == "" {
			return nil, 0, ErrInvalidAmount
		}
		val, err := strconv.ParseInt(s, 10, 64)
		if err != nil || val <= 0 {
			return nil, 0, ErrInvalidAmount
		}
		amounts[i] = val
	}
	total, err := SumAmounts(amounts)
	if err != nil {
		return nil, 0, err
	}
	return amounts, total, nil
}

// ParseMilestoneTitles parses a pipe-separated list of milestone titles
// (e.g. "Spec & Tests|Realm Implementation|Docs"). If empty, generates
// default titles ("Milestone 1", "Milestone 2", ...).
func ParseMilestoneTitles(pipeSep string, expectedCount int) ([]string, error) {
	if expectedCount <= 0 {
		return nil, ErrEmptyMilestones
	}
	if expectedCount > MaxMilestones {
		return nil, ErrTooManyMilestones
	}
	trimmed := strings.TrimSpace(pipeSep)
	if trimmed == "" {
		titles := make([]string, expectedCount)
		for i := 0; i < expectedCount; i++ {
			titles[i] = "Milestone " + strconv.Itoa(i+1)
		}
		return titles, nil
	}
	parts := strings.Split(trimmed, "|")
	if len(parts) != expectedCount {
		return nil, ErrTitleCountMismatch
	}
	titles := make([]string, expectedCount)
	for i, raw := range parts {
		t := strings.TrimSpace(raw)
		if t == "" || len(t) > MaxTitleLen || hasDisallowedControlChars(t) {
			return nil, ErrInvalidTitle
		}
		titles[i] = t
	}
	return titles, nil
}

// ValidateBountyInputs checks title, description, milestone amounts, and timeout bounds.
func ValidateBountyInputs(title, description string, amounts []int64, timeoutBlocks int64) (int64, error) {
	t := strings.TrimSpace(title)
	if t == "" || len(t) > MaxTitleLen || hasDisallowedControlChars(t) {
		return 0, ErrInvalidTitle
	}
	if len(description) > MaxDescLen {
		return 0, ErrInvalidDescription
	}
	if timeoutBlocks < MinTimeoutBlocks || timeoutBlocks > MaxTimeoutBlocks {
		return 0, ErrInvalidTimeout
	}
	return SumAmounts(amounts)
}

// ValidateProofURI validates a deliverable hash or URL string.
func ValidateProofURI(proof string) (string, error) {
	p := strings.TrimSpace(proof)
	if p == "" || len(p) > MaxProofLen || hasDisallowedControlChars(p) {
		return "", ErrInvalidProof
	}
	return p, nil
}

// ValidateNote validates an optional arbiter resolution note.
func ValidateNote(note string) (string, error) {
	n := strings.TrimSpace(note)
	if len(n) > MaxNoteLen || hasDisallowedControlChars(n) {
		return "", ErrInvalidNote
	}
	return n, nil
}

func hasDisallowedControlChars(s string) bool {
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c < 0x20 || c == 0x7f {
			return true
		}
	}
	return false
}

// SanitizeMarkdownCell neutralizes Markdown table/link metacharacters so
// untrusted user input cannot corrupt gnoweb Markdown rendering.
func SanitizeMarkdownCell(s string) string {
	var b strings.Builder
	b.Grow(len(s))
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '\r', '\n', '\t':
			b.WriteByte(' ')
		case '|':
			b.WriteString("\\|")
		case '`':
			b.WriteByte('\'')
		case '[':
			b.WriteString("\\[")
		case ']':
			b.WriteString("\\]")
		default:
			if c >= 0x20 && c != 0x7f {
				b.WriteByte(c)
			}
		}
	}
	return strings.TrimSpace(b.String())
}

// FormatUgnot formats a micro-GNOT amount as a crisp human-readable string.
// Example: 1500000 -> "1.500000 GNOT (1500000 ugnot)".
func FormatUgnot(ugnot int64) string {
	sign := ""
	v := ugnot
	if v < 0 {
		sign = "-"
		v = -v
	}
	whole := v / 1000000
	frac := v % 1000000
	fracStr := strconv.FormatInt(frac, 10)
	for len(fracStr) < 6 {
		fracStr = "0" + fracStr
	}
	return sign + strconv.FormatInt(whole, 10) + "." + fracStr + " GNOT (" + strconv.FormatInt(ugnot, 10) + " ugnot)"
}

// BuildHelpLink constructs a canonical gnoweb v1.8.1 transaction helper link:
// "<realmRelativePath>$help&func=<fn>&<k1>=<v1>..."
func BuildHelpLink(realmRelPath string, fn string, kv ...string) string {
	if len(kv)%2 != 0 {
		panic("BuildHelpLink requires even number of key/value args")
	}
	base := realmRelPath + "$help&func=" + url.QueryEscape(fn)
	if len(kv) == 0 {
		return base
	}
	vals := url.Values{}
	for i := 0; i < len(kv); i += 2 {
		vals.Add(kv[i], kv[i+1])
	}
	return base + "&" + vals.Encode()
}

// EscapeJSONString escapes s for safe inclusion inside a JSON double-quoted string.
func EscapeJSONString(s string) string {
	var b strings.Builder
	b.Grow(len(s) + 4)
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\b':
			b.WriteString(`\b`)
		case '\f':
			b.WriteString(`\f`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		default:
			if c < 0x20 {
				const hex = "0123456789abcdef"
				b.WriteString(`\u00`)
				b.WriteByte(hex[c>>4])
				b.WriteByte(hex[c&0x0f])
			} else {
				b.WriteByte(c)
			}
		}
	}
	return b.String()
}
