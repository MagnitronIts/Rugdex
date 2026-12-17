tolk 1.5

import "@gen/DeDustLiquidityDepositMock.code"
import "@gen/DeDustPoolMock.code"
import "../common/constants"
import "../common/dedust_utils"
import "../common/errors"
import "../common/messages"

contract DeDustNativeVaultMock {
    author: "RugDEX"
    version: "1.0.0"
    description: "Mock DeDust v2 Native TON Vault"
    storage: DeDustNativeVaultStorage
    incomingMessages: AllowedNativeVaultMessage
}

type AllowedNativeVaultMessage =
    | DeDustNativeDepositLiquidity
    | TopUpGrams

fun DeDustNativeVaultStorage.load(): DeDustNativeVaultStorage {
    return DeDustNativeVaultStorage.fromCell(contract.getData());
}

fun onInternalMessage(in: InMessage) {
    val msg = lazy AllowedNativeVaultMessage.fromSlice(in.body);

    match (msg) {
        DeDustNativeDepositLiquidity => {
            val storage = lazy DeDustNativeVaultStorage.load();
            assert (msg.amount > 0) throw Errors.InvalidAmount;
            assert (in.valueCoins >= msg.amount + 100000000) throw Errors.NotEnoughGas;

            val poolAddr = calcDeployedDeDustPool(
                storage.factoryAddress,
                msg.poolParams.poolType,
                msg.poolParams.asset0,
                msg.poolParams.asset1,
                deDustPoolMockCompiledCode(),
            ).calculateAddress();

            val depositDeploy = calcDeployedDeDustDeposit(
                storage.factoryAddress,
                in.senderAddress,
                msg.poolParams,
                deDustLiquidityDepositMockCompiledCode(),
            );

            createMessage({
                bounce: BounceMode.NoBounce,
                dest: depositDeploy,
                value: in.valueCoins - 30000000,
                body: DepositVaultLiquidity {
                    queryId: msg.queryId,
                    poolAddress: poolAddr,
                    isNative: true,
                    amount: msg.amount,
                    target0: msg.asset0TargetBalance,
                    target1: msg.asset1TargetBalance,
                    minLpAmount: msg.minLpAmount,
                    fulfillPayload: msg.fulfillPayload,
                    rejectPayload: msg.rejectPayload,
                },
            }).send(SEND_MODE_PAY_FEES_SEPARATELY);
        }

        TopUpGrams => {}

        else => throw 0xFFFF,
    }
}
