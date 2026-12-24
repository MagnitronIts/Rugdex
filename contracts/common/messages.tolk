tolk 1.5

// TEP-74 / TEP-89 standard Jetton message structs
type ForwardPayloadRemainder = RemainingBitsAndRefs

struct (0b0) PayloadInline {
    value: RemainingBitsAndRefs
}

struct (0b1) PayloadInRef {
    value: Cell<RemainingBitsAndRefs>
}

struct (0x0f8a7ea5) AskToTransfer {
    queryId: uint64
    jettonAmount: coins
    transferRecipient: address
    sendExcessesTo: address?
    customPayload: cell?
    forwardTonAmount: coins
    @abi.clientType(PayloadInline | PayloadInRef)
    forwardPayload: ForwardPayloadRemainder
}

struct (0x7362d09c) TransferNotificationForRecipient {
    queryId: uint64
    jettonAmount: coins
    transferInitiator: address?
    @abi.clientType(PayloadInline | PayloadInRef)
    forwardPayload: ForwardPayloadRemainder
}

struct (0x178d4519) InternalTransferStep {
    queryId: uint64
    jettonAmount: coins
    transferInitiator: address?
    sendExcessesTo: address?
    forwardTonAmount: coins
    @abi.clientType(PayloadInline | PayloadInRef)
    forwardPayload: ForwardPayloadRemainder
}

struct (0xd53276db) ReturnExcessesBack {
    queryId: uint64
}

struct (0x595f07bc) AskToBurn {
    queryId: uint64
    jettonAmount: coins
    sendExcessesTo: address?
    customPayload: cell?
}

struct (0x7bdd97de) BurnNotificationForMinter {
    queryId: uint64
    jettonAmount: coins
    burnInitiator: address
    sendExcessesTo: address?
}

struct (0x2c76b973) RequestWalletAddress {
    queryId: uint64
    ownerAddress: address
    includeOwnerAddress: bool
}

struct (0xd1735400) ResponseWalletAddress {
    queryId: uint64
    jettonWalletAddress: address?
    ownerAddress: Cell<address>?
}

struct (0xd372158c) TopUpGrams {}

// Verified DeDust v2 types and messages (docs.dedust.io)
struct (0b0000) DeDustAssetNative {}

struct (0b0001) DeDustAssetJetton {
    workchainId: int8
    accountHash: uint256
}

type DeDustAsset = DeDustAssetNative | DeDustAssetJetton

struct DeDustPoolParams {
    poolType: uint1 // 0 = volatile, 1 = stable
    asset0: DeDustAsset
    asset1: DeDustAsset
}

struct (0x21cfe02b) DeDustCreateVault {
    queryId: uint64
    asset: DeDustAsset
}

struct (0x97d51f2f) DeDustCreateVolatilePool {
    queryId: uint64
    asset0: DeDustAsset
    asset1: DeDustAsset
}

@overflow1023_policy("suppress")
struct (0xd55e4686) DeDustNativeDepositLiquidity {
    queryId: uint64
    amount: coins
    poolParams: DeDustPoolParams
    minLpAmount: coins
    asset0TargetBalance: coins
    asset1TargetBalance: coins
    fulfillPayload: cell?
    rejectPayload: cell?
}

struct (0x40e108d6) DeDustJettonDepositLiquidity {
    poolParams: DeDustPoolParams
    minLpAmount: coins
    asset0TargetBalance: coins
    asset1TargetBalance: coins
    fulfillPayload: cell?
    rejectPayload: cell?
}

struct (0x166cedee) DeDustCancelDeposit {
    queryId: uint64
    payload: cell?
}

// LaunchpadFactory messages
struct (0x52470001) CreateLaunch {
    queryId: uint64
    tierId: uint8
    seedTon: coins
    metadata: cell
}

struct (0x52470002) SetFactoryPaused {
    queryId: uint64
    paused: bool
}

struct (0x52470003) UpdateFactoryConfig {
    queryId: uint64
    newTreasury: address
    newDedustFactory: address
    newDedustNativeVault: address
}

// LaunchPool messages
struct PoolDeDustPools {
    dedustPool: address
    dedustLpWallet: address
}

struct PoolDeDustInit {
    dedustFactory: address
    dedustNativeVault: address
    dedustJettonVault: address
    pools: Cell<PoolDeDustPools>
}

struct InitPoolAddrs {
    minterAddress: address
    escrowAddress: address
    lockerAddress: address
}

struct (0x52470101) InitPool {
    queryId: uint64
    tierId: uint8
    seedTon: coins
    initialTokenReserve: coins
    treasuryAddress: address
    addrs: Cell<InitPoolAddrs>
    dedust: Cell<PoolDeDustInit>
}

struct (0x52470102) BuyTokens {
    queryId: uint64
    buyAmount: coins
    minTokensOut: coins
    deadline: uint64
}

// Shared snapshot for loyalty fields so messages stay well within 1023 bits
struct LoyaltySnapshot {
    b: coins
    m: uint128
    a1Debt: uint256
    a2Debt: uint256
    pending: coins
}

// Carried inside forwardPayload when selling via RugJettonWallet -> PoolTokenWallet
struct (0x52470103) SellForwardPayload {
    minTonOut: coins
    deadline: uint64
    seller: address
    sellTxTime: uint64
    loyalty: Cell<LoyaltySnapshot>
}

struct (0x52470104) PoolClaimRewards {
    queryId: uint64
    holder: address
    loyalty: Cell<LoyaltySnapshot>
}

struct (0x52470105) ClaimTonRefund {
    queryId: uint64
}

struct (0x52470106) TriggerGraduation {
    queryId: uint64
}

struct (0x52470107) RetryGraduation {
    queryId: uint64
}

struct (0x52470108) DeDustLpFulfillPayload {
    queryId: uint64
}

struct (0x52470109) DeDustDepositRejectedPayload {
    queryId: uint64
    isTonSide: bool
}

struct (0x5247010a) WithdrawAllTestTon {
    queryId: uint64
}

// RugJettonMinter messages
struct (0x52470201) MintInitialSupply {
    queryId: uint64
    poolAddress: address
    poolTokens: coins
    escrowAddress: address
    escrowTokens: coins
}

struct (0x52470202) MarkMinterGraduated {
    queryId: uint64
}

struct (0x52470203) VerifyGraduatedTransfer {
    queryId: uint64
    walletOwner: address
    transferRequest: Cell<AskToTransfer>
}

struct (0x52470204) RequestWalletSync {
    queryId: uint64
    walletOwner: address
}

// RugJettonWallet custom & loyalty sync messages
// Passed inside InternalTransferStep.forwardPayload from LaunchPool -> Buyer/Claimer wallet
struct (0x52470301) PoolTransferLoyaltyPayload {
    kind: uint8 // 1 = buy, 2 = claim
    accA1: uint256
    accA2: uint256
    eventRelTime: uint64
    rewardCredit: coins
}

struct (0x52470302) GraduatedTransferConfirmed {
    queryId: uint64
    executeTransfer: Cell<AskToTransfer>?
}

struct (0x52470303) SyncLoyaltyFromPool {
    queryId: uint64
    accA1: uint256
    accA2: uint256
}

struct (0x52470304) RevertSellFromPool {
    queryId: uint64
    restoreAmount: coins
    loyalty: Cell<LoyaltySnapshot>
}

struct (0x52470305) WalletClaimRewards {
    queryId: uint64
}

struct (0x52470306) WalletUnlockSync {
    queryId: uint64
}

struct (0x52470307) SyncLoyaltyDetailed {
    queryId: uint64
    newB: coins
    newM: uint128
    accA1: uint256
    accA2: uint256
    newPending: coins
}

// UnpairedEscrow messages
struct (0x52470401) BurnEscrowTokens {
    queryId: uint64
    amount: coins
}

struct (0x52470402) InitEscrowWallet {
    queryId: uint64
    escrowTokenWallet: address
    minterAddress: address
}

struct (0x52470403) EscrowBurnConfirmed {
    queryId: uint64
}

struct (0x52470404) EscrowAskToBurn {
    queryId: uint64
    jettonAmount: coins
    sendExcessesTo: address?
}

// DeDust mock internal orchestration messages
struct (0x52470601) InitDeDustPool {
    queryId: uint64
    depositCode: cell
}

struct (0x52470602) DepositVaultLiquidity {
    queryId: uint64
    poolAddress: address
    isNative: bool
    amount: coins
    target0: coins
    target1: coins
    minLpAmount: coins
    fulfillPayload: cell?
    rejectPayload: cell?
}

struct (0x52470603) DeDustPoolDeposit {
    queryId: uint64
    owner: address
    amount0: coins
    amount1: coins
    minLpAmount: coins
    fulfillPayload: cell?
    rejectPayload: cell?
}

// LpLocker init/status messages (no withdrawal exists!)
struct (0x52470501) RecordLpLock {
    queryId: uint64
    dedustPool: address
    lpAmount: coins
}

fun ForwardPayloadRemainder.checkIsCorrectTlbEither(self) {
    var copy = self;
    if (copy.loadMaybeRef() != null) {
        copy.assertEnd();
    }
}
