tolk 1.5

import "@gen/DeDustLiquidityDepositMock.code"
import "@gen/DeDustPoolMock.code"
import "@gen/RugJettonWallet.code"
import "@contracts/common/dedust_utils"
import "@contracts/common/errors"
import "@contracts/common/messages"
import "@contracts/common/utils"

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
            assert (msg.transferInitiator != null) throw Errors.InvalidMessage;

            var fp = msg.forwardPayload;
            var hasRef = false;
            if (fp.remainingBitsCount() >= 1) {
                hasRef = fp.loadBool();
            }
            assert (hasRef && fp.remainingRefsCount() > 0) throw Errors.InvalidMessage;

            val depCell = fp.loadRef();
            val dep = DeDustJettonDepositLiquidity.fromCell(depCell);
            assert (msg.transferInitiator != null) throw Errors.InvalidMessage;
            match (dep.poolParams.asset1) {
                DeDustAssetJetton => {
                    match (storage.asset) {
                        DeDustAssetJetton => {
                            assert (
                                dep.poolParams.asset1.workchainId == storage.asset.workchainId &&
                                dep.poolParams.asset1.accountHash == storage.asset.accountHash
                            ) throw Errors.InvalidDeDustSender;
                        }
                        DeDustAssetNative => throw Errors.InvalidDeDustSender,
                    }
                }
                DeDustAssetNative => throw Errors.InvalidDeDustSender,
            }

            val poolAddr = calcDeployedDeDustPool(
                storage.factoryAddress,
                dep.poolParams.poolType,
                dep.poolParams.asset0,
                dep.poolParams.asset1,
                deDustPoolMockCompiledCode(),
            ).calculateAddress();

            val depositDeploy = calcDeployedDeDustDeposit(
                storage.factoryAddress,
                msg.transferInitiator,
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
