tolk 1.5

import "constants"
import "messages"

struct DeDustNativeVaultStorage {
    factoryAddress: address
}

struct DeDustJettonVaultStorage {
    factoryAddress: address
    asset: DeDustAsset
}

struct DeDustPoolReserves {
    reserve0: coins
    reserve1: coins
    totalSupply: coins
    depositCode: cell?
}

struct DeDustPoolStorage {
    factoryAddress: address
    poolType: uint1
    asset0: DeDustAsset
    asset1: DeDustAsset
    reserves: Cell<DeDustPoolReserves>
}

struct DeDustLpWalletStorage {
    jettonBalance: coins
    ownerAddress: address
    poolAddress: address
}

struct DeDustDepositConfig {
    poolParams: DeDustPoolParams
    target0: coins
    target1: coins
    minLpAmount: coins
}

struct DeDustDepositStorage {
    factoryAddress: address
    ownerAddress: address
    balance0: coins
    balance1: coins
    config: Cell<DeDustDepositConfig>?
    fulfillPayload: cell?
    rejectPayload: cell?
}

fun calcDeployedDeDustNativeVault(
    factoryAddress: address,
    vaultCode: cell,
): AutoDeployAddress {
    val initData: DeDustNativeVaultStorage = { factoryAddress };
    return {
        workchain: WORKCHAIN_BASE,
        stateInit: { code: vaultCode, data: initData.toCell() },
    };
}

fun calcDeployedDeDustJettonVault(
    factoryAddress: address,
    asset: DeDustAsset,
    vaultCode: cell,
): AutoDeployAddress {
    val initData: DeDustJettonVaultStorage = { factoryAddress, asset };
    return {
        workchain: WORKCHAIN_BASE,
        stateInit: { code: vaultCode, data: initData.toCell() },
    };
}

fun emptyDeDustPoolReservesCell(): Cell<DeDustPoolReserves> {
    val initRes: DeDustPoolReserves = {
        reserve0: 0,
        reserve1: 0,
        totalSupply: 0,
        depositCode: null,
    };
    return initRes.toCell();
}

fun calcDeployedDeDustPool(
    factoryAddress: address,
    poolType: uint1,
    asset0: DeDustAsset,
    asset1: DeDustAsset,
    poolCode: cell,
): AutoDeployAddress {
    val initData: DeDustPoolStorage = {
        factoryAddress,
        poolType,
        asset0,
        asset1,
        reserves: emptyDeDustPoolReservesCell(),
    };
    return {
        workchain: WORKCHAIN_BASE,
        stateInit: { code: poolCode, data: initData.toCell() },
    };
}

fun calcDeployedDeDustLpWallet(
    ownerAddress: address,
    poolAddress: address,
    lpWalletCode: cell,
): AutoDeployAddress {
    val initData: DeDustLpWalletStorage = {
        jettonBalance: 0,
        ownerAddress,
        poolAddress,
    };
    return {
        workchain: WORKCHAIN_BASE,
        stateInit: { code: lpWalletCode, data: initData.toCell() },
    };
}

fun calcDeployedDeDustDeposit(
    factoryAddress: address,
    ownerAddress: address,
    poolParams: DeDustPoolParams,
    depositCode: cell,
): AutoDeployAddress {
    val initConfig: DeDustDepositConfig = {
        poolParams,
        target0: 0,
        target1: 0,
        minLpAmount: 0,
    };
    val initData: DeDustDepositStorage = {
        factoryAddress,
        ownerAddress,
        balance0: 0,
        balance1: 0,
        config: initConfig.toCell(),
        fulfillPayload: null,
        rejectPayload: null,
    };
    return {
        workchain: WORKCHAIN_BASE,
        stateInit: { code: depositCode, data: initData.toCell() },
    };
}
