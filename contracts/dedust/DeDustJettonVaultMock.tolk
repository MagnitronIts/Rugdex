tolk 1.5

import "@gen/DeDustLiquidityDepositMock.code"
import "@gen/DeDustPoolMock.code"
import "../common/constants"
import "../common/dedust_utils"
import "../common/errors"
import "../common/messages"

contract DeDustJettonVaultMock {
    author: "RugDEX"
    version: "1.0.0"
    description: "Mock DeDust v2 Jetton Vault"
    storage: DeDustJettonVaultStorage
    incomingMessages: AllowedJettonVaultMessage
}

type AllowedJettonVaultMessage =
    | TransferNotificationForRecipient
    | TopUpGrams

fun DeDustJettonVaultStorage.load(): DeDustJettonVaultStorage {
    return DeDustJettonVaultStorage.fromCell(contract.getData());
}

fun onInternalMessage(in: InMessage) {
    val msg = lazy AllowedJettonVaultMessage.fromSlice(in.body);

    match (msg) {
        TransferNotificationForRecipient => {
            val storage = lazy DeDustJettonVaultStorage.load();
            var fp = msg.forwardPayload;
            var hasRef = false;
            if (fp.remainingBitsCount() >= 1) {
                hasRef = fp.loadBool();
            }
            assert (hasRef && fp.remainingRefsCount() > 0) throw Errors.InvalidMessage;

            val depCell = fp.loadRef();
            val dep = DeDustJettonDepositLiquidity.fromCell(depCell);

            val poolAddr = calcDeployedDeDustPool(
                storage.factoryAddress,
                dep.poolParams.poolType,
                dep.poolParams.asset0,
                dep.poolParams.asset1,
                deDustPoolMockCompiledCode(),
            ).calculateAddress();

            val depositDeploy = calcDeployedDeDustDeposit(
                storage.factoryAddress,
                msg.transferInitiator!,
                dep.poolParams,
                deDustLiquidityDepositMockCompiledCode(),
            );

            createMessage({
                bounce: BounceMode.NoBounce,
                dest: depositDeploy,
                value: 0,
                body: DepositVaultLiquidity {
                    queryId: msg.queryId,
                    poolAddress: poolAddr,
                    isNative: false,
                    amount: msg.jettonAmount,
                    target0: dep.asset0TargetBalance,
                    target1: dep.asset1TargetBalance,
                    minLpAmount: dep.minLpAmount,
                    fulfillPayload: dep.fulfillPayload,
                    rejectPayload: dep.rejectPayload,
                },
            }).send(SEND_MODE_CARRY_ALL_REMAINING_MESSAGE_VALUE);
        }

        TopUpGrams => {}

        else => throw 0xFFFF,
    }
}
