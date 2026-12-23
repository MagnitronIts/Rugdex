tolk 1.5

import "constants"
import "messages"

struct WalletLoyalty {
    loyaltyB: coins
    loyaltyM: uint128
    a1Debt: uint256
    a2Debt: uint256
    pendingReward: coins
    inFlightOp: bool
}

struct RugWalletStorage {
    jettonBalance: coins
    ownerAddress: address
    minterAddress: address
    launchPoolAddress: address
    isGraduated: bool
    loyalty: Cell<WalletLoyalty>
}

fun emptyWalletLoyaltyCell(): Cell<WalletLoyalty> {
    val empty: WalletLoyalty = {
        loyaltyB: 0,
        loyaltyM: 0,
        a1Debt: 0,
        a2Debt: 0,
        pendingReward: 0,
        inFlightOp: false,
    };
    return empty.toCell();
}

fun calcDeployedRugJettonWallet(
    ownerAddress: address,
    minterAddress: address,
    launchPoolAddress: address,
    walletCode: cell,
): AutoDeployAddress {
    val initStorage: RugWalletStorage = {
        jettonBalance: 0,
        ownerAddress,
        minterAddress,
        launchPoolAddress,
        isGraduated: false,
        loyalty: emptyWalletLoyaltyCell(),
    };
    return {
        workchain: WORKCHAIN_BASE,
        stateInit: { code: walletCode, data: initStorage.toCell() },
    };
}

fun calcAddressOfRugJettonWallet(
    ownerAddress: address,
    minterAddress: address,
    launchPoolAddress: address,
    walletCode: cell,
): address {
    return calcDeployedRugJettonWallet(
        ownerAddress,
        minterAddress,
        launchPoolAddress,
        walletCode,
    ).calculateAddress();
}

struct TierParams {
    openMc: coins
    seedMin: coins
    seedMax: coins
    holdSec: uint64
    gradMc: coins
    windowCount: uint8
    open0: coins
    floor0: coins
    open1: coins
    floor1: coins
    open2: coins
    floor2: coins
}

fun getTierParams(tierId: uint8): TierParams? {
    if (tierId == TIER_LITE) {
        return {
            openMc: LITE_OPEN_MC,
            seedMin: LITE_SEED_MIN,
            seedMax: LITE_SEED_MAX,
            holdSec: LITE_HOLD_SEC,
            gradMc: LITE_GRAD_MC,
            windowCount: 3,
            open0: 5000 * ONE_TON,
            floor0: 3000 * ONE_TON,
            open1: 15000 * ONE_TON,
            floor1: 9000 * ONE_TON,
            open2: 20000 * ONE_TON,
            floor2: 15000 * ONE_TON,
        };
    }
    if (tierId == TIER_MAX) {
        return {
            openMc: MAX_OPEN_MC,
            seedMin: MAX_SEED_MIN,
            seedMax: MAX_SEED_MAX,
            holdSec: MAX_HOLD_SEC,
            gradMc: MAX_GRAD_MC,
            windowCount: 3,
            open0: 20000 * ONE_TON,
            floor0: 10000 * ONE_TON,
            open1: 50000 * ONE_TON,
            floor1: 25000 * ONE_TON,
            open2: 120000 * ONE_TON,
            floor2: 50000 * ONE_TON,
        };
    }
    if (tierId == TIER_PRO) {
        return {
            openMc: PRO_OPEN_MC,
            seedMin: PRO_SEED_MIN,
            seedMax: PRO_SEED_MAX,
            holdSec: PRO_HOLD_SEC,
            gradMc: PRO_GRAD_MC,
            windowCount: 3,
            open0: 100000 * ONE_TON,
            floor0: 60000 * ONE_TON,
            open1: 300000 * ONE_TON,
            floor1: 180000 * ONE_TON,
            open2: 700000 * ONE_TON,
            floor2: 420000 * ONE_TON,
        };
    }
    if (tierId == TIER_TEST) {
        return {
            openMc: TEST_OPEN_MC,
            seedMin: TEST_SEED_MIN,
            seedMax: TEST_SEED_MAX,
            holdSec: TEST_HOLD_SEC,
            gradMc: TEST_GRAD_MC,
            windowCount: 3,
            open0: 30 * ONE_TON,
            floor0: 30 * ONE_TON,
            open1: 90 * ONE_TON,
            floor1: 90 * ONE_TON,
            open2: 150 * ONE_TON,
            floor2: 150 * ONE_TON,
        };
    }
    return null;
}

fun TierParams.windowOpen(self, idx: uint8): coins {
    if (idx == 0) {
        return self.open0;
    }
    if (idx == 1) {
        return self.open1;
    }
    if (idx == 2) {
        return self.open2;
    }
    return 0;
}

fun TierParams.windowFloor(self, idx: uint8): coins {
    if (idx == 0) {
        return self.floor0;
    }
    if (idx == 1) {
        return self.floor1;
    }
    if (idx == 2) {
        return self.floor2;
    }
    return 0;
}

fun addressToDeDustJettonAsset(addr: address): DeDustAsset {
    val (wc, hash) = addr.getWorkchainAndHash();
    return DeDustAssetJetton {
        workchainId: wc,
        accountHash: hash,
    };
}

struct RugMinterStorage {
    totalSupply: coins
    mintedInitial: bool
    graduated: bool
    factoryAddress: address
    launchPoolAddress: address
    metadata: cell
}

struct UnpairedEscrowStorage {
    factoryAddress: address
    launchPoolAddress: address
    escrowTokenWallet: address
    minterAddress: Cell<address>?
    initialized: bool
    burned: bool
}

struct LpLockerStorage {
    launchPoolAddress: address
    dedustPoolAddress: address?
    lockedLpAmount: coins
    lockedAt: uint64
    lockerNonce: uint64
}

fun calcDeployedRugJettonMinter(
    factoryAddress: address,
    launchPoolAddress: address,
    metadata: cell,
    minterCode: cell,
): AutoDeployAddress {
    val initStorage: RugMinterStorage = {
        totalSupply: 0,
        mintedInitial: false,
        graduated: false,
        factoryAddress,
        launchPoolAddress,
        metadata,
    };
    return {
        workchain: WORKCHAIN_BASE,
        stateInit: { code: minterCode, data: initStorage.toCell() },
    };
}

fun calcDeployedUnpairedEscrow(
    factoryAddress: address,
    launchPoolAddress: address,
    escrowNonce: uint64,
    escrowCode: cell,
): AutoDeployAddress {
    val initStorage: UnpairedEscrowStorage = {
        factoryAddress,
        launchPoolAddress,
        escrowTokenWallet: DEAD_ADDRESS,
        minterAddress: null,
        initialized: false,
        burned: false,
    };
    return {
        workchain: WORKCHAIN_BASE,
        stateInit: { code: escrowCode, data: initStorage.toCell() },
    };
}

fun calcDeployedLpLocker(
    launchPoolAddress: address,
    lockerNonce: uint64,
    lockerCode: cell,
): AutoDeployAddress {
    val initStorage: LpLockerStorage = {
        launchPoolAddress,
        dedustPoolAddress: null,
        lockedLpAmount: 0,
        lockedAt: 0,
        lockerNonce,
    };
    return {
        workchain: WORKCHAIN_BASE,
        stateInit: { code: lockerCode, data: initStorage.toCell() },
    };
}

fun calcDeployedLaunchPool(
    factoryAddress: address,
    poolNonce: uint64,
    poolCode: cell,
): AutoDeployAddress {
    val initCell = beginCell()
        .storeAddress(factoryAddress)
        .storeUint(poolNonce, 64)
        .storeBool(false) // initialized
        .storeUint(0, 8) // tierId
        .storeUint(PHASE_LOCKED, 8) // phase
        .storeUint(0, 8) // windowIdx
        .storeUint(0, 64) // launchTime
        .storeMaybeRef(null) // market
        .storeMaybeRef(null) // loyalty
        .storeMaybeRef(null) // addrs
        .storeMaybeRef(null) // grad
        .endCell();
    return { workchain: WORKCHAIN_BASE, stateInit: { code: poolCode, data: initCell } };
}
