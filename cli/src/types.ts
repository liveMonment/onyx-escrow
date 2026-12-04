export type BountyFilter = "all" | "open" | "active" | "disputed" | "completed";

export type MilestoneStatus =
  | "open"
  | "claimed"
  | "submitted"
  | "released"
  | "refunded"
  | "resolved"
  | "unknown";

export interface MilestoneRecord {
  index: number;
  title: string;
  amountUgnot: number;
  status: MilestoneStatus;
  contributor: string;
  proofURI: string;
  disputed: boolean;
  disputeReason: string;
  disputeOpenedBy: string;
  resolutionNote: string;
  payoutContributorUgnot: number;
  payoutCreatorUgnot: number;
  claimedAtHeight: number;
  submittedAtHeight: number;
  settledAtHeight: number;
}

export interface BountyRecord {
  id: number;
  title: string;
  description: string;
  creator: string;
  arbiter: string;
  category: string;
  createdAtHeight: number;
  deadlineHeight: number;
  expired: boolean;
  totalFundedUgnot: number;
  remainingEscrowUgnot: number;
  releasedTotalUgnot: number;
  refundedTotalUgnot: number;
  milestones: MilestoneRecord[];
}

export interface BountyListResponse {
  filter: string;
  currentHeight: number;
  totalMatched: number;
  offset: number;
  limit: number;
  bounties: BountyRecord[];
}

export interface OpenMilestoneFeedItem {
  bountyId: number;
  bountyTitle: string;
  milestoneIndex: number;
  milestoneTitle: string;
  amountUgnot: number;
  creator: string;
  arbiter: string;
  deadlineHeight: number;
  blocksRemaining: number;
}

export interface OpenMilestonesResponse {
  currentHeight: number;
  openMilestones: OpenMilestoneFeedItem[];
}

export interface ProtocolStats {
  totalBounties: number;
  openBounties: number;
  activeBounties: number;
  disputedBounties: number;
  completedBounties: number;
  totalMilestones: number;
  openMilestones: number;
  totalLockedUgnot: number;
  realmBalanceUgnot: number;
  totalReleasedUgnot: number;
  totalRefundedUgnot: number;
  totalDisputesResolved: number;
  currentHeight: number;
  solvent: boolean;
}

export interface NodeStatusSummary {
  network: string;
  moniker: string;
  version: string;
  latestBlockHeight: number;
  latestBlockTime: string;
}

export interface AbciQueryResponse {
  height: number;
  data: string;
  info: string;
  log: string;
}

export interface RenderQueryResponse {
  realmPath: string;
  renderPath: string;
  height: number;
  markdown: string;
}

export interface McpToolResult<T = unknown> {
  isError: boolean;
  tool: string;
  content: Array<{ type: "text"; text: string }>;
  structuredContent: T;
  meta: {
    rpcUrl: string;
    realmPath: string;
    chainId: string;
    readOnly: true;
  };
}
