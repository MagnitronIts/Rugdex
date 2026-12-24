tolk 1.5

import "@stdlib/common"
import "@gen/RugJettonWallet.code"
import "common/constants"
import "common/errors"
import "common/messages"
import "common/utils"

contract LaunchPool {
    author: "RugDEX"
    version: "1.0.0"
    description: "AMM LaunchPool with progressive sell floors, hold gates, O(1) loyalty rewards, and DeDust graduation"
    storage: LaunchPoolStorage
    incomingMessages: AllowedPoolMessage
}

struct PoolMarketState {
    tonReserve: coins
    tokenReserve: coins
    unpairedTokens: coins
    rewardPot: coins
    allocatedRewards: coins
    rewardDistributedTokens: coins
    holdAccumSec: uint64
    lastAboveAt: uint64
    buySeq: uint32
    closedAfterBuySeq: uint32
}

struct PoolLoyaltyState {
    totalB: coins
    totalM: uint128
    accA1: uint256
    accA2: uint256
    holderBalances: map<address, coins>
    refunds: map<address, coins>
}

struct PoolAddresses {
    minterAddress: address
    escrowAddress: address
    lockerAddress: address
}

struct PoolGradState {
    treasuryAddress: address
    gradFeePaid: coins
    lockedTon: coins
    gradTokenDeposit: coins
    tonDepositSent: bool
    tokenDepositSent: bool
    tonDepositConfirmed: bool
    tokenDepositConfirmed: bool
    escrowBurnSent: bool
    lpLocked: bool
    dedust: Cell<PoolDeDustInit>
}

struct LaunchPoolStorage {
    factoryAddress: address
    poolNonce: uint64
    initialized: bool
    tierId: uint8
    phase: uint8
    windowIdx: uint8
    launchTime: uint64
    market: Cell<PoolMarketState>?
    loyalty: Cell<PoolLoyaltyState>?
    addrs: Cell<PoolAddresses>?
    grad: Cell<PoolGradState>?
}

type AllowedPoolMessage =
    | InitPool
    | BuyTokens
    | TransferNotificationForRecipient
    | PoolClaimRewards
    | ClaimTonRefund
    | TriggerGraduation
    | RetryGraduation
    | WithdrawAllTestTon
    | DeDustDepositRejectedPayload
    | EscrowBurnConfirmed
    | ReturnExcessesBack
    | TopUpGrams

type PoolBounceOp =
    | DeDustNativeDepositLiquidity
    | AskToTransfer

fun LaunchPoolStorage.load(): LaunchPoolStorage {
    return LaunchPoolStorage.fromCell(contract.getData());
}

fun LaunchPoolStorage.save(self) {
    contract.setData(self.toCell());
}

fun calcSpotMarketCap(tonReserve: coins, tokenReserve: coins): coins {
    if (tokenReserve <= 0) {
        return 0;
    }
    return (((tonReserve as int) * (TOTAL_SUPPLY as int)) / (tokenReserve as int)) as coins;
}

fun windowCloseLevel(tier: TierParams, idx: uint8): coins {
    if (idx >= tier.windowCount) {
        return 0;
    }
    if (idx == 0 && tier.windowCount > 1) {
        return tier.windowFloor(1);
    }
    return tier.windowFloor(idx);
}

fun windowBreachFloor(tier: TierParams, idx: uint8): coins {
    if (idx >= tier.windowCount) {
        return 0;
    }
    return tier.windowFloor(idx);
}

fun calcEarnedReward(
    b: coins,
    a1Debt: uint256,
    accA1: uint256,
): coins {
    if (b == 0) {
        return 0;
    }
    val dA1 = accA1 >= a1Debt ? accA1 - a1Debt : 0;
    return ((b * dA1) / REWARD_SCALE) as coins;
}

fun emptyForwardPayload(): ForwardPayloadRemainder {
    return beginCell().storeBool(false).endCell().beginParse();
}

fun wrapRefForwardPayload(payloadCell: cell): ForwardPayloadRemainder {
    return beginCell().storeBool(true).storeRef(payloadCell).endCell().beginParse();
}

fun sendTokensFromPool(
    poolAddr: address,
    minterAddr: address,
    recipient: address,
    amount: coins,
    queryId: uint64,
    valueCoins: coins,
    sendMode: int,
    forwardTonAmount: coins,
    forwardPayload: ForwardPayloadRemainder,
    sendExcessesTo: address?,
) {
    val poolWalletAddr = calcAddressOfRugJettonWallet(
        poolAddr,
        minterAddr,
        poolAddr,
        rugJettonWalletCompiledCode(),
    );
    val transferMessage = createMessage({
        bounce: BounceMode.Only256BitsOfBody,
        dest: poolWalletAddr,
        value: valueCoins,
        body: AskToTransfer {
            queryId,
            jettonAmount: amount,
            transferRecipient: recipient,
            sendExcessesTo,
            customPayload: null,
            forwardTonAmount,
            forwardPayload,
        },
    });
    transferMessage.send(sendMode);
}

fun evaluateGate(
    mutate storage: LaunchPoolStorage,
    mutate market: PoolMarketState,
    tier: TierParams,
    isBuy: bool,
    now: uint64,
): bool {
    if (storage.phase >= PHASE_GRADUATING) {
        return false;
    }

    val mc = calcSpotMarketCap(market.tonReserve, market.tokenReserve);
    // Ratchet every profile's active sell floor as market cap clears the next
    // floor milestone. After an open window advances, the pool closes until
    // the next open threshold is held, and later sells use the higher floor.
    var ratcheted = false;
    if (storage.windowIdx < tier.windowCount) {
        if (
            tier.windowCount > 2 && storage.windowIdx < 2 &&
            mc > tier.windowFloor(2)
        ) {
            storage.windowIdx = 2;
            ratcheted = true;
        } else if (
            tier.windowCount > 1 && storage.windowIdx == 0 &&
            mc > tier.windowFloor(1)
        ) {
            storage.windowIdx = 1;
            ratcheted = true;
        }
    }
    if (ratcheted && storage.phase == PHASE_OPEN) {
        storage.phase = PHASE_CLOSED;
        market.holdAccumSec = 0;
        market.lastAboveAt = isBuy && mc > tier.windowOpen(storage.windowIdx) ? now : 0;
        market.closedAfterBuySeq = market.buySeq;
    }

    if (storage.phase == PHASE_OPEN && storage.windowIdx < tier.windowCount) {
        var level = windowCloseLevel(tier, storage.windowIdx);
        if (storage.tierId == TIER_TEST) {
            level = tier.windowFloor(storage.windowIdx);
        }
        var crossedClose = mc <= level;
        if (storage.tierId != TIER_TEST && storage.windowIdx == 0) {
            crossedClose = mc >= level;
        }
        if (crossedClose) {
            storage.phase = PHASE_CLOSED;
            storage.windowIdx += 1;
            market.holdAccumSec = 0;
            market.lastAboveAt = 0;
            market.closedAfterBuySeq = market.buySeq;
        }
    } else if (storage.windowIdx < tier.windowCount) {
        val openMc = tier.windowOpen(storage.windowIdx);
        if (mc <= openMc) {
            market.holdAccumSec = 0;
            market.lastAboveAt = 0;
        } else if (isBuy && market.buySeq > market.closedAfterBuySeq) {
            if (market.lastAboveAt == 0) {
                market.lastAboveAt = now;
            } else if (now > market.lastAboveAt) {
                market.holdAccumSec += (now - market.lastAboveAt);
                market.lastAboveAt = now;
            }
            if (market.holdAccumSec >= tier.holdSec) {
                storage.phase = PHASE_OPEN;
                market.holdAccumSec = 0;
                market.lastAboveAt = 0;
            }
        }
    }

    if (mc >= tier.gradMc) {
        return true;
    }
    return false;
}

fun beginGraduation(
    mutate storage: LaunchPoolStorage,
    mutate market: PoolMarketState,
    addrs: PoolAddresses,
    mutate grad: PoolGradState,
    queryId: uint64,
) {
    storage.phase = PHASE_GRADUATING;

    val actualTon = market.tonReserve;
    val gradFee = (((actualTon as int) * GRAD_FEE_BPS) / BPS_DENOM) as coins;
    val lockedTon = actualTon - gradFee;

    grad.gradFeePaid = gradFee;
    grad.lockedTon = lockedTon;
    grad.gradTokenDeposit = market.tokenReserve;
    market.tonReserve = 0;
    market.tokenReserve = 0;

    val dedust = PoolDeDustInit.fromCell(grad.dedust);
    val jettonAsset = addressToDeDustJettonAsset(addrs.minterAddress);

    // 1. Create DeDust jetton vault & volatile pool first (idempotent in DeDust v2)
    createMessage({
        bounce: BounceMode.NoBounce,
        dest: dedust.dedustFactory,
        value: DEDUST_CREATE_GAS,
        body: DeDustCreateVault {
            queryId,
            asset: jettonAsset,
        },
    }).send(SEND_MODE_PAY_FEES_SEPARATELY);

    createMessage({
        bounce: BounceMode.NoBounce,
        dest: dedust.dedustFactory,
        value: DEDUST_CREATE_GAS,
        body: DeDustCreateVolatilePool {
            queryId,
            asset0: DeDustAssetNative {},
            asset1: jettonAsset,
        },
    }).send(SEND_MODE_PAY_FEES_SEPARATELY);

    // 2. Unlock token transfers & burn on Minter
    createMessage({
        bounce: BounceMode.NoBounce,
        dest: addrs.minterAddress,
        value: 50000000,
        body: MarkMinterGraduated { queryId },
    }).send(SEND_MODE_PAY_FEES_SEPARATELY);

    // 3. Burn unpaired supply held in UnpairedEscrow
    if (market.unpairedTokens > 0 && !grad.escrowBurnSent) {
        createMessage({
            bounce: BounceMode.NoBounce,
            dest: addrs.escrowAddress,
            value: BURN_TX_GAS,
            body: BurnEscrowTokens {
                queryId,
                amount: market.unpairedTokens,
            },
        }).send(SEND_MODE_PAY_FEES_SEPARATELY);
    }

    // 4. Send 5% graduation fee to Treasury
    if (gradFee > 0) {
        createMessage({
            bounce: BounceMode.NoBounce,
            dest: grad.treasuryAddress,
            value: gradFee,
        }).send(SEND_MODE_PAY_FEES_SEPARATELY);
    }

    // 5. Self-trigger deposit step so vault/pool creation lands before jetton deposit
    createMessage({
        bounce: BounceMode.NoBounce,
        dest: contract.getAddress(),
        value: 20000000,
        body: RetryGraduation { queryId },
    }).send(SEND_MODE_PAY_FEES_SEPARATELY);
}

fun dispatchPendingDeposits(
    addrs: PoolAddresses,
    mutate grad: PoolGradState,
    queryId: uint64,
) {
    val dedust = PoolDeDustInit.fromCell(grad.dedust);
    val poolParams: DeDustPoolParams = {
        poolType: 0,
        asset0: DeDustAssetNative {},
        asset1: addressToDeDustJettonAsset(addrs.minterAddress),
    };
    val fulfillCell = DeDustLpFulfillPayload { queryId }.toCell();

    if (!grad.tonDepositConfirmed && !grad.tonDepositSent && grad.lockedTon > 0) {
        grad.tonDepositSent = true;
        val rejectTonCell = DeDustDepositRejectedPayload {
            queryId,
            isTonSide: true,
        }.toCell();
        createMessage({
            bounce: BounceMode.Only256BitsOfBody,
            dest: dedust.dedustNativeVault,
            value: grad.lockedTon + DEDUST_NATIVE_DEP_GAS,
            body: DeDustNativeDepositLiquidity {
                queryId,
                amount: grad.lockedTon,
                poolParams,
                minLpAmount: 0,
                asset0TargetBalance: grad.lockedTon,
                asset1TargetBalance: grad.gradTokenDeposit,
                fulfillPayload: fulfillCell,
                rejectPayload: rejectTonCell,
            },
        }).send(SEND_MODE_PAY_FEES_SEPARATELY);
    }

    if (!grad.tokenDepositConfirmed && !grad.tokenDepositSent && grad.gradTokenDeposit > 0) {
        grad.tokenDepositSent = true;
        val rejectTokCell = DeDustDepositRejectedPayload {
            queryId,
            isTonSide: false,
        }.toCell();
        val jettonDepCell = DeDustJettonDepositLiquidity {
            poolParams,
            minLpAmount: 0,
            asset0TargetBalance: grad.lockedTon,
            asset1TargetBalance: grad.gradTokenDeposit,
            fulfillPayload: fulfillCell,
            rejectPayload: rejectTokCell,
        }.toCell();

        sendTokensFromPool(
            contract.getAddress(),
            addrs.minterAddress,
            dedust.dedustJettonVault,
            grad.gradTokenDeposit,
            queryId,
            DEDUST_JETTON_DEP_TON + DEDUST_JETTON_DEP_FWD,
            SEND_MODE_PAY_FEES_SEPARATELY,
            DEDUST_JETTON_DEP_FWD,
            wrapRefForwardPayload(jettonDepCell),
            contract.getAddress(),
        );
    }
}

fun rejectSellAndRevert(
    addrs: PoolAddresses,
    seller: address,
    jettonAmount: coins,
    loyaltySnapCell: Cell<LoyaltySnapshot>,
    queryId: uint64,
) {
    val sellerWalletAddr = calcAddressOfRugJettonWallet(
        seller,
        addrs.minterAddress,
        contract.getAddress(),
        rugJettonWalletCompiledCode(),
    );

    createMessage({
        bounce: BounceMode.NoBounce,
        dest: sellerWalletAddr,
        value: 30000000,
        body: RevertSellFromPool {
            queryId,
            restoreAmount: 0,
            loyalty: loyaltySnapCell,
        },
    }).send(SEND_MODE_PAY_FEES_SEPARATELY);

    sendTokensFromPool(
        contract.getAddress(),
        addrs.minterAddress,
        seller,
        jettonAmount,
        queryId,
        0,
        SEND_MODE_CARRY_ALL_REMAINING_MESSAGE_VALUE,
        0,
        emptyForwardPayload(),
        seller,
    );
}

fun onInternalMessage(in: InMessage) {
    if (in.body.isEmpty()) {
        return;
    }
    val msg = lazy AllowedPoolMessage.fromSlice(in.body);

    match (msg) {
        InitPool => {
            var storage = lazy LaunchPoolStorage.load();
            assert (in.senderAddress == storage.factoryAddress) throw Errors.NotAuthorized;
            assert (!storage.initialized) throw Errors.AlreadyInitialized;

            val tierOpt = getTierParams(msg.tierId);
            assert (tierOpt != null) throw Errors.InvalidTier;
            val tier = tierOpt;

            assert (
                msg.seedTon >= tier.seedMin && msg.seedTon <= tier.seedMax
            ) throw Errors.InvalidSeedAmount;
            assert (
                msg.initialTokenReserve > 0 && msg.initialTokenReserve < TOTAL_SUPPLY
            ) throw Errors.InvalidAmount;
            assert (
                in.valueCoins >= msg.seedTon + GRADUATION_GAS_RESERVE
            ) throw Errors.NotEnoughGas;

            val market: PoolMarketState = {
                tonReserve: msg.seedTon,
                tokenReserve: msg.initialTokenReserve,
                unpairedTokens: TOTAL_SUPPLY - msg.initialTokenReserve,
                rewardPot: 0,
                allocatedRewards: 0,
                rewardDistributedTokens: 0,
                holdAccumSec: 0,
                lastAboveAt: 0,
                buySeq: 0,
                closedAfterBuySeq: 0,
            };
            val loyalty: PoolLoyaltyState = {
                totalB: 0,
                totalM: 0,
                accA1: 0,
                accA2: 0,
                holderBalances: [],
                refunds: [],
            };
            val initAddrs = InitPoolAddrs.fromCell(msg.addrs);
            val addrs: PoolAddresses = {
                minterAddress: initAddrs.minterAddress,
                escrowAddress: initAddrs.escrowAddress,
                lockerAddress: initAddrs.lockerAddress,
            };
            val grad: PoolGradState = {
                treasuryAddress: msg.treasuryAddress,
                gradFeePaid: 0,
                lockedTon: 0,
                gradTokenDeposit: 0,
                tonDepositSent: false,
                tokenDepositSent: false,
                tonDepositConfirmed: false,
                tokenDepositConfirmed: false,
                escrowBurnSent: false,
                lpLocked: false,
                dedust: msg.dedust,
            };

            storage.initialized = true;
            storage.tierId = msg.tierId;
            storage.phase = PHASE_LOCKED;
            storage.windowIdx = 0;
            storage.launchTime = blockchain.now();
            storage.market = market.toCell();
            storage.loyalty = loyalty.toCell();
            storage.addrs = addrs.toCell();
            storage.grad = grad.toCell();
            storage.save();
        }

        BuyTokens => {
            var storage = lazy LaunchPoolStorage.load();
            assert (storage.initialized) throw Errors.NotInitialized;
            assert (storage.phase < PHASE_GRADUATING) throw Errors.PoolNotTrading;

            val now = blockchain.now();
            assert (now <= msg.deadline) throw Errors.DeadlineExpired;
            assert (msg.buyAmount >= MIN_BUY_TON) throw Errors.AmountTooSmall;
            assert (in.valueCoins >= msg.buyAmount + BUY_EXECUTION_GAS) throw Errors.NotEnoughGas;

            var market = PoolMarketState.fromCell(storage.market!);
            var loyalty = PoolLoyaltyState.fromCell(storage.loyalty!);
            val addrs = PoolAddresses.fromCell(storage.addrs!);
            val tier = getTierParams(storage.tierId)!;
            val holderBalanceOpt = loyalty.holderBalances.get(in.senderAddress);
            var existingHolderBalance: coins = 0;
            if (holderBalanceOpt.isFound) {
                existingHolderBalance = holderBalanceOpt.loadValue();
            }
            val isExistingHolder = existingHolderBalance > 0;
            val marketCapBefore = calcSpotMarketCap(market.tonReserve, market.tokenReserve);

            val effectiveBuyInput = mulDivFloor(
                msg.buyAmount as int,
                BPS_DENOM - AMM_FEE_BPS,
                BPS_DENOM,
            ) as coins;
            // Reserve convention: net fee-adjusted input is used only for the token quote;
            // the full gross TON input is retained in tonReserve, so retained fees stay in the AMM.
            val tokensOut = mulDivFloor(
                market.tokenReserve as int,
                effectiveBuyInput as int,
                (market.tonReserve as int) + (effectiveBuyInput as int),
            ) as coins;

            assert (
                tokensOut > 0 && tokensOut < market.tokenReserve
            ) throw Errors.InsufficientPoolCapacity;
            assert (tokensOut >= msg.minTokensOut) throw Errors.SlippageExceeded;

            market.tokenReserve -= tokensOut;
            market.tonReserve += msg.buyAmount;
            market.buySeq += 1;

            val relNow = now >= storage.launchTime ? now - storage.launchTime : 0;
            var rewardCredit: coins = 0;
            val marketCapAfter = calcSpotMarketCap(market.tonReserve, market.tokenReserve);
            if (
                isExistingHolder && market.rewardPot > 0 && marketCapBefore > 0 &&
                marketCapAfter > marketCapBefore
            ) {
                rewardCredit = min(
                    market.rewardPot,
                    mulDivFloor(
                        market.rewardPot as int,
                        (marketCapAfter - marketCapBefore) as int,
                        (marketCapBefore as int) * 2,
                    ) as coins,
                );
                if (
                    market.rewardPot <= REWARD_DUST ||
                    market.rewardPot - rewardCredit <= REWARD_DUST
                ) {
                    rewardCredit = market.rewardPot;
                }
                market.rewardPot -= rewardCredit;
                market.allocatedRewards += rewardCredit;
                market.rewardDistributedTokens += rewardCredit;
            }

            loyalty.totalB += tokensOut;
            loyalty.totalM += mulDivFloor(
                tokensOut as int,
                relNow as int,
                1,
            ) as uint128;
            loyalty
                .holderBalances
                .set(
                    in.senderAddress,
                    existingHolderBalance + tokensOut,
                );

            val shouldGraduate = evaluateGate(mutate storage, mutate market, tier, true, now);

            val buyerPayload = PoolTransferLoyaltyPayload {
                kind: 1,
                accA1: loyalty.accA1,
                accA2: loyalty.accA2,
                eventRelTime: relNow,
                rewardCredit,
            }.toCell();

            // Send tokens to buyer (leave msg.buyAmount + 0.02 TON for compute in pool)
            val sendGas: coins = shouldGraduate
                ? (200000000 as coins)
                : (in.valueCoins - msg.buyAmount - 20000000);
            sendTokensFromPool(
                contract.getAddress(),
                addrs.minterAddress,
                in.senderAddress,
                tokensOut,
                msg.queryId,
                sendGas,
                SEND_MODE_REGULAR,
                10000000,
                wrapRefForwardPayload(buyerPayload),
                in.senderAddress,
            );

            if (shouldGraduate) {
                var grad = PoolGradState.fromCell(storage.grad!);
                beginGraduation(mutate storage, mutate market, addrs, mutate grad, msg.queryId);
                storage.grad = grad.toCell();
            }

            storage.market = market.toCell();
            storage.loyalty = loyalty.toCell();
            storage.save();
        }

        TransferNotificationForRecipient => {
            var storage = lazy LaunchPoolStorage.load();
            assert (storage.initialized) throw Errors.NotInitialized;
            val addrs = PoolAddresses.fromCell(storage.addrs!);

            // Check if this is LP token arrival from DeDust LP Wallet
            val grad = PoolGradState.fromCell(storage.grad!);
            val dedust = PoolDeDustInit.fromCell(grad.dedust);
            val pools = PoolDeDustPools.fromCell(dedust.pools);

            if (in.senderAddress == pools.dedustLpWallet) {
                assert (storage.phase == PHASE_GRADUATING) throw Errors.PoolNotGraduating;
                var gradMut = grad;
                gradMut.tonDepositConfirmed = true;
                gradMut.tokenDepositConfirmed = true;
                gradMut.lpLocked = true;
                storage.phase = PHASE_GRADUATED;
                storage.grad = gradMut.toCell();
                storage.save();

                // Permanently transfer LP tokens to LpLocker and record lock
                createMessage({
                    bounce: BounceMode.NoBounce,
                    dest: pools.dedustLpWallet,
                    value: 150000000,
                    body: AskToTransfer {
                        queryId: msg.queryId,
                        jettonAmount: msg.jettonAmount,
                        transferRecipient: addrs.lockerAddress,
                        sendExcessesTo: contract.getAddress(),
                        customPayload: null,
                        forwardTonAmount: 50000000,
                        forwardPayload: emptyForwardPayload(),
                    },
                }).send(SEND_MODE_PAY_FEES_SEPARATELY);

                createMessage({
                    bounce: BounceMode.NoBounce,
                    dest: addrs.lockerAddress,
                    value: 50000000,
                    body: RecordLpLock {
                        queryId: msg.queryId,
                        dedustPool: pools.dedustPool,
                        lpAmount: msg.jettonAmount,
                    },
                }).send(SEND_MODE_PAY_FEES_SEPARATELY);
                return;
            }

            // Otherwise must come from our own poolTokenWallet
            val expectedPoolWallet = calcAddressOfRugJettonWallet(
                contract.getAddress(),
                addrs.minterAddress,
                contract.getAddress(),
                rugJettonWalletCompiledCode(),
            );
            assert (in.senderAddress == expectedPoolWallet) throw Errors.NotValidWallet;

            var fp = msg.forwardPayload;
            var hasRef = false;
            if (fp.remainingBitsCount() >= 1) {
                hasRef = fp.loadBool();
            }
            if (!hasRef || fp.remainingRefsCount() == 0) {
                return;
            }

            val payloadCell = fp.loadRef();
            val ps = payloadCell.beginParse();
            if (ps.remainingBitsCount() < 32) {
                return;
            }
            val innerOp = ps.preloadUint(32);

            // Rejected Jetton-side liquidity deposit returned from DeDust
            if (innerOp == 0x52470109) {
                val rej = DeDustDepositRejectedPayload.fromCell(payloadCell);
                if (!rej.isTonSide && storage.phase == PHASE_GRADUATING) {
                    var gradMut = grad;
                    gradMut.tokenDepositSent = false;
                    storage.grad = gradMut.toCell();
                    storage.save();
                }
                return;
            }

            if (innerOp != 0x52470103) {
                return;
            }

            // Handle SellForwardPayload from seller wallet -> poolTokenWallet -> LaunchPool
            val sp = SellForwardPayload.fromCell(payloadCell);
            val seller = sp.seller;
            val snap = LoyaltySnapshot.fromCell(sp.loyalty);
            val now = blockchain.now();

            if (
                storage.phase >= PHASE_GRADUATING || now > sp.deadline || msg.jettonAmount <
                MIN_SELL_TOKENS
            ) {
                rejectSellAndRevert(
                    addrs,
                    seller,
                    msg.jettonAmount,
                    sp.loyalty,
                    msg.queryId,
                );
                return;
            }

            var market = PoolMarketState.fromCell(storage.market!);
            var loyalty = PoolLoyaltyState.fromCell(storage.loyalty!);
            val tier = getTierParams(storage.tierId)!;

            val requested = msg.jettonAmount;
            val wasOpen = storage.phase == PHASE_OPEN;
            val floorMc = windowBreachFloor(tier, storage.windowIdx);

            var breach = false;
            if (wasOpen && floorMc > 0 && requested <= TOTAL_SUPPLY - market.tokenReserve) {
                val effectiveTestTokens = mulDivFloor(
                    requested as int,
                    BPS_DENOM - AMM_FEE_BPS,
                    BPS_DENOM,
                );
                val outTest = mulDivFloor(
                    market.tonReserve as int,
                    effectiveTestTokens,
                    (market.tokenReserve as int) + effectiveTestTokens,
                ) as coins;
                val mcAfter = calcSpotMarketCap(
                    market.tonReserve - outTest,
                    market.tokenReserve + requested,
                );
                breach = mcAfter < floorMc;
                if (storage.tierId == TIER_TEST) {
                    breach = mcAfter <= floorMc;
                }
            }

            var pen: coins = 0;
            var sellTokens = requested;
            if (!wasOpen || breach) {
                pen = mulDivFloor(requested as int, SELL_FORFEIT_BPS, BPS_DENOM) as coins;
                sellTokens = requested - pen;
            }

            if (sellTokens == 0 || sellTokens > TOTAL_SUPPLY - market.tokenReserve) {
                rejectSellAndRevert(
                    addrs,
                    seller,
                    msg.jettonAmount,
                    sp.loyalty,
                    msg.queryId,
                );
                return;
            }

            val effectiveSellTokens = mulDivFloor(
                sellTokens as int,
                BPS_DENOM - AMM_FEE_BPS,
                BPS_DENOM,
            );
            val tonOut = mulDivFloor(
                market.tonReserve as int,
                effectiveSellTokens,
                (market.tokenReserve as int) + effectiveSellTokens,
            ) as coins;

            if (tonOut == 0 || tonOut >= market.tonReserve || tonOut < sp.minTonOut) {
                rejectSellAndRevert(
                    addrs,
                    seller,
                    msg.jettonAmount,
                    sp.loyalty,
                    msg.queryId,
                );
                return;
            }

            // Commit AMM reserve updates
            market.tokenReserve += sellTokens;
            market.tonReserve -= tonOut;

            // Recycle seller's forfeited unclaimed rewards back into undistributed pot
            val earned = calcEarnedReward(
                snap.b,
                snap.a1Debt,
                loyalty.accA1,
            );
            val forfeitedRewards = min(snap.pending + earned, market.allocatedRewards);
            market.allocatedRewards -= forfeitedRewards;

            // The forfeiting seller's unclaimed rewards are split with the token penalty.
            val totalForfeit = pen + forfeitedRewards;
            val holderShare = totalForfeit / 2;
            val buyShare = totalForfeit - holderShare;
            market.rewardPot += buyShare;

            // Reset seller loyalty on remaining principal before allocating the holder share.
            val relNow = now >= storage.launchTime ? now - storage.launchTime : 0;
            val newB: coins = snap.b >= requested ? snap.b - requested : 0;
            val newM: uint128 = (newB as uint128) * (relNow as uint128);
            val prevTotalB: coins = loyalty.totalB >= snap.b
                ? loyalty.totalB - snap.b
                : (0 as coins);
            loyalty.totalB = prevTotalB + newB;
            loyalty.totalM = (loyalty.totalM >= snap.m ? loyalty.totalM - snap.m : 0) + newM;
            if (newB > 0) {
                loyalty.holderBalances.set(seller, newB);
            } else {
                loyalty.holderBalances.delete(seller);
            }

            var sellerRewardCredit: coins = 0;
            if (holderShare > 0 && loyalty.totalB > 0) {
                val rewardPerToken = mulDivFloor(
                    holderShare as int,
                    REWARD_SCALE,
                    loyalty.totalB as int,
                );
                if (rewardPerToken > 0) {
                    val actualDist = mulDivFloor(
                        loyalty.totalB as int,
                        rewardPerToken,
                        REWARD_SCALE,
                    ) as coins;
                    loyalty.accA1 += rewardPerToken as uint256;
                    market.allocatedRewards += actualDist;
                    market.rewardDistributedTokens += actualDist;
                    sellerRewardCredit = mulDivFloor(
                        newB as int,
                        rewardPerToken,
                        REWARD_SCALE,
                    ) as coins;
                    market.rewardPot += holderShare - actualDist;
                } else {
                    market.rewardPot += holderShare;
                }
            } else {
                // There is nobody left to receive the immediate holder half.
                market.rewardPot += holderShare;
            }

            if (breach) {
                storage.phase = PHASE_CLOSED;
                storage.windowIdx += 1;
                market.holdAccumSec = 0;
                market.lastAboveAt = 0;
                market.closedAfterBuySeq = market.buySeq;
            } else {
                evaluateGate(mutate storage, mutate market, tier, false, now);
            }

            storage.market = market.toCell();
            storage.loyalty = loyalty.toCell();
            storage.save();

            val sellerWalletAddr = calcAddressOfRugJettonWallet(
                seller,
                addrs.minterAddress,
                contract.getAddress(),
                rugJettonWalletCompiledCode(),
            );

            // Sync seller wallet loyalty & unlock inFlightOp
            createMessage({
                bounce: BounceMode.NoBounce,
                dest: sellerWalletAddr,
                value: 30000000,
                body: SyncLoyaltyDetailed {
                    queryId: msg.queryId,
                    newB,
                    newM,
                    accA1: loyalty.accA1,
                    accA2: loyalty.accA2,
                    newPending: sellerRewardCredit,
                },
            }).send(SEND_MODE_PAY_FEES_SEPARATELY);

            // Pay net TON out to seller (keeping remaining pool TON intact)
            createMessage({
                bounce: BounceMode.NoBounce,
                dest: seller,
                value: tonOut,
            }).send(SEND_MODE_PAY_FEES_SEPARATELY);
        }

        PoolClaimRewards => {
            var storage = lazy LaunchPoolStorage.load();
            assert (storage.initialized) throw Errors.NotInitialized;
            val addrs = PoolAddresses.fromCell(storage.addrs!);
            val expectedWallet = calcAddressOfRugJettonWallet(
                msg.holder,
                addrs.minterAddress,
                contract.getAddress(),
                rugJettonWalletCompiledCode(),
            );
            assert (in.senderAddress == expectedWallet) throw Errors.NotValidWallet;

            var market = PoolMarketState.fromCell(storage.market!);
            var loyalty = PoolLoyaltyState.fromCell(storage.loyalty!);
            val snap = LoyaltySnapshot.fromCell(msg.loyalty);

            val earned = calcEarnedReward(
                snap.b,
                snap.a1Debt,
                loyalty.accA1,
            );
            val claimable = min(snap.pending + earned, market.allocatedRewards);
            assert (claimable > 0) throw Errors.NoRewardsAvailable;

            val now = blockchain.now();
            val relNow = now >= storage.launchTime ? now - storage.launchTime : 0;

            market.allocatedRewards -= claimable;
            loyalty.totalB += claimable;
            loyalty.totalM += (claimable as uint128) * (relNow as uint128);
            val holderBalanceOpt = loyalty.holderBalances.get(msg.holder);
            var holderBalance: coins = 0;
            if (holderBalanceOpt.isFound) {
                holderBalance = holderBalanceOpt.loadValue();
            }
            loyalty.holderBalances.set(msg.holder, holderBalance + claimable);

            storage.market = market.toCell();
            storage.loyalty = loyalty.toCell();
            storage.save();

            val claimPayload = PoolTransferLoyaltyPayload {
                kind: 2,
                accA1: loyalty.accA1,
                accA2: loyalty.accA2,
                eventRelTime: relNow,
                rewardCredit: 0,
            }.toCell();

            sendTokensFromPool(
                contract.getAddress(),
                addrs.minterAddress,
                msg.holder,
                claimable,
                msg.queryId,
                0,
                SEND_MODE_CARRY_ALL_REMAINING_MESSAGE_VALUE,
                10000000,
                wrapRefForwardPayload(claimPayload),
                msg.holder,
            );
        }

        ClaimTonRefund => {
            var storage = lazy LaunchPoolStorage.load();
            assert (storage.initialized) throw Errors.NotInitialized;
            var loyalty = PoolLoyaltyState.fromCell(storage.loyalty!);
            val found = loyalty.refunds.get(in.senderAddress);
            assert (found.isFound) throw Errors.NoRefundAvailable;
            val amount = found.loadValue();
            assert (amount > 0) throw Errors.NoRefundAvailable;

            loyalty.refunds.delete(in.senderAddress);
            storage.loyalty = loyalty.toCell();
            storage.save();

            createMessage({
                bounce: BounceMode.NoBounce,
                dest: in.senderAddress,
                value: amount,
            }).send(SEND_MODE_PAY_FEES_SEPARATELY);
        }

        TriggerGraduation => {
            var storage = lazy LaunchPoolStorage.load();
            assert (storage.initialized) throw Errors.NotInitialized;
            assert (storage.phase < PHASE_GRADUATING) throw Errors.PoolNotTrading;

            var market = PoolMarketState.fromCell(storage.market!);
            val addrs = PoolAddresses.fromCell(storage.addrs!);
            val tier = getTierParams(storage.tierId)!;
            val mc = calcSpotMarketCap(market.tonReserve, market.tokenReserve);
            assert (mc >= tier.gradMc) throw Errors.NotGraduated;

            var grad = PoolGradState.fromCell(storage.grad!);
            beginGraduation(mutate storage, mutate market, addrs, mutate grad, msg.queryId);
            storage.market = market.toCell();
            storage.grad = grad.toCell();
            storage.save();
        }

        RetryGraduation => {
            var storage = lazy LaunchPoolStorage.load();
            assert (storage.initialized) throw Errors.NotInitialized;
            assert (storage.phase == PHASE_GRADUATING) throw Errors.PoolNotGraduating;

            val addrs = PoolAddresses.fromCell(storage.addrs!);
            var market = PoolMarketState.fromCell(storage.market!);
            var grad = PoolGradState.fromCell(storage.grad!);
            if (grad.gradTokenDeposit > 0 && !grad.escrowBurnSent) {
                createMessage({
                    bounce: BounceMode.NoBounce,
                    dest: addrs.escrowAddress,
                    value: BURN_TX_GAS,
                    body: BurnEscrowTokens {
                        queryId: msg.queryId,
                        amount: market.unpairedTokens,
                    },
                }).send(SEND_MODE_PAY_FEES_SEPARATELY);
            }
            dispatchPendingDeposits(addrs, mutate grad, msg.queryId);
            storage.grad = grad.toCell();
            storage.save();
        }

        WithdrawAllTestTon => {
            val storage = lazy LaunchPoolStorage.load();
            assert (storage.initialized) throw Errors.NotInitialized;
            assert (in.senderAddress == TEST_TON_WITHDRAWAL_ADDRESS) throw Errors.NotAuthorized;
            assert (storage.tierId == TIER_TEST) throw Errors.InvalidTier;
            createMessage({
                bounce: BounceMode.NoBounce,
                dest: TEST_TON_WITHDRAWAL_ADDRESS,
                value: 0,
            }).send(SEND_MODE_CARRY_ALL_BALANCE);
        }

        DeDustDepositRejectedPayload => {
            var storage = lazy LaunchPoolStorage.load();
            assert (storage.initialized) throw Errors.NotInitialized;
            assert (storage.phase == PHASE_GRADUATING) throw Errors.PoolNotGraduating;

            var grad = PoolGradState.fromCell(storage.grad!);
            val dedust = PoolDeDustInit.fromCell(grad.dedust);
            val pools = PoolDeDustPools.fromCell(dedust.pools);
            assert (
                in.senderAddress == dedust.dedustNativeVault || in.senderAddress == pools.dedustPool
            ) throw Errors.InvalidDeDustSender;

            if (msg.isTonSide) {
                grad.tonDepositSent = false;
            } else {
                grad.tokenDepositSent = false;
            }
            storage.grad = grad.toCell();
            storage.save();
        }

        EscrowBurnConfirmed => {
            var storage = lazy LaunchPoolStorage.load();
            assert (storage.initialized) throw Errors.NotInitialized;
            assert (storage.phase == PHASE_GRADUATING) throw Errors.PoolNotGraduating;

            val addrs = PoolAddresses.fromCell(storage.addrs!);
            assert (in.senderAddress == addrs.escrowAddress) throw Errors.NotAuthorized;

            var grad = PoolGradState.fromCell(storage.grad!);
            grad.escrowBurnSent = true;
            storage.grad = grad.toCell();
            storage.save();
        }

        ReturnExcessesBack => {}
        TopUpGrams => {}

        else => throw 0xFFFF,
    }
}

fun onBouncedMessage(in: InMessageBounced) {
    in.bouncedBody.skipBouncedPrefix();
    val bounced = lazy PoolBounceOp.fromSlice(in.bouncedBody);
    var storage = lazy LaunchPoolStorage.load();
    if (!storage.initialized || storage.phase != PHASE_GRADUATING) {
        return;
    }

    var grad = PoolGradState.fromCell(storage.grad!);
    match (bounced) {
        DeDustNativeDepositLiquidity => {
            grad.tonDepositSent = false;
            storage.grad = grad.toCell();
            storage.save();
        }
        AskToTransfer => {
            grad.tokenDepositSent = false;
            storage.grad = grad.toCell();
            storage.save();
        }
    }
}

get fun get_pool_state(): (
    uint8,
    uint8,
    uint8,
    coins,
    coins,
    coins,
    coins,
    coins,
    uint64,
) {
    val storage = lazy LaunchPoolStorage.load();
    if (!storage.initialized) {
        return (
            storage.phase,
            storage.tierId,
            storage.windowIdx,
            0,
            0,
            0,
            0,
            0,
            0,
        );
    }
    val market = PoolMarketState.fromCell(storage.market!);
    return (
        storage.phase,
        storage.tierId,
        storage.windowIdx,
        market.tonReserve,
        market.tokenReserve,
        market.unpairedTokens,
        market.rewardPot,
        market.allocatedRewards,
        storage.launchTime,
    );
}

get fun get_pool_addresses(): (address, address, address, address, address) {
    val storage = lazy LaunchPoolStorage.load();
    val addrs = PoolAddresses.fromCell(storage.addrs!);
    val grad = PoolGradState.fromCell(storage.grad!);
    return (
        storage.factoryAddress,
        addrs.minterAddress,
        addrs.escrowAddress,
        addrs.lockerAddress,
        grad.treasuryAddress,
    );
}

get fun get_loyalty_globals(): (coins, uint128, uint256, uint256, coins) {
    val storage = lazy LaunchPoolStorage.load();
    val market = PoolMarketState.fromCell(storage.market!);
    val loyalty = PoolLoyaltyState.fromCell(storage.loyalty!);
    return (
        loyalty.totalB,
        loyalty.totalM,
        loyalty.accA1,
        loyalty.accA2,
        market.rewardDistributedTokens,
    );
}

get fun get_gate_state(): (
    uint8,
    uint8,
    uint64,
    uint64,
    uint32,
    uint32,
) {
    val storage = lazy LaunchPoolStorage.load();
    val market = PoolMarketState.fromCell(storage.market!);
    return (
        storage.phase,
        storage.windowIdx,
        market.holdAccumSec,
        market.lastAboveAt,
        market.buySeq,
        market.closedAfterBuySeq,
    );
}

get fun get_graduation_state(): (
    uint8,
    coins,
    coins,
    coins,
    bool,
    bool,
    bool,
    bool,
) {
    val storage = lazy LaunchPoolStorage.load();
    val grad = PoolGradState.fromCell(storage.grad!);
    return (
        storage.phase,
        grad.gradFeePaid,
        grad.lockedTon,
        grad.gradTokenDeposit,
        grad.tonDepositSent,
        grad.tokenDepositSent,
        grad.escrowBurnSent,
        grad.lpLocked,
    );
}

get fun get_spot_market_cap(): coins {
    val storage = lazy LaunchPoolStorage.load();
    if (!storage.initialized) {
        return 0;
    }
    val market = PoolMarketState.fromCell(storage.market!);
    return calcSpotMarketCap(market.tonReserve, market.tokenReserve);
}

get fun get_quote_buy(tonAmount: coins): coins {
    val storage = lazy LaunchPoolStorage.load();
    if (!storage.initialized || storage.phase >= PHASE_GRADUATING || tonAmount <= 0) {
        return 0;
    }
    val market = PoolMarketState.fromCell(storage.market!);
    val effectiveBuyInput = mulDivFloor(
        tonAmount as int,
        BPS_DENOM - AMM_FEE_BPS,
        BPS_DENOM,
    ) as coins;
    return mulDivFloor(
        market.tokenReserve as int,
        effectiveBuyInput as int,
        (market.tonReserve as int) + (effectiveBuyInput as int),
    ) as coins;
}

get fun get_quote_sell(tokenAmount: coins): (coins, coins, bool) {
    val storage = lazy LaunchPoolStorage.load();
    if (!storage.initialized || storage.phase >= PHASE_GRADUATING || tokenAmount <= 0) {
        return (0, 0, false);
    }
    val market = PoolMarketState.fromCell(storage.market!);
    val tier = getTierParams(storage.tierId)!;
    val wasOpen = storage.phase == PHASE_OPEN;
    val floorMc = windowBreachFloor(tier, storage.windowIdx);
    var breach = false;
    if (wasOpen && floorMc > 0 && tokenAmount <= TOTAL_SUPPLY - market.tokenReserve) {
        val effectiveTestTokens = mulDivFloor(
            tokenAmount as int,
            BPS_DENOM - AMM_FEE_BPS,
            BPS_DENOM,
        );
        val outTest = mulDivFloor(
            market.tonReserve as int,
            effectiveTestTokens,
            (market.tokenReserve as int) + effectiveTestTokens,
        ) as coins;
        val mcAfter = calcSpotMarketCap(
            market.tonReserve - outTest,
            market.tokenReserve + tokenAmount,
        );
        breach = mcAfter < floorMc;
        if (storage.tierId == TIER_TEST) {
            breach = mcAfter <= floorMc;
        }
    }
    var pen: coins = 0;
    var sellTokens = tokenAmount;
    if (!wasOpen || breach) {
        pen = mulDivFloor(tokenAmount as int, SELL_FORFEIT_BPS, BPS_DENOM) as coins;
        sellTokens = tokenAmount - pen;
    }
    val effectiveSellTokens = mulDivFloor(
        sellTokens as int,
        BPS_DENOM - AMM_FEE_BPS,
        BPS_DENOM,
    );
    val tonOut = mulDivFloor(
        market.tonReserve as int,
        effectiveSellTokens,
        (market.tokenReserve as int) + effectiveSellTokens,
    ) as coins;
    return (tonOut, pen, breach);
}
