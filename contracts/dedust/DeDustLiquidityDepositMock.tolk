tolk 1.5

import "../common/constants"
import "../common/dedust_utils"
import "../common/errors"
import "../common/messages"

contract DeDustLiquidityDepositMock {
    author: "RugDEX"
    version: "1.0.0"
    description: "Mock DeDust v2 two-sided LiquidityDeposit accumulator"
    storage: DeDustDepositStorage
    incomingMessages: AllowedDepositMessage
}

type AllowedDepositMessage =
    | DepositVaultLiquidity
    | DeDustCancelDeposit
    | TopUpGrams

fun DeDustDepositStorage.load(): DeDustDepositStorage {
    return DeDustDepositStorage.fromCell(contract.getData());
}

fun DeDustDepositStorage.save(self) {
    contract.setData(self.toCell());
}

fun onInternalMessage(in: InMessage) {
    val msg = lazy AllowedDepositMessage.fromSlice(in.body);

    match (msg) {
        DepositVaultLiquidity => {
            var storage = lazy DeDustDepositStorage.load();
            if (msg.isNative) {
                storage.balance0 += msg.amount;
            } else {
                storage.balance1 += msg.amount;
            }

            val oldCfg: DeDustDepositConfig = storage.config != null
                ? DeDustDepositConfig.fromCell(storage.config!)
                : DeDustDepositConfig {
                    poolParams: {
                        poolType: 0,
                        asset0: DeDustAssetNative {},
                        asset1: DeDustAssetNative {},
                    },
                    target0: 0,
                    target1: 0,
                    minLpAmount: 0,
                };
            val newCfg: DeDustDepositConfig = {
                poolParams: oldCfg.poolParams,
                target0: msg.target0,
                target1: msg.target1,
                minLpAmount: msg.minLpAmount,
            };
            storage.config = newCfg.toCell();
            if (msg.fulfillPayload != null) {
                storage.fulfillPayload = msg.fulfillPayload;
            }
            if (msg.rejectPayload != null) {
                storage.rejectPayload = msg.rejectPayload;
            }

            if (storage.balance0 > 0 && storage.balance1 > 0) {
                val dep0 = storage.balance0;
                val dep1 = storage.balance1;
                storage.balance0 = 0;
                storage.balance1 = 0;
                storage.save();

                createMessage({
                    bounce: BounceMode.NoBounce,
                    dest: msg.poolAddress,
                    value: dep0 + 250000000,
                    body: DeDustPoolDeposit {
                        queryId: msg.queryId,
                        owner: storage.ownerAddress,
                        amount0: dep0,
                        amount1: dep1,
                        minLpAmount: newCfg.minLpAmount,
                        fulfillPayload: storage.fulfillPayload,
                        rejectPayload: storage.rejectPayload,
                    },
                }).send(SEND_MODE_PAY_FEES_SEPARATELY);
                return;
            }

            storage.save();
        }

        DeDustCancelDeposit => {
            var storage = lazy DeDustDepositStorage.load();
            assert (in.senderAddress == storage.ownerAddress) throw Errors.NotOwner;
            val refund0 = storage.balance0;
            storage.balance0 = 0;
            storage.balance1 = 0;
            storage.save();

            if (refund0 > 0) {
                createMessage({
                    bounce: BounceMode.NoBounce,
                    dest: storage.ownerAddress,
                    value: refund0,
                    body: DeDustDepositRejectedPayload {
                        queryId: msg.queryId,
                        isTonSide: true,
                    },
                }).send(SEND_MODE_PAY_FEES_SEPARATELY);
            }
        }

        TopUpGrams => {}

        else => throw 0xFFFF,
    }
}

get fun get_balances(): (coins, coins) {
    val storage = lazy DeDustDepositStorage.load();
    return (storage.balance0, storage.balance1);
}
