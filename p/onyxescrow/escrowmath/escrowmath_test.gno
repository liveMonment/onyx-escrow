package escrowmath

import (
	"math"
	"strings"
	"testing"
)

func TestComputeArbiterSplitConservationAndOverflow(t *testing.T) {
	amounts := []int64{
		1,
		2,
		3,
		7,
		99,
		10000,
		1000000,
		999999999999999,
		math.MaxInt64 - 1,
		math.MaxInt64,
	}
	bpsList := []int64{0, 1, 33, 2500, 3333, 5000, 6667, 9999, 10000}

	for _, amt := range amounts {
		for _, bps := range bpsList {
			cAmt, crAmt, err := ComputeArbiterSplit(amt, bps)
			if err != nil {
				t.Fatalf("unexpected error for amt=%d bps=%d: %v", amt, bps, err)
			}
			if cAmt < 0 || crAmt < 0 {
				t.Fatalf("negative payout for amt=%d bps=%d: c=%d cr=%d", amt, bps, cAmt, crAmt)
			}
			if cAmt+crAmt != amt {
				t.Fatalf("conservation violated for amt=%d bps=%d: %d + %d != %d", amt, bps, cAmt, crAmt, amt)
			}
			if bps == 0 && (cAmt != 0 || crAmt != amt) {
				t.Fatalf("bps=0 expected (0,%d), got (%d,%d)", amt, cAmt, crAmt)
			}
			if bps == MaxBps && (cAmt != amt || crAmt != 0) {
				t.Fatalf("bps=10000 expected (%d,0), got (%d,%d)", amt, cAmt, crAmt)
			}
		}
	}

	// Spot check exact floor rounding: 1000000 * 3333 / 10000 = 333300, remainder = 666700
	cAmt, crAmt, err := ComputeArbiterSplit(1000000, 3333)
	if err != nil || cAmt != 333300 || crAmt != 666700 {
		t.Fatalf("expected (333300, 666700), got (%d, %d, %v)", cAmt, crAmt, err)
	}

	// Spot check odd wei/ugnot conservation: 1 ugnot at 5000 bps -> (0, 1)
	cAmt, crAmt, err = ComputeArbiterSplit(1, 5000)
	if err != nil || cAmt != 0 || crAmt != 1 {
		t.Fatalf("expected (0, 1) for 1 ugnot @ 50%%, got (%d, %d, %v)", cAmt, crAmt, err)
	}
}

func TestComputeArbiterSplitRejectsInvalidInputs(t *testing.T) {
	if _, _, err := ComputeArbiterSplit(0, 5000); err != ErrInvalidAmount {
		t.Fatalf("expected ErrInvalidAmount for 0, got %v", err)
	}
	if _, _, err := ComputeArbiterSplit(-100, 5000); err != ErrInvalidAmount {
		t.Fatalf("expected ErrInvalidAmount for negative, got %v", err)
	}
	if _, _, err := ComputeArbiterSplit(1000, -1); err != ErrInvalidBps {
		t.Fatalf("expected ErrInvalidBps for -1, got %v", err)
	}
	if _, _, err := ComputeArbiterSplit(1000, 10001); err != ErrInvalidBps {
		t.Fatalf("expected ErrInvalidBps for 10001, got %v", err)
	}
}

func TestSafeAddSubAndSumAmounts(t *testing.T) {
	if v, err := SafeAdd(100, 250); err != nil || v != 350 {
		t.Fatalf("SafeAdd(100, 250) = (%d, %v)", v, err)
	}
	if _, err := SafeAdd(math.MaxInt64, 1); err != ErrOverflow {
		t.Fatalf("expected ErrOverflow, got %v", err)
	}
	if _, err := SafeAdd(-1, 5); err != ErrNegativeOperand {
		t.Fatalf("expected ErrNegativeOperand, got %v", err)
	}

	if v, err := SafeSub(250, 100); err != nil || v != 150 {
		t.Fatalf("SafeSub(250, 100) = (%d, %v)", v, err)
	}
	if _, err := SafeSub(50, 100); err != ErrUnderflow {
		t.Fatalf("expected ErrUnderflow, got %v", err)
	}
	if _, err := SafeSub(-5, 1); err != ErrNegativeOperand {
		t.Fatalf("expected ErrNegativeOperand, got %v", err)
	}

	if total, err := SumAmounts([]int64{100, 200, 300}); err != nil || total != 600 {
		t.Fatalf("SumAmounts = (%d, %v)", total, err)
	}
	if _, err := SumAmounts([]int64{}); err != ErrEmptyMilestones {
		t.Fatalf("expected ErrEmptyMilestones, got %v", err)
	}
	if _, err := SumAmounts([]int64{100, 0}); err != ErrInvalidAmount {
		t.Fatalf("expected ErrInvalidAmount for 0 milestone, got %v", err)
	}
	if _, err := SumAmounts([]int64{math.MaxInt64, 1}); err != ErrOverflow {
		t.Fatalf("expected ErrOverflow for SumAmounts, got %v", err)
	}

	tooMany := make([]int64, MaxMilestones+1)
	for i := range tooMany {
		tooMany[i] = 1
	}
	if _, err := SumAmounts(tooMany); err != ErrTooManyMilestones {
		t.Fatalf("expected ErrTooManyMilestones, got %v", err)
	}
}

func TestMilestoneStateMachine(t *testing.T) {
	validPairs := [][2]MilestoneStatus{
		{StatusOpen, StatusClaimed},
		{StatusOpen, StatusRefunded},
		{StatusClaimed, StatusSubmitted},
		{StatusClaimed, StatusRefunded},
		{StatusSubmitted, StatusReleased},
		{StatusSubmitted, StatusRefunded},
		{StatusSubmitted, StatusResolved},
	}
	validMap := make(map[int]bool)
	for _, p := range validPairs {
		validMap[int(p[0])*16+int(p[1])] = true
	}

	all := []MilestoneStatus{
		StatusOpen, StatusClaimed, StatusSubmitted,
		StatusReleased, StatusRefunded, StatusResolved,
	}
	for _, from := range all {
		for _, to := range all {
			want := validMap[int(from)*16+int(to)]
			got := CanTransition(from, to)
			if got != want {
				t.Fatalf("CanTransition(%s -> %s) = %v, want %v", from.String(), to.String(), got, want)
			}
		}
	}

	if StatusOpen.IsTerminal() || StatusClaimed.IsTerminal() || StatusSubmitted.IsTerminal() {
		t.Fatalf("non-terminal status reported terminal")
	}
	if !StatusReleased.IsTerminal() || !StatusRefunded.IsTerminal() || !StatusResolved.IsTerminal() {
		t.Fatalf("terminal status reported non-terminal")
	}
}

func TestParsersAndSanitization(t *testing.T) {
	amts, total, err := ParseMilestoneAmounts("500000, 1000000, 250000")
	if err != nil || len(amts) != 3 || total != 1750000 {
		t.Fatalf("ParseMilestoneAmounts failed: amts=%v total=%d err=%v", amts, total, err)
	}
	if _, _, err := ParseMilestoneAmounts(""); err != ErrEmptyMilestones {
		t.Fatalf("expected ErrEmptyMilestones, got %v", err)
	}
	if _, _, err := ParseMilestoneAmounts("100,-50"); err != ErrInvalidAmount {
		t.Fatalf("expected ErrInvalidAmount, got %v", err)
	}

	defTitles, err := ParseMilestoneTitles("", 2)
	if err != nil || len(defTitles) != 2 || defTitles[0] != "Milestone 1" || defTitles[1] != "Milestone 2" {
		t.Fatalf("default titles mismatch: %v %v", defTitles, err)
	}
	customTitles, err := ParseMilestoneTitles("Design|Implement|Audit", 3)
	if err != nil || customTitles[2] != "Audit" {
		t.Fatalf("custom titles failed: %v %v", customTitles, err)
	}
	if _, err := ParseMilestoneTitles("One|Two", 3); err != ErrTitleCountMismatch {
		t.Fatalf("expected ErrTitleCountMismatch, got %v", err)
	}

	if _, err := ValidateProofURI("https://github.com/org/repo/commit/abc123"); err != nil {
		t.Fatalf("valid proof URI rejected: %v", err)
	}
	if _, err := ValidateProofURI("bad\nline"); err != ErrInvalidProof {
		t.Fatalf("expected ErrInvalidProof for newline, got %v", err)
	}

	sanitized := SanitizeMarkdownCell("evil | [link](x) `code`\nnext")
	if strings.Contains(sanitized, "\n") || strings.Contains(sanitized, "`") {
		t.Fatalf("SanitizeMarkdownCell failed to sanitize: %q", sanitized)
	}
	if !strings.Contains(sanitized, `\|`) || !strings.Contains(sanitized, `\[`) {
		t.Fatalf("SanitizeMarkdownCell did not escape table/link chars: %q", sanitized)
	}

	if got := FormatUgnot(1500000); got != "1.500000 GNOT (1500000 ugnot)" {
		t.Fatalf("FormatUgnot(1500000) = %q", got)
	}
	if got := FormatUgnot(42); got != "0.000042 GNOT (42 ugnot)" {
		t.Fatalf("FormatUgnot(42) = %q", got)
	}

	link := BuildHelpLink("/r/onyxescrow/vault", "ClaimMilestone", "bountyID", "1", "milestoneIdx", "0")
	if !strings.HasPrefix(link, "/r/onyxescrow/vault$help&func=ClaimMilestone&") {
		t.Fatalf("unexpected help link prefix: %q", link)
	}
	if !strings.Contains(link, "bountyID=1") || !strings.Contains(link, "milestoneIdx=0") {
		t.Fatalf("missing args in help link: %q", link)
	}

	escaped := EscapeJSONString("a\"b\\c\nd")
	if escaped != `a\"b\\c\nd` {
		t.Fatalf("EscapeJSONString unexpected: %q", escaped)
	}
}
