tolk 1.5

import "@stdlib/gas-payments"
import "@gen/LaunchPool.code"
import "@gen/LpLocker.code"
import "@gen/RugJettonMinter.code"
import "@gen/RugJettonWallet.code"
import "@gen/UnpairedEscrow.code"
import "common/constants"
import "common/dedust_utils"
import "common/errors"
import "common/messages"
import "common/utils"

contract LaunchpadFactory {
    author: "RugDEX"
    version: "1.0.0"
    description: "Factory deploying RugDEX token launches (Minter, LaunchPool, UnpairedEscrow, LpLocker)"
    storage: LaunchpadFactoryStorage
    incomingMessages: AllowedFactoryMessage
}

struct FactoryConfig {
    treasuryAddress: address
    dedustFactory: address
    dedustNativeVault: address
}

struct DeDustCodeConfig {
    jettonVaultCode: cell
    poolCode: cell
    lpWalletCode: cell
}

struct LaunchpadFactoryStorage {
    adminAddress: address
    paused: bool
    launchCount: uint64
    config: Cell<FactoryConfig>
    dedustCodes: Cell<DeDustCodeConfig>
    testProfileEnabled: bool
}

type AllowedFactoryMessage =
    | CreateLaunch
    | SetFactoryPaused
    | UpdateFactoryConfig
    | ReturnExcessesBack
    | TopUpGrams

fun LaunchpadFactoryStorage.load(): LaunchpadFactoryStorage {
    return LaunchpadFactoryStorage.fromCell(contract.getData());
}

fun LaunchpadFactoryStorage.save(self) {
    contract.setData(self.toCell());
}

fun onInternalMessage(in: InMessage) {
    val msg = lazy AllowedFactoryMessage.fromSlice(in.body);

    match (msg) {
        CreateLaunch => {
            var storage = lazy LaunchpadFactoryStorage.load();
            assert (!storage.paused) throw Errors.FactoryPaused;
            if (msg.tierId == TIER_TEST && !storage.testProfileEnabled) {
                throw Errors.InvalidTier;
            }

            val tierOpt = getTierParams(msg.tierId);
            assert (tierOpt != null) throw Errors.InvalidTier;
            val tier = tierOpt;

            assert (
                msg.seedTon >= tier.seedMin && msg.seedTon <= tier.seedMax
            ) throw Errors.InvalidSeedAmount;
            assert (
                in.valueCoins >= msg.seedTon + LAUNCH_DEPLOY_GAS + GRADUATION_GAS_RESERVE
            ) throw Errors.NotEnoughGas;

            val poolNonce = storage.launchCount;
            storage.launchCount += 1;
            storage.save();

            val cfg = FactoryConfig.fromCell(storage.config);
            val codes = DeDustCodeConfig.fromCell(storage.dedustCodes);

            val poolDeploy = calcDeployedLaunchPool(
                contract.getAddress(),
                poolNonce,
                launchPoolCompiledCode(),
            );
            val poolAddr = poolDeploy.calculateAddress();

            val minterDeploy = calcDeployedRugJettonMinter(
                contract.getAddress(),
                poolAddr,
                msg.metadata,
                rugJettonMinterCompiledCode(),
            );
            val minterAddr = minterDeploy.calculateAddress();

            val escrowDeploy = calcDeployedUnpairedEscrow(
                contract.getAddress(),
                poolAddr,
                poolNonce,
                unpairedEscrowCompiledCode(),
            );
            val escrowAddr = escrowDeploy.calculateAddress();

            val lockerDeploy = calcDeployedLpLocker(
                poolAddr,
                poolNonce,
                lpLockerCompiledCode(),
            );
            val lockerAddr = lockerDeploy.calculateAddress();

            val escrowWalletAddr = calcAddressOfRugJettonWallet(
                escrowAddr,
                minterAddr,
                poolAddr,
                rugJettonWalletCompiledCode(),
            );

            val initialTokenReserve = (((msg.seedTon as int) * (TOTAL_SUPPLY as int)) /
                (tier.openMc as int)) as coins;
            val escrowTokens = TOTAL_SUPPLY - initialTokenReserve;

            val jettonAsset = addressToDeDustJettonAsset(minterAddr);
            val dedustJettonVault = calcDeployedDeDustJettonVault(
                cfg.dedustFactory,
                jettonAsset,
                codes.jettonVaultCode,
            ).calculateAddress();
            val dedustPool = calcDeployedDeDustPool(
                cfg.dedustFactory,
                0,
                DeDustAssetNative {},
                jettonAsset,
                codes.poolCode,
            ).calculateAddress();
            val dedustLpWallet = calcDeployedDeDustLpWallet(
                poolAddr,
                dedustPool,
                codes.lpWalletCode,
            ).calculateAddress();

            // 1. Deploy UnpairedEscrow & bind its token wallet
            createMessage({
                bounce: BounceMode.NoBounce,
                dest: escrowDeploy,
                value: 100000000,
                body: InitEscrowWallet {
                    queryId: msg.queryId,
                    escrowTokenWallet: escrowWalletAddr,
                    minterAddress: minterAddr,
                },
            }).send(SEND_MODE_PAY_FEES_SEPARATELY);

            // 2. Deploy LpLocker
            createMessage({
                bounce: BounceMode.NoBounce,
                dest: lockerDeploy,
                value: 100000000,
                body: TopUpGrams {},
            }).send(SEND_MODE_PAY_FEES_SEPARATELY);

            // 3. Deploy RugJettonMinter & mint initial supply (pool + escrow = TOTAL_SUPPLY)
            createMessage({
                bounce: BounceMode.NoBounce,
                dest: minterDeploy,
                value: 450000000,
                body: MintInitialSupply {
                    queryId: msg.queryId,
                    poolAddress: poolAddr,
                    poolTokens: initialTokenReserve,
                    escrowAddress: escrowAddr,
                    escrowTokens,
                },
            }).send(SEND_MODE_PAY_FEES_SEPARATELY);

            // 4. Deploy LaunchPool & initialize curve + DeDust configuration
            val initAddrs = InitPoolAddrs {
                minterAddress: minterAddr,
                escrowAddress: escrowAddr,
                lockerAddress: lockerAddr,
            }.toCell();
            val dedustInit = PoolDeDustInit {
                dedustFactory: cfg.dedustFactory,
                dedustNativeVault: cfg.dedustNativeVault,
                dedustJettonVault,
                pools: PoolDeDustPools { dedustPool, dedustLpWallet }.toCell(),
            }.toCell();

            createMessage({
                bounce: BounceMode.NoBounce,
                dest: poolDeploy,
                value: msg.seedTon + GRADUATION_GAS_RESERVE + POOL_STORAGE_RESERVE,
                body: InitPool {
                    queryId: msg.queryId,
                    tierId: msg.tierId,
                    seedTon: msg.seedTon,
                    initialTokenReserve,
                    treasuryAddress: cfg.treasuryAddress,
                    addrs: initAddrs,
                    dedust: dedustInit,
                },
            }).send(SEND_MODE_PAY_FEES_SEPARATELY);

            // Return excess gas to creator while keeping factory storage reserve
            reserveGramsOnBalance(
                max(
                    contract.getOriginalBalance() - in.valueCoins + contract.getStorageDuePayment(),
                    100000000,
                ),
                RESERVE_MODE_AT_MOST,
            );
            val excessesMessage = createMessage({
                bounce: BounceMode.NoBounce,
                dest: in.senderAddress,
                value: 0,
                body: ReturnExcessesBack { queryId: msg.queryId },
            });
            // SAFETY: Sends only post-reserve excess balance and ignores post-action failures.
            excessesMessage.send(SEND_MODE_CARRY_ALL_BALANCE | SEND_MODE_IGNORE_ERRORS);
        }

        SetFactoryPaused => {
            var storage = lazy LaunchpadFactoryStorage.load();
            assert (in.senderAddress == storage.adminAddress) throw Errors.NotAuthorized;
            storage.paused = msg.paused;
            storage.save();
        }

        UpdateFactoryConfig => {
            var storage = lazy LaunchpadFactoryStorage.load();
            assert (in.senderAddress == storage.adminAddress) throw Errors.NotAuthorized;
            val newCfg: FactoryConfig = {
                treasuryAddress: msg.newTreasury,
                dedustFactory: msg.newDedustFactory,
                dedustNativeVault: msg.newDedustNativeVault,
            };
            storage.config = newCfg.toCell();
            storage.save();
        }

        ReturnExcessesBack => {}
        TopUpGrams => {}

        else => throw 0xFFFF,
    }
}

get fun get_factory_state(): (
    address,
    address,
    address,
    address,
    bool,
    uint64,
) {
    val storage = lazy LaunchpadFactoryStorage.load();
    val cfg = FactoryConfig.fromCell(storage.config);
    return (
        storage.adminAddress,
        cfg.treasuryAddress,
        cfg.dedustFactory,
        cfg.dedustNativeVault,
        storage.paused,
        storage.launchCount,
    );
}

get fun get_test_profile_enabled(): bool {
    val storage = lazy LaunchpadFactoryStorage.load();
    return storage.testProfileEnabled;
}

get fun get_launch_addresses(poolNonce: uint64, metadata: cell): (
    address,
    address,
    address,
    address,
) {
    val poolAddr = calcDeployedLaunchPool(
        contract.getAddress(),
        poolNonce,
        launchPoolCompiledCode(),
    ).calculateAddress();
    val minterAddr = calcDeployedRugJettonMinter(
        contract.getAddress(),
        poolAddr,
        metadata,
        rugJettonMinterCompiledCode(),
    ).calculateAddress();
    val escrowAddr = calcDeployedUnpairedEscrow(
        contract.getAddress(),
        poolAddr,
        poolNonce,
        unpairedEscrowCompiledCode(),
    ).calculateAddress();
    val lockerAddr = calcDeployedLpLocker(
        poolAddr,
        poolNonce,
        lpLockerCompiledCode(),
    ).calculateAddress();
    return (poolAddr, minterAddr, escrowAddr, lockerAddr);
}
