tolk 1.5

import "@gen/DeDustJettonVaultMock.code"
import "@gen/DeDustLiquidityDepositMock.code"
import "@gen/DeDustLpWalletMock.code"
import "@gen/DeDustNativeVaultMock.code"
import "@gen/DeDustPoolMock.code"
import "../common/constants"
import "../common/dedust_utils"
import "../common/errors"
import "../common/messages"
import "../common/utils"

contract DeDustFactoryMock {
    author: "RugDEX"
    version: "1.0.0"
    description: "Mock DeDust v2 Factory deploying Native/Jetton Vaults and Volatile Pools"
    storage: DeDustFactoryStorage
    incomingMessages: AllowedDeDustFactoryMessage
}

struct DeDustFactoryStorage {
    adminAddress: address
}

type AllowedDeDustFactoryMessage =
    | DeDustCreateVault
    | DeDustCreateVolatilePool
    | TopUpGrams

fun onInternalMessage(in: InMessage) {
    val msg = lazy AllowedDeDustFactoryMessage.fromSlice(in.body);

    match (msg) {
        DeDustCreateVault => {
            match (msg.asset) {
                DeDustAssetNative => {
                    val vaultDeploy = calcDeployedDeDustNativeVault(
                        contract.getAddress(),
                        deDustNativeVaultMockCompiledCode(),
                    );
                    createMessage({
                        bounce: BounceMode.NoBounce,
                        dest: vaultDeploy,
                        value: 0,
                        body: TopUpGrams {},
                    }).send(SEND_MODE_CARRY_ALL_REMAINING_MESSAGE_VALUE);
                }
                DeDustAssetJetton => {
                    val vaultDeploy = calcDeployedDeDustJettonVault(
                        contract.getAddress(),
                        msg.asset,
                        deDustJettonVaultMockCompiledCode(),
                    );
                    createMessage({
                        bounce: BounceMode.NoBounce,
                        dest: vaultDeploy,
                        value: 0,
                        body: TopUpGrams {},
                    }).send(SEND_MODE_CARRY_ALL_REMAINING_MESSAGE_VALUE);
                }
            }
        }

        DeDustCreateVolatilePool => {
            val poolDeploy = calcDeployedDeDustPool(
                contract.getAddress(),
                0,
                msg.asset0,
                msg.asset1,
                deDustPoolMockCompiledCode(),
            );
            createMessage({
                bounce: BounceMode.NoBounce,
                dest: poolDeploy,
                value: 0,
                body: InitDeDustPool {
                    queryId: msg.queryId,
                    depositCode: deDustLiquidityDepositMockCompiledCode(),
                },
            }).send(SEND_MODE_CARRY_ALL_REMAINING_MESSAGE_VALUE);
        }

        TopUpGrams => {}

        else => throw 0xFFFF,
    }
}

get fun get_native_vault_address(): address {
    return calcDeployedDeDustNativeVault(
        contract.getAddress(),
        deDustNativeVaultMockCompiledCode(),
    ).calculateAddress();
}

get fun get_jetton_vault_address(minterAddress: address): address {
    return calcDeployedDeDustJettonVault(
        contract.getAddress(),
        addressToDeDustJettonAsset(minterAddress),
        deDustJettonVaultMockCompiledCode(),
    ).calculateAddress();
}

get fun get_volatile_pool_address(minterAddress: address): address {
    return calcDeployedDeDustPool(
        contract.getAddress(),
        0,
        DeDustAssetNative {},
        addressToDeDustJettonAsset(minterAddress),
        deDustPoolMockCompiledCode(),
    ).calculateAddress();
}
