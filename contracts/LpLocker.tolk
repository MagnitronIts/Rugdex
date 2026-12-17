tolk 1.5

import "common/errors"
import "common/messages"
import "common/utils"

contract LpLocker {
    author: "RugDEX"
    version: "1.0.0"
    description: "Permanent non-withdrawable DeDust LP token locker (no withdrawal path exists)"
    storage: LpLockerStorage
    incomingMessages: AllowedLockerMessage
}

type AllowedLockerMessage =
    | RecordLpLock
    | TransferNotificationForRecipient
    | TopUpGrams

fun LpLockerStorage.load(): LpLockerStorage {
    return LpLockerStorage.fromCell(contract.getData());
}

fun LpLockerStorage.save(self) {
    contract.setData(self.toCell());
}

fun onInternalMessage(in: InMessage) {
    val msg = lazy AllowedLockerMessage.fromSlice(in.body);

    match (msg) {
        RecordLpLock => {
            var storage = lazy LpLockerStorage.load();
            assert (in.senderAddress == storage.launchPoolAddress) throw Errors.NotAuthorized;
            assert (storage.lockedLpAmount == 0) throw Errors.AlreadyInitialized;

            storage.dedustPoolAddress = msg.dedustPool;
            storage.lockedLpAmount = msg.lpAmount;
            storage.lockedAt = blockchain.now();
            storage.save();
        }

        TransferNotificationForRecipient => {
            // Accepts LP jetton arrival notifications permanently; no withdrawal opcode exists
        }

        TopUpGrams => {}

        else => throw Errors.PermanentLockViolation,
    }
}

get fun get_lock_info(): (address, address?, coins, uint64) {
    val storage = lazy LpLockerStorage.load();
    return (
        storage.launchPoolAddress,
        storage.dedustPoolAddress,
        storage.lockedLpAmount,
        storage.lockedAt,
    );
}
