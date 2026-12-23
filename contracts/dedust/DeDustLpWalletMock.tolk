tolk 1.5

import "@stdlib/gas-payments"
import "@contracts/common/constants"
import "@contracts/common/dedust_utils"
import "@contracts/common/errors"
import "@contracts/common/messages"

contract DeDustLpWalletMock {
    author: "RugDEX"
    version: "1.0.0"
    description: "Mock DeDust v2 LP Jetton Wallet"
    storage: DeDustLpWalletStorage
    incomingMessages: AllowedLpWalletMessage
}

type AllowedLpWalletMessage =
    | AskToTransfer
    | AskToBurn
    | InternalTransferStep
    | TopUpGrams

type LpWalletBounceOp = InternalTransferStep

fun DeDustLpWalletStorage.load(): DeDustLpWalletStorage {
    return DeDustLpWalletStorage.fromCell(contract.getData());
}

fun DeDustLpWalletStorage.save(self) {
    contract.setData(self.toCell());
}

fun onBouncedMessage(in: InMessageBounced) {
    in.bouncedBody.skipBouncedPrefix();
    val bounced = lazy LpWalletBounceOp.fromSlice(in.bouncedBody);
    match (bounced) {
        InternalTransferStep => {
            var storage = lazy DeDustLpWalletStorage.load();
            storage.jettonBalance += bounced.jettonAmount;
            storage.save();
        }
    }
}

fun onInternalMessage(in: InMessage) {
    val msg = lazy AllowedLpWalletMessage.fromSlice(in.body);

    match (msg) {
        InternalTransferStep => {
            var storage = lazy DeDustLpWalletStorage.load();
            if (in.senderAddress != storage.poolAddress) {
                val expectedSender = calcDeployedDeDustLpWallet(
                    msg.transferInitiator!,
                    storage.poolAddress,
                    contract.getCode(),
                ).calculateAddress();
                assert (in.senderAddress == expectedSender) throw Errors.NotValidWallet;
            }

            storage.jettonBalance += msg.jettonAmount;
            storage.save();

            if (msg.forwardTonAmount != 0) {
                createMessage({
                    bounce: BounceMode.NoBounce,
                    dest: storage.ownerAddress,
                    value: msg.forwardTonAmount,
                    body: TransferNotificationForRecipient {
                        queryId: msg.queryId,
                        jettonAmount: msg.jettonAmount,
                        transferInitiator: msg.transferInitiator,
                        forwardPayload: msg.forwardPayload,
                    },
                }).send(SEND_MODE_PAY_FEES_SEPARATELY | SEND_MODE_BOUNCE_ON_ACTION_FAIL);
            }

            if (msg.sendExcessesTo != null) {
                val toLeave = contract.getOriginalBalance() - in.valueCoins +
                    contract.getStorageDuePayment();
                reserveGramsOnBalance(max(toLeave, 10000000), RESERVE_MODE_AT_MOST);
                val excessesMessage = createMessage({
                    bounce: BounceMode.NoBounce,
                    dest: msg.sendExcessesTo,
                    value: 0,
                    body: ReturnExcessesBack { queryId: msg.queryId },
                });
                // SAFETY: Sends only residual balance after storage reserve enforcement.
                excessesMessage.send(SEND_MODE_CARRY_ALL_BALANCE | SEND_MODE_IGNORE_ERRORS);
            }
        }

        AskToTransfer => {
            msg.forwardPayload.checkIsCorrectTlbEither();
            var storage = lazy DeDustLpWalletStorage.load();
            assert (in.senderAddress == storage.ownerAddress) throw Errors.NotOwner;
            assert (
                msg.transferRecipient.getWorkchain() == WORKCHAIN_BASE
            ) throw Errors.WrongWorkchain;
            assert (in.valueCoins >= msg.forwardTonAmount + 50000000) throw Errors.NotEnoughGas;
            assert (storage.jettonBalance >= msg.jettonAmount) throw Errors.BalanceError;

            storage.jettonBalance -= msg.jettonAmount;
            storage.save();

            val destWallet = calcDeployedDeDustLpWallet(
                msg.transferRecipient,
                storage.poolAddress,
                contract.getCode(),
            );
            createMessage({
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
            }).send(SEND_MODE_CARRY_ALL_REMAINING_MESSAGE_VALUE | SEND_MODE_BOUNCE_ON_ACTION_FAIL);
        }

        AskToBurn => {
            var storage = lazy DeDustLpWalletStorage.load();
            assert (in.senderAddress == storage.ownerAddress) throw Errors.NotOwner;
            assert (storage.jettonBalance >= msg.jettonAmount) throw Errors.BalanceError;
            storage.jettonBalance -= msg.jettonAmount;
            storage.save();
        }

        TopUpGrams => {}

        else => throw 0xFFFF,
    }
}

struct LpWalletDataReply {
    jettonBalance: coins
    ownerAddress: address
    minterAddress: address
    jettonWalletCode: cell
}

get fun get_wallet_data(): LpWalletDataReply {
    val storage = lazy DeDustLpWalletStorage.load();
    return {
        jettonBalance: storage.jettonBalance,
        ownerAddress: storage.ownerAddress,
        minterAddress: storage.poolAddress,
        jettonWalletCode: contract.getCode(),
    };
}
