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
            assert (storage.escrowTokenWallet == null) throw Errors.AlreadyInitialized;
            storage.escrowTokenWallet = msg.escrowTokenWallet;
            storage.save();
        }

        BurnEscrowTokens => {
            var storage = lazy UnpairedEscrowStorage.load();
            assert (in.senderAddress == storage.launchPoolAddress) throw Errors.NotAuthorized;
            assert (storage.escrowTokenWallet != null) throw Errors.NotInitialized;
            assert (!storage.burned) throw Errors.AlreadyInitialized;
            assert (msg.amount > 0) throw Errors.InvalidAmount;

            storage.burned = true;
            storage.save();

            val emptyFp = beginCell().storeBool(false).endCell().beginParse();
            val transferMsg = createMessage({
                bounce: BounceMode.Only256BitsOfBody,
                dest: storage.escrowTokenWallet!,
                value: 0,
                body: AskToTransfer {
                    queryId: msg.queryId,
                    jettonAmount: msg.amount,
                    transferRecipient: DEAD_ADDRESS,
                    sendExcessesTo: storage.launchPoolAddress,
                    customPayload: null,
                    forwardTonAmount: 0,
                    forwardPayload: emptyFp,
                },
            });
            transferMsg.send(
                SEND_MODE_CARRY_ALL_REMAINING_MESSAGE_VALUE | SEND_MODE_BOUNCE_ON_ACTION_FAIL,
            );
        }

        TransferNotificationForRecipient => {
            // Accept incoming notifications quietly if any
        }

        TopUpGrams => {}

        else => throw 0xFFFF,
    }
}

fun onBouncedMessage(in: InMessageBounced) {
    in.bouncedBody.skipBouncedPrefix();
    val bounced = lazy AskToTransfer.fromSlice(in.bouncedBody);
    var storage = lazy UnpairedEscrowStorage.load();
    if (bounced.jettonAmount > 0) {
        storage.burned = false;
        storage.save();
    }
}

get fun get_escrow_state(): (address, address?, bool) {
    val storage = lazy UnpairedEscrowStorage.load();
    return (storage.launchPoolAddress, storage.escrowTokenWallet, storage.burned);
}
