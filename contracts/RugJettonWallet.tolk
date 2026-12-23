tolk 1.5

import "@stdlib/gas-payments"
import "common/constants"
import "common/errors"
import "common/messages"
import "common/utils"

contract RugJettonWallet {
    author: "RugDEX"
    version: "1.0.0"
    description: "TEP-74 Jetton Wallet with pre-graduation transfer guard and O(1) loyalty state"
    storage: RugWalletStorage
    incomingMessages: AllowedWalletMessage
}

struct SellUserForwardPayload {
    minTonOut: coins
    deadline: uint64
}

type AllowedWalletMessage =
    | AskToTransfer
    | AskToBurn
    | InternalTransferStep
    | TopUpGrams
    | GraduatedTransferConfirmed
    | SyncLoyaltyFromPool
    | SyncLoyaltyDetailed
    | RevertSellFromPool
    | WalletClaimRewards
    | WalletUnlockSync
    | EscrowBurnConfirmed
    | EscrowAskToBurn

type WalletBounceOp =
    | InternalTransferStep
    | BurnNotificationForMinter
    | PoolClaimRewards
    | VerifyGraduatedTransfer
    | RequestWalletSync

fun RugWalletStorage.load(): RugWalletStorage {
    return RugWalletStorage.fromCell(contract.getData());
}

fun RugWalletStorage.save(self) {
    contract.setData(self.toCell());
}

fun calcEarned(
    b: coins,
    m: uint128,
    a1Debt: uint256,
    a2Debt: uint256,
    accA1: uint256,
    accA2: uint256,
): coins {
    if (b == 0) {
        return 0;
    }
    val dA1 = accA1 >= a1Debt ? accA1 - a1Debt : 0;
    val dA2 = accA2 >= a2Debt ? accA2 - a2Debt : 0;
    val term1 = b * dA1;
    val term2 = (m as int) * dA2;
    if (term1 <= term2) {
        return 0;
    }
    return ((term1 - term2) / REWARD_SCALE) as coins;
}

fun executeOutgoingTransfer(
    mutate storage: RugWalletStorage,
    inValueCoins: coins,
    _inForwardFee: coins,
    msg: AskToTransfer,
) {
    assert (msg.transferRecipient.getWorkchain() == WORKCHAIN_BASE) throw Errors.WrongWorkchain;
    assert (inValueCoins >= msg.forwardTonAmount + WALLET_TRANSFER_GAS) throw Errors.NotEnoughGas;
    assert (storage.jettonBalance >= msg.jettonAmount) throw Errors.BalanceError;

    storage.jettonBalance -= msg.jettonAmount;
    storage.save();

    val destWallet = calcDeployedRugJettonWallet(
        msg.transferRecipient,
        storage.minterAddress,
        storage.launchPoolAddress,
        contract.getCode(),
    );
    val deployMsg = createMessage({
        bounce: BounceMode.Only256BitsOfBody,
        dest: destWallet,
        value: 0,
        body: InternalTransferStep {
            queryId: msg.queryId,
            jettonAmount: msg.jettonAmount,
            transferInitiator: storage.ownerAddress,
            sendExcessesTo: msg.sendExcessesTo,
            forwardTonAmount: msg.forwardTonAmount,
            forwardPayload: msg.forwardPayload,
        },
    });
    deployMsg.send(SEND_MODE_CARRY_ALL_REMAINING_MESSAGE_VALUE | SEND_MODE_BOUNCE_ON_ACTION_FAIL);
}

fun onBouncedMessage(in: InMessageBounced) {
    in.bouncedBody.skipBouncedPrefix();
    val bounced = lazy WalletBounceOp.fromSlice(in.bouncedBody);
    var storage = lazy RugWalletStorage.load();
    var loyalty = WalletLoyalty.fromCell(storage.loyalty);

    match (bounced) {
        InternalTransferStep => {
            storage.jettonBalance += bounced.jettonAmount;
            loyalty.inFlightOp = false;
            storage.loyalty = loyalty.toCell();
            storage.save();
        }
        BurnNotificationForMinter => {
            storage.jettonBalance += bounced.jettonAmount;
            storage.save();
        }
        PoolClaimRewards => {
            loyalty.inFlightOp = false;
            storage.loyalty = loyalty.toCell();
            storage.save();
        }
        VerifyGraduatedTransfer => {
            // Minter rejected transfer because token is not yet graduated
            loyalty.inFlightOp = false;
            storage.loyalty = loyalty.toCell();
            storage.save();
        }
        RequestWalletSync => {
            // Minter not graduated yet; keep isGraduated = false
        }
    }
}

fun onInternalMessage(in: InMessage) {
    val msg = lazy AllowedWalletMessage.fromSlice(in.body);

    match (msg) {
        InternalTransferStep => {
            var storage = lazy RugWalletStorage.load();
            if (in.senderAddress != storage.minterAddress) {
                val expectedSender = calcAddressOfRugJettonWallet(
                    msg.transferInitiator!,
                    storage.minterAddress,
                    storage.launchPoolAddress,
                    contract.getCode(),
                );
                assert (in.senderAddress == expectedSender) throw Errors.NotValidWallet;
            }

            storage.jettonBalance += msg.jettonAmount;

            // Update loyalty if received from LaunchPool (buy or reward claim)
            val isFromPool = msg.transferInitiator != null &&
                msg.transferInitiator == storage.launchPoolAddress;
            val isHolder = storage.ownerAddress != storage.launchPoolAddress &&
                storage.ownerAddress != DEAD_ADDRESS;

            if (isFromPool && isHolder) {
                var fp = msg.forwardPayload;
                var hasRef = false;
                if (fp.remainingBitsCount() >= 1) {
                    hasRef = fp.loadBool();
                }
                if (hasRef && fp.remainingRefsCount() >= 1) {
                    val payloadCell = fp.loadRef();
                    val ps = payloadCell.beginParse();
                    if (ps.remainingBitsCount() >= 32 && ps.preloadUint(32) == 0x52470301) {
                        val lp = PoolTransferLoyaltyPayload.fromCell(payloadCell);
                        var loyalty = WalletLoyalty.fromCell(storage.loyalty);

                        val earned = calcEarned(
                            loyalty.loyaltyB,
                            loyalty.loyaltyM,
                            loyalty.a1Debt,
                            loyalty.a2Debt,
                            lp.accA1,
                            lp.accA2,
                        );
                        if (lp.kind == 2) {
                            // Claim payout: principal keeps its loyaltyM; claimed tokens start at eventRelTime
                            loyalty.pendingReward = 0;
                            loyalty.inFlightOp = false;
                        } else {
                            loyalty.pendingReward += earned;
                        }
                        loyalty.loyaltyB += msg.jettonAmount;
                        loyalty.loyaltyM += (msg.jettonAmount as uint128) *
                            (lp.eventRelTime as uint128);
                        loyalty.a1Debt = lp.accA1;
                        loyalty.a2Debt = lp.accA2;
                        storage.loyalty = loyalty.toCell();
                    }
                }
            }

            storage.save();

            if (msg.forwardTonAmount != 0) {
                val notifyMsg = createMessage({
                    bounce: BounceMode.NoBounce,
                    dest: storage.ownerAddress,
                    value: msg.forwardTonAmount,
                    body: TransferNotificationForRecipient {
                        queryId: msg.queryId,
                        jettonAmount: msg.jettonAmount,
                        transferInitiator: msg.transferInitiator,
                        forwardPayload: msg.forwardPayload,
                    },
                });
                notifyMsg.send(SEND_MODE_PAY_FEES_SEPARATELY | SEND_MODE_BOUNCE_ON_ACTION_FAIL);
            }

            if (msg.sendExcessesTo != null) {
                val toLeave = contract.getOriginalBalance() - in.valueCoins +
                    contract.getStorageDuePayment();
                reserveGramsOnBalance(
                    max(toLeave, 10000000),
                    RESERVE_MODE_AT_MOST,
                );
                val excessesMsg = createMessage({
                    bounce: BounceMode.NoBounce,
                    dest: msg.sendExcessesTo,
                    value: 0,
                    body: ReturnExcessesBack { queryId: msg.queryId },
                });
                // SAFETY: Sends only residual balance after the storage reserve is enforced.
                excessesMsg.send(SEND_MODE_CARRY_ALL_BALANCE | SEND_MODE_IGNORE_ERRORS);
            }
        }

        AskToTransfer => {
            msg.forwardPayload.checkIsCorrectTlbEither();
            var storage = lazy RugWalletStorage.load();
            assert (in.senderAddress == storage.ownerAddress) throw Errors.NotOwner;
            assert (
                msg.transferRecipient.getWorkchain() == WORKCHAIN_BASE
            ) throw Errors.WrongWorkchain;
            assert (storage.jettonBalance >= msg.jettonAmount) throw Errors.BalanceError;

            var loyalty = WalletLoyalty.fromCell(storage.loyalty);
            assert (!loyalty.inFlightOp) throw Errors.InFlightOpPending;

            // PoolTokenWallet is governed exclusively by LaunchPool contract logic
            if (storage.isGraduated || storage.ownerAddress == storage.launchPoolAddress) {
                executeOutgoingTransfer(mutate storage, in.valueCoins, in.originalForwardFee, msg);
                return;
            }

            // Pre-graduation: only selling directly to LaunchPool is permitted without minter check
            if (msg.transferRecipient == storage.launchPoolAddress) {
                assert (msg.jettonAmount >= MIN_SELL_TOKENS) throw Errors.AmountTooSmall;
                assert (in.valueCoins >= SELL_EXECUTION_GAS) throw Errors.NotEnoughGas;

                var minTonOut: coins = 0;
                var deadline: uint64 = 0xFFFFFFFFFFFFFFFF;
                var fp = msg.forwardPayload;
                if (fp.remainingBitsCount() >= 1) {
                    val isRef = fp.loadBool();
                    val sellSlice = isRef ? fp.loadRef().beginParse() : fp;
                    if (sellSlice.remainingBitsCount() >= 68) {
                        val parsed = SellUserForwardPayload.fromSlice(sellSlice);
                        minTonOut = parsed.minTonOut;
                        deadline = parsed.deadline;
                    }
                }

                // Lock inFlightOp while preserving loyalty scalars until SyncLoyalty or Revert
                loyalty.inFlightOp = true;
                storage.loyalty = loyalty.toCell();
                storage.jettonBalance -= msg.jettonAmount;
                storage.save();

                val snap: LoyaltySnapshot = {
                    b: loyalty.loyaltyB,
                    m: loyalty.loyaltyM,
                    a1Debt: loyalty.a1Debt,
                    a2Debt: loyalty.a2Debt,
                    pending: loyalty.pendingReward,
                };
                val sellPayload: SellForwardPayload = {
                    minTonOut,
                    deadline,
                    seller: storage.ownerAddress,
                    sellTxTime: blockchain.now(),
                    loyalty: snap.toCell(),
                };
                val wrappedPayload = beginCell()
                    .storeBool(true)
                    .storeRef(sellPayload.toCell())
                    .endCell()
                    .beginParse();

                val destPoolWallet = calcDeployedRugJettonWallet(
                    storage.launchPoolAddress,
                    storage.minterAddress,
                    storage.launchPoolAddress,
                    contract.getCode(),
                );
                val sellMsg = createMessage({
                    bounce: BounceMode.Only256BitsOfBody,
                    dest: destPoolWallet,
                    value: 0,
                    body: InternalTransferStep {
                        queryId: msg.queryId,
                        jettonAmount: msg.jettonAmount,
                        transferInitiator: storage.ownerAddress,
                        sendExcessesTo: msg.sendExcessesTo,
                        forwardTonAmount: msg.forwardTonAmount > 0
                            ? msg.forwardTonAmount
                            : 150000000,
                        forwardPayload: wrappedPayload,
                    },
                });
                sellMsg.send(
                    SEND_MODE_CARRY_ALL_REMAINING_MESSAGE_VALUE | SEND_MODE_BOUNCE_ON_ACTION_FAIL,
                );
                return;
            }

            // Holder attempting non-pool transfer while local isGraduated == false:
            // Query Minter to verify whether graduation occurred (bounces cleanly if not graduated).
            assert (
                in.valueCoins >= WALLET_TRANSFER_GAS + msg.forwardTonAmount
            ) throw Errors.NotEnoughGas;
            loyalty.inFlightOp = true;
            storage.loyalty = loyalty.toCell();
            storage.save();

            val checkMsg = createMessage({
                bounce: BounceMode.Only256BitsOfBody,
                dest: storage.minterAddress,
                value: 0,
                body: VerifyGraduatedTransfer {
                    queryId: msg.queryId,
                    walletOwner: storage.ownerAddress,
                    transferRequest: msg.toCell(),
                },
            });
            checkMsg.send(
                SEND_MODE_CARRY_ALL_REMAINING_MESSAGE_VALUE | SEND_MODE_BOUNCE_ON_ACTION_FAIL,
            );
        }

        GraduatedTransferConfirmed => {
            var storage = lazy RugWalletStorage.load();
            assert (in.senderAddress == storage.minterAddress) throw Errors.NotAuthorized;
            storage.isGraduated = true;
            var loyalty = WalletLoyalty.fromCell(storage.loyalty);
            loyalty.inFlightOp = false;
            storage.loyalty = loyalty.toCell();

            if (msg.executeTransfer != null) {
                val req = AskToTransfer.fromCell(msg.executeTransfer);
                executeOutgoingTransfer(mutate storage, in.valueCoins, in.originalForwardFee, req);
                return;
            }
            storage.save();
        }

        WalletUnlockSync => {
            val storage = lazy RugWalletStorage.load();
            assert (in.senderAddress == storage.ownerAddress) throw Errors.NotOwner;
            val syncReq = createMessage({
                bounce: BounceMode.Only256BitsOfBody,
                dest: storage.minterAddress,
                value: 0,
                body: RequestWalletSync {
                    queryId: msg.queryId,
                    walletOwner: storage.ownerAddress,
                },
            });
            syncReq.send(
                SEND_MODE_CARRY_ALL_REMAINING_MESSAGE_VALUE | SEND_MODE_BOUNCE_ON_ACTION_FAIL,
            );
        }

        SyncLoyaltyFromPool => {
            var storage = lazy RugWalletStorage.load();
            assert (in.senderAddress == storage.launchPoolAddress) throw Errors.NotAuthorized;
            var loyalty = WalletLoyalty.fromCell(storage.loyalty);
            loyalty.inFlightOp = false;
            loyalty.a1Debt = msg.accA1;
            loyalty.a2Debt = msg.accA2;
            storage.loyalty = loyalty.toCell();
            storage.save();
        }

        SyncLoyaltyDetailed => {
            var storage = lazy RugWalletStorage.load();
            assert (in.senderAddress == storage.launchPoolAddress) throw Errors.NotAuthorized;
            var loyalty = WalletLoyalty.fromCell(storage.loyalty);
            loyalty.loyaltyB = msg.newB;
            loyalty.loyaltyM = msg.newM;
            loyalty.a1Debt = msg.accA1;
            loyalty.a2Debt = msg.accA2;
            loyalty.pendingReward = 0;
            loyalty.inFlightOp = false;
            storage.loyalty = loyalty.toCell();
            storage.save();
        }

        RevertSellFromPool => {
            var storage = lazy RugWalletStorage.load();
            assert (in.senderAddress == storage.launchPoolAddress) throw Errors.NotAuthorized;
            storage.jettonBalance += msg.restoreAmount;
            val snap = LoyaltySnapshot.fromCell(msg.loyalty);
            var loyalty = WalletLoyalty.fromCell(storage.loyalty);
            loyalty.loyaltyB = snap.b;
            loyalty.loyaltyM = snap.m;
            loyalty.a1Debt = snap.a1Debt;
            loyalty.a2Debt = snap.a2Debt;
            loyalty.pendingReward = snap.pending;
            loyalty.inFlightOp = false;
            storage.loyalty = loyalty.toCell();
            storage.save();
        }

        WalletClaimRewards => {
            var storage = lazy RugWalletStorage.load();
            assert (in.senderAddress == storage.ownerAddress) throw Errors.NotOwner;
            assert (in.valueCoins >= CLAIM_EXECUTION_GAS) throw Errors.NotEnoughGas;
            var loyalty = WalletLoyalty.fromCell(storage.loyalty);
            assert (!loyalty.inFlightOp) throw Errors.InFlightOpPending;

            loyalty.inFlightOp = true;
            storage.loyalty = loyalty.toCell();
            storage.save();

            val snap: LoyaltySnapshot = {
                b: loyalty.loyaltyB,
                m: loyalty.loyaltyM,
                a1Debt: loyalty.a1Debt,
                a2Debt: loyalty.a2Debt,
                pending: loyalty.pendingReward,
            };
            val claimMsg = createMessage({
                bounce: BounceMode.Only256BitsOfBody,
                dest: storage.launchPoolAddress,
                value: 0,
                body: PoolClaimRewards {
                    queryId: msg.queryId,
                    holder: storage.ownerAddress,
                    loyalty: snap.toCell(),
                },
            });
            claimMsg.send(
                SEND_MODE_CARRY_ALL_REMAINING_MESSAGE_VALUE | SEND_MODE_BOUNCE_ON_ACTION_FAIL,
            );
        }

        AskToBurn => {
            var storage = lazy RugWalletStorage.load();
            assert (in.senderAddress == storage.ownerAddress) throw Errors.NotOwner;
            assert (storage.isGraduated) throw Errors.BurnDisabledPreGraduation;
            assert (storage.jettonBalance >= msg.jettonAmount) throw Errors.BalanceError;

            storage.jettonBalance -= msg.jettonAmount;
            storage.save();

            val burnNotice = createMessage({
                bounce: BounceMode.Only256BitsOfBody,
                dest: storage.minterAddress,
                value: 0,
                body: BurnNotificationForMinter {
                    queryId: msg.queryId,
                    jettonAmount: msg.jettonAmount,
                    burnInitiator: storage.ownerAddress,
                    sendExcessesTo: msg.sendExcessesTo,
                },
            });
            burnNotice.send(
                SEND_MODE_CARRY_ALL_REMAINING_MESSAGE_VALUE | SEND_MODE_BOUNCE_ON_ACTION_FAIL,
            );
        }

        EscrowAskToBurn => {
            var storage = lazy RugWalletStorage.load();
            assert (in.senderAddress == storage.ownerAddress) throw Errors.NotOwner;
            assert (storage.jettonBalance >= msg.jettonAmount) throw Errors.BalanceError;

            storage.jettonBalance -= msg.jettonAmount;
            storage.save();

            val burnNotice = createMessage({
                bounce: BounceMode.Only256BitsOfBody,
                dest: storage.minterAddress,
                value: 0,
                body: BurnNotificationForMinter {
                    queryId: msg.queryId,
                    jettonAmount: msg.jettonAmount,
                    burnInitiator: storage.ownerAddress,
                    sendExcessesTo: msg.sendExcessesTo,
                },
            });
            burnNotice.send(
                SEND_MODE_CARRY_ALL_REMAINING_MESSAGE_VALUE | SEND_MODE_BOUNCE_ON_ACTION_FAIL,
            );
        }

        EscrowBurnConfirmed => {}
        TopUpGrams => {}

        else => throw 0xFFFF,
    }
}

struct RugWalletDataReply {
    jettonBalance: coins
    ownerAddress: address
    minterAddress: address
    jettonWalletCode: cell
}

struct RugLoyaltyReply {
    loyaltyB: coins
    loyaltyM: uint128
    a1Debt: uint256
    a2Debt: uint256
    pendingReward: coins
    isGraduated: bool
    inFlightOp: bool
}

get fun get_wallet_data(): RugWalletDataReply {
    val storage = lazy RugWalletStorage.load();
    return {
        jettonBalance: storage.jettonBalance,
        ownerAddress: storage.ownerAddress,
        minterAddress: storage.minterAddress,
        jettonWalletCode: contract.getCode(),
    };
}

get fun get_loyalty_data(): RugLoyaltyReply {
    val storage = lazy RugWalletStorage.load();
    val loyalty = WalletLoyalty.fromCell(storage.loyalty);
    return {
        loyaltyB: loyalty.loyaltyB,
        loyaltyM: loyalty.loyaltyM,
        a1Debt: loyalty.a1Debt,
        a2Debt: loyalty.a2Debt,
        pendingReward: loyalty.pendingReward,
        isGraduated: storage.isGraduated,
        inFlightOp: loyalty.inFlightOp,
    };
}
