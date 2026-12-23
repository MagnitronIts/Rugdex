tolk 1.5

import "common/constants"
import "common/errors"
import "common/messages"
import "common/utils"

contract UnpairedEscrow {
    author: "RugDEX"
    version: "1.0.0"
    description: "Non-withdrawable escrow holding unpaired supply until dead-address burn at graduation"
    storage: UnpairedEscrowStorage
    incomingMessages: AllowedEscrowMessage
}

type AllowedEscrowMessage =
    | InitEscrowWallet
    | BurnEscrowTokens
    | ReturnExcessesBack
    | EscrowBurnConfirmed
    | TransferNotificationForRecipient
    | TopUpGrams

fun UnpairedEscrowStorage.load(): UnpairedEscrowStorage {
    return UnpairedEscrowStorage.fromCell(contract.getData());
}

fun UnpairedEscrowStorage.save(self) {
    contract.setData(self.toCell());
}

fun onInternalMessage(in: InMessage) {
    val msg = lazy AllowedEscrowMessage.fromSlice(in.body);

    match (msg) {
        InitEscrowWallet => {
            var storage = lazy UnpairedEscrowStorage.load();
            assert (in.senderAddress == storage.factoryAddress) throw Errors.NotAuthorized;
            assert (!storage.initialized) throw Errors.AlreadyInitialized;
            storage.escrowTokenWallet = msg.escrowTokenWallet;
            storage.minterAddress = msg.minterAddress.toCell();
            storage.initialized = true;
            storage.save();
        }

        BurnEscrowTokens => {
            var storage = lazy UnpairedEscrowStorage.load();
            assert (in.senderAddress == storage.launchPoolAddress) throw Errors.NotAuthorized;
            assert (storage.initialized) throw Errors.NotInitialized;
            assert (!storage.burned) throw Errors.AlreadyInitialized;
            assert (msg.amount > 0) throw Errors.InvalidAmount;
            val burnMessage = createMessage({
                bounce: BounceMode.Only256BitsOfBody,
                dest: storage.escrowTokenWallet,
                value: 50000000,
                body: EscrowAskToBurn {
                    queryId: msg.queryId,
                    jettonAmount: msg.amount,
                    sendExcessesTo: contract.getAddress(),
                },
            });
            burnMessage.send(SEND_MODE_PAY_FEES_SEPARATELY | SEND_MODE_BOUNCE_ON_ACTION_FAIL);
        }

        ReturnExcessesBack => {
            var storage = lazy UnpairedEscrowStorage.load();
            assert (storage.minterAddress != null) throw Errors.NotInitialized;
            assert (
                in.senderAddress == address.fromCell(storage.minterAddress)
            ) throw Errors.NotAuthorized;
            storage.burned = true;
            storage.save();

            val confirmedMessage = createMessage({
                bounce: BounceMode.NoBounce,
                dest: storage.launchPoolAddress,
                value: 0,
                body: EscrowBurnConfirmed { queryId: msg.queryId },
            });
            confirmedMessage.send(SEND_MODE_CARRY_ALL_REMAINING_MESSAGE_VALUE);
        }

        EscrowBurnConfirmed => {
            var storage = lazy UnpairedEscrowStorage.load();
            assert (storage.minterAddress != null) throw Errors.NotInitialized;
            assert (
                in.senderAddress == address.fromCell(storage.minterAddress)
            ) throw Errors.NotAuthorized;
            storage.burned = true;
            storage.save();

            val confirmedMessage = createMessage({
                bounce: BounceMode.NoBounce,
                dest: storage.launchPoolAddress,
                value: 0,
                body: EscrowBurnConfirmed { queryId: msg.queryId },
            });
            confirmedMessage.send(SEND_MODE_CARRY_ALL_REMAINING_MESSAGE_VALUE);
        }

        TransferNotificationForRecipient => {
            // Accept incoming notifications quietly if any
        }

        TopUpGrams => {}

        else => throw 0xFFFF,
    }
}

fun onBouncedMessage(in: InMessageBounced) {}

get fun get_escrow_state(): (address, address, bool) {
    val storage = lazy UnpairedEscrowStorage.load();
    return (storage.launchPoolAddress, storage.escrowTokenWallet, storage.burned);
}
