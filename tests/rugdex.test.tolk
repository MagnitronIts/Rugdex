tolk 1.5

import "@acton/build"
import "@acton/emulation/network"
import "@acton/emulation/testing"
import "@acton/testing/expect"
import "@contracts/LaunchpadFactory"
import "@wrappers/DeDustFactoryMock.gen"
import "@wrappers/DeDustLpWalletMock.gen"
import "@wrappers/DeDustPoolMock.gen"
import "@wrappers/LaunchPool.gen"
import "@wrappers/LaunchpadFactory.gen"
import "@wrappers/LpLocker.gen"
import "@wrappers/RugJettonMinter.gen"
import "@wrappers/RugJettonWallet.gen"
import "@wrappers/UnpairedEscrow.gen"
import "@contracts/common/constants"
import "@contracts/common/errors"
import "@contracts/common/messages"
import "@contracts/common/utils"

struct TestEnv {
    admin: Treasury
    treasuryAddr: address
    dedustFactory: DeDustFactoryMock
    dedustNativeVaultAddr: address
    factory: LaunchpadFactory
}

fun setupEnv(testProfileEnabled: bool = true): TestEnv {
    testing.setNow(1700000000);
    val admin = testing.treasury("admin");
    val treasuryWallet = testing.treasury("protocol_treasury");

    val dedustFactory = DeDustFactoryMock.fromStorage({ adminAddress: admin.address });
    dedustFactory.deploy(admin.address, { value: grams("2") });

    // Deploy DeDust Native Vault via DeDustFactoryMock
    dedustFactory.sendDeDustCreateVault(
        admin.address,
        1,
        DeDustAssetNative {},
        { value: grams("0.5") },
    );
    val nativeVaultAddr = dedustFactory.getNativeVaultAddress();

    val factoryCfg = FactoryConfig {
        treasuryAddress: treasuryWallet.address,
        dedustFactory: dedustFactory.address,
        dedustNativeVault: nativeVaultAddr,
    };
    val dedustCodes = DeDustCodeConfig {
        jettonVaultCode: build("DeDustJettonVaultMock"),
        poolCode: build("DeDustPoolMock"),
        lpWalletCode: build("DeDustLpWalletMock"),
    };
    val factory = LaunchpadFactory.fromStorage({
        adminAddress: admin.address,
        paused: false,
        launchCount: 0,
        config: factoryCfg.toCell(),
        dedustCodes: dedustCodes.toCell(),
        testProfileEnabled,
    });
    factory.deploy(admin.address, { value: grams("2") });

    return {
        admin,
        treasuryAddr: treasuryWallet.address,
        dedustFactory,
        dedustNativeVaultAddr: nativeVaultAddr,
        factory,
    };
}

fun createLiteLaunch(env: TestEnv, creator: address, seedTon: coins): (
    LaunchPool,
    RugJettonMinter,
    UnpairedEscrow,
    LpLocker,
) {
    val (
        _,
        _,
        _,
        _,
        _,
        nonce,
    ) = env.factory.getFactoryState();
    val metadata = beginCell().storeUint(1, 32).endCell();
    val (poolAddr, minterAddr, escrowAddr, lockerAddr) = env
        .factory
        .getLaunchAddresses(nonce, metadata);

    env
        .factory
        .sendCreateLaunch(
            creator,
            100 + nonce,
            TIER_LITE,
            seedTon,
            metadata,
            { value: seedTon + LAUNCH_DEPLOY_GAS + GRADUATION_GAS_RESERVE + grams("0.5") },
        );

    return (
        LaunchPool.fromAddress(poolAddr),
        RugJettonMinter.fromAddress(minterAddr),
        UnpairedEscrow.fromAddress(escrowAddr),
        LpLocker.fromAddress(lockerAddr),
    );
}

fun createTestLaunch(env: TestEnv, creator: address): (LaunchPool, RugJettonMinter) {
    val (
        _,
        _,
        _,
        _,
        _,
        nonce,
    ) = env.factory.getFactoryState();
    val metadata = beginCell().storeUint(7, 32).endCell();
    val (poolAddr, minterAddr, _, _) = env.factory.getLaunchAddresses(nonce, metadata);
    env
        .factory
        .sendCreateLaunch(
            creator,
            700 + nonce,
            TIER_TEST,
            TEST_SEED_MIN,
            metadata,
            { value: TEST_SEED_MIN + LAUNCH_DEPLOY_GAS + GRADUATION_GAS_RESERVE + grams("0.5") },
        );
    return (LaunchPool.fromAddress(poolAddr), RugJettonMinter.fromAddress(minterAddr));
}

fun getWallet(minter: RugJettonMinter, owner: address): RugJettonWallet {
    val addr = minter.getWalletAddress(owner);
    return RugJettonWallet.fromAddress(addr);
}

fun makeEmptyPayload(): PayloadInline {
    return PayloadInline { value: beginCell().endCell().beginParse() };
}

fun makeSellPayload(minTonOut: coins, deadline: uint64): PayloadInRef {
    val cell = beginCell().storeCoins(minTonOut).storeUint(deadline, 64).endCell();
    return PayloadInRef { value: cell as Cell<RemainingBitsAndRefs> };
}

get fun `test factory create launch and validation`() {
    val env = setupEnv();
    val creator = testing.treasury("creator");
    val attacker = testing.treasury("attacker");

    // Unauthorized pause fails
    val pauseRes = env
        .factory
        .sendSetFactoryPaused(attacker.address, 1, true, { value: grams("0.2") });
    expect(pauseRes).toHaveFailedTx({ to: env.factory.address, exitCode: Errors.NotAuthorized });

    // Pause by admin works and blocks CreateLaunch
    env.factory.sendSetFactoryPaused(env.admin.address, 2, true, { value: grams("0.2") });
    val metadata = beginCell().storeUint(42, 32).endCell();
    val pausedLaunch = env
        .factory
        .sendCreateLaunch(
            creator.address,
            3,
            TIER_LITE,
            100 * ONE_TON,
            metadata,
            { value: 105 * ONE_TON },
        );
    expect(pausedLaunch).toHaveFailedTx({ to: env
            .factory
            .address, exitCode: Errors.FactoryPaused });

    // Unpause and test invalid tier / invalid seed
    env.factory.sendSetFactoryPaused(env.admin.address, 4, false, { value: grams("0.2") });
    val badTier = env
        .factory
        .sendCreateLaunch(
            creator.address,
            5,
            99,
            100 * ONE_TON,
            metadata,
            { value: 105 * ONE_TON },
        );
    expect(badTier).toHaveFailedTx({ to: env.factory.address, exitCode: Errors.InvalidTier });

    val badSeed = env
        .factory
        .sendCreateLaunch(
            creator.address,
            6,
            TIER_LITE,
            10 * ONE_TON,
            metadata,
            { value: 15 * ONE_TON },
        );
    expect(badSeed).toHaveFailedTx({ to: env.factory.address, exitCode: Errors.InvalidSeedAmount });

    // Valid Lite launch with 100 TON seed -> 100M pool tokens, 900M escrow tokens, 1000 TON opening MC
    val (pool, minter, escrow, locker) = createLiteLaunch(env, creator.address, 50 * ONE_TON);

    val (
        phase,
        tierId,
        winIdx,
        tonRes,
        tokRes,
        unpaired,
        pot,
        alloc,
        _,
    ) = pool.getPoolState();
    expect(phase).toEqual(PHASE_LOCKED);
    expect(tierId).toEqual(TIER_LITE);
    expect(winIdx).toEqual(0);
    expect(tonRes).toEqual(50 * ONE_TON);
    expect(tokRes).toEqual(250000000 * ONE_TOKEN);
    expect(unpaired).toEqual(750000000 * ONE_TOKEN);
    expect(pot).toEqual(0);
    expect(alloc).toEqual(0);
    expect(pool.getSpotMarketCap()).toEqual(LITE_OPEN_MC);

    val jData = minter.getJettonData();
    expect(jData.totalSupply).toEqual(TOTAL_SUPPLY);
    expect(jData.mintable).toEqual(false);
    expect(minter.isGraduated()).toEqual(false);

    val poolWallet = getWallet(minter, pool.address);
    val escrowWallet = getWallet(minter, escrow.address);
    expect(poolWallet.getWalletData().jettonBalance).toEqual(250000000 * ONE_TOKEN);
    expect(escrowWallet.getWalletData().jettonBalance).toEqual(750000000 * ONE_TOKEN);

    val (_, escWalletAddr, escBurned) = escrow.getEscrowState();
    expect(escWalletAddr!).toEqual(escrowWallet.address);
    expect(escBurned).toEqual(false);

    val (lockPool, _, lockedLp, _) = locker.getLockInfo();
    expect(lockPool).toEqual(pool.address);
    expect(lockedLp).toEqual(0);
}

get fun `test pre-graduation transfer lock and closed sell forfeit`() {
    val env = setupEnv();
    val creator = testing.treasury("creator");
    val buyer1 = testing.treasury("buyer1");
    val friend = testing.treasury("friend");

    val (pool, minter, _, _) = createLiteLaunch(env, creator.address, 50 * ONE_TON);

    // Buyer1 buys 50 TON
    val buyAmt = 50 * ONE_TON;
    val quotedTokens = pool.getQuoteBuy(buyAmt);
    expect(quotedTokens).toBeGreater(0);
    pool.sendBuyTokens(
        buyer1.address,
        10,
        buyAmt,
        quotedTokens,
        testing.getNow() + 60,
        { value: buyAmt + BUY_EXECUTION_GAS },
    );

    val b1Wallet = getWallet(minter, buyer1.address);
    val b1Bal = b1Wallet.getWalletData().jettonBalance;
    expect(b1Bal).toEqual(quotedTokens);
    expect(b1Wallet.getLoyaltyData().loyaltyB).toEqual(quotedTokens);

    // Attempt peer-to-peer transfer before graduation -> Minter rejects, bounces back, wallet stays intact
    b1Wallet.sendAskToTransfer(
        buyer1.address,
        11,
        1000 * ONE_TOKEN,
        friend.address,
        buyer1.address,
        null,
        0,
        makeEmptyPayload(),
        { value: grams("0.3") },
    );
    expect(b1Wallet.getWalletData().jettonBalance).toEqual(b1Bal);
    expect(b1Wallet.getLoyaltyData().inFlightOp).toEqual(false);

    // Sell half of Buyer1's tokens while PHASE_LOCKED -> split the 30% forfeiture.
    val sellAmount = b1Bal / 2;
    val (qTonOut, qPen, qBreach) = pool.getQuoteSell(sellAmount);
    expect(qBreach).toEqual(false);
    expect(qPen).toEqual((sellAmount * SELL_FORFEIT_BPS) / BPS_DENOM);
    expect(qTonOut).toBeGreater(0);

    val tonBefore = testing.getAccountBalance(buyer1.address);
    b1Wallet.sendAskToTransfer(
        buyer1.address,
        12,
        sellAmount,
        pool.address,
        buyer1.address,
        null,
        grams("0.15"),
        makeSellPayload(qTonOut, testing.getNow() + 60),
        { value: SELL_EXECUTION_GAS + grams("0.15") },
    );
    val tonAfter = testing.getAccountBalance(buyer1.address);
    expect(tonAfter).toBeGreater(tonBefore + qTonOut - grams("0.5"));

    val b1After = b1Wallet.getWalletData().jettonBalance;
    expect(b1After).toEqual(b1Bal - sellAmount);
    expect(b1Wallet.getLoyaltyData().loyaltyB).toEqual(b1Bal - sellAmount);
    expect(b1Wallet.getLoyaltyData().inFlightOp).toEqual(false);

    val (
        _,
        _,
        _,
        _,
        _,
        _,
        potAfter,
        allocAfter,
        _,
    ) = pool.getPoolState();
    expect(potAfter + allocAfter).toEqual(qPen);
    expect(potAfter).toBeLess(qPen);
    expect(allocAfter).toBeGreater(0);
}

get fun `test sell rejection reverts balance and loyalty cleanly`() {
    val env = setupEnv();
    val creator = testing.treasury("creator");
    val buyer1 = testing.treasury("buyer1");

    val (pool, minter, _, _) = createLiteLaunch(env, creator.address, 50 * ONE_TON);
    pool.sendBuyTokens(
        buyer1.address,
        20,
        50 * ONE_TON,
        1,
        testing.getNow() + 60,
        { value: 50 * ONE_TON + BUY_EXECUTION_GAS },
    );

    val b1Wallet = getWallet(minter, buyer1.address);
    val balBefore = b1Wallet.getWalletData().jettonBalance;
    val loyBefore = b1Wallet.getLoyaltyData();
    val (
        _,
        _,
        _,
        tonResBefore,
        tokResBefore,
        _,
        potBefore,
        _,
        _,
    ) = pool.getPoolState();

    // Impossible minTonOut triggers graceful revert from LaunchPool -> RevertSellFromPool + token return
    b1Wallet.sendAskToTransfer(
        buyer1.address,
        21,
        balBefore / 2,
        pool.address,
        buyer1.address,
        null,
        grams("0.15"),
        makeSellPayload(100000 * ONE_TON, testing.getNow() + 60),
        { value: SELL_EXECUTION_GAS + grams("0.2") },
    );

    expect(b1Wallet.getWalletData().jettonBalance).toEqual(balBefore);
    val loyAfter = b1Wallet.getLoyaltyData();
    expect(loyAfter.loyaltyB).toEqual(loyBefore.loyaltyB);
    expect(loyAfter.loyaltyM).toEqual(loyBefore.loyaltyM);
    expect(loyAfter.inFlightOp).toEqual(false);

    val (
        _,
        _,
        _,
        tonResAfter,
        tokResAfter,
        _,
        potAfter,
        _,
        _,
    ) = pool.getPoolState();
    expect(tonResAfter).toEqual(tonResBefore);
    expect(tokResAfter).toEqual(tokResBefore);
    expect(potAfter).toEqual(potBefore);
}

get fun `test holder and existing-holder-buy reward allocations`() {
    val env = setupEnv();
    val creator = testing.treasury("creator");
    val holder = testing.treasury("holder");
    val holder2 = testing.treasury("holder2");
    val seller = testing.treasury("seller");
    val buyer2 = testing.treasury("buyer2");

    val (pool, minter, _, _) = createLiteLaunch(env, creator.address, 50 * ONE_TON);

    // Holder buys 50 TON at t0
    pool.sendBuyTokens(
        holder.address,
        30,
        50 * ONE_TON,
        1,
        testing.getNow() + 60,
        { value: 50 * ONE_TON + BUY_EXECUTION_GAS },
    );
    pool.sendBuyTokens(
        holder2.address,
        36,
        25 * ONE_TON,
        1,
        testing.getNow() + 60,
        { value: 25 * ONE_TON + BUY_EXECUTION_GAS },
    );
    // Seller buys 50 TON and immediately sells while locked -> creates rewardPot
    pool.sendBuyTokens(
        seller.address,
        31,
        50 * ONE_TON,
        1,
        testing.getNow() + 60,
        { value: 50 * ONE_TON + BUY_EXECUTION_GAS },
    );

    val sellerWallet = getWallet(minter, seller.address);
    val sellerBal = sellerWallet.getWalletData().jettonBalance;
    val (_, qPen, _) = pool.getQuoteSell(sellerBal);
    sellerWallet.sendAskToTransfer(
        seller.address,
        32,
        sellerBal,
        pool.address,
        seller.address,
        null,
        grams("0.15"),
        makeSellPayload(1, testing.getNow() + 60),
        { value: SELL_EXECUTION_GAS + grams("0.15") },
    );

    val (
        _,
        _,
        _,
        _,
        _,
        _,
        potBefore,
        _,
        _,
    ) = pool.getPoolState();
    expect(potBefore).toBeGreater(0);

    val (
        _,
        _,
        _,
        _,
        _,
        _,
        potAfterForfeit,
        allocatedAfterForfeit,
        _,
    ) = pool.getPoolState();
    expect(potAfterForfeit + allocatedAfterForfeit).toEqual(qPen);
    expect(allocatedAfterForfeit).toBeGreater(0);
    expect(allocatedAfterForfeit).toBeGreater(qPen / 2 - ONE_TOKEN);
    expect(allocatedAfterForfeit).toBeLess(qPen / 2 + ONE_TOKEN);

    val holderWallet = getWallet(minter, holder.address);
    val holder2Wallet = getWallet(minter, holder2.address);
    val holderBalance = holderWallet.getLoyaltyData().loyaltyB;
    val holder2Balance = holder2Wallet.getLoyaltyData().loyaltyB;
    val (_, _, accA1AfterForfeit, accA2AfterForfeit, _) = pool.getLoyaltyGlobals();
    expect(accA2AfterForfeit).toEqual(0);
    val holderShare = (holderBalance * accA1AfterForfeit) / REWARD_SCALE;
    val holder2Share = (holder2Balance * accA1AfterForfeit) / REWARD_SCALE;
    expect(holderShare).toBeGreater(holder2Share);

    // A first-time buyer becomes a holder but does not earn this buy's reward.
    pool.sendBuyTokens(
        buyer2.address,
        33,
        50 * ONE_TON,
        1,
        testing.getNow() + 60,
        { value: 50 * ONE_TON + BUY_EXECUTION_GAS },
    );
    expect(getWallet(minter, buyer2.address).getLoyaltyData().pendingReward).toEqual(0);
    val (
        _,
        _,
        _,
        _,
        _,
        _,
        potAfterNewBuyer,
        _,
        _,
    ) = pool.getPoolState();
    expect(potAfterNewBuyer).toEqual(potAfterForfeit);

    // A wallet that already held tokens earns half the market-cap growth percentage
    // from the remaining buy reward reserve.
    val marketCapBeforeBuy = pool.getSpotMarketCap();
    val holderRewardBeforeBuy = potAfterNewBuyer;
    pool.sendBuyTokens(
        holder.address,
        34,
        50 * ONE_TON,
        1,
        testing.getNow() + 60,
        { value: 50 * ONE_TON + BUY_EXECUTION_GAS },
    );
    val marketCapAfterBuy = pool.getSpotMarketCap();
    val expectedBuyReward = (holderRewardBeforeBuy * (marketCapAfterBuy - marketCapBeforeBuy)) /
        (marketCapBeforeBuy * 2);
    val (
        _,
        _,
        _,
        _,
        _,
        _,
        potAfterHolderBuy,
        allocAfter,
        _,
    ) = pool.getPoolState();
    expect(holderRewardBeforeBuy - potAfterHolderBuy).toEqual(expectedBuyReward);
    expect(allocAfter).toEqual(allocatedAfterForfeit + expectedBuyReward);
    expect(holderWallet.getLoyaltyData().pendingReward).toEqual(holderShare + expectedBuyReward);

    // Both prior holders can claim their balance-proportional share.
    val (_, _, _, _, distTotal) = pool.getLoyaltyGlobals();
    expect(distTotal).toEqual(allocAfter);

    val balBeforeClaim = holderWallet.getWalletData().jettonBalance;
    holderWallet.sendWalletClaimRewards(
        holder.address,
        35,
        { value: CLAIM_EXECUTION_GAS + grams("0.1") },
    );

    val balAfterClaim = holderWallet.getWalletData().jettonBalance;
    expect(balAfterClaim - balBeforeClaim).toEqual(holderShare + expectedBuyReward);
    expect(holderWallet.getLoyaltyData().inFlightOp).toEqual(false);
    expect(holderWallet.getLoyaltyData().pendingReward).toEqual(0);
    expect(holderWallet.getLoyaltyData().loyaltyB).toEqual(balAfterClaim);

    val holder2BalBeforeClaim = holder2Wallet.getWalletData().jettonBalance;
    holder2Wallet.sendWalletClaimRewards(
        holder2.address,
        37,
        { value: CLAIM_EXECUTION_GAS + grams("0.1") },
    );
    expect(
        holder2Wallet.getWalletData().jettonBalance - holder2BalBeforeClaim,
    ).toEqual(holder2Share);
    expect(holder2Wallet.getLoyaltyData().pendingReward).toEqual(0);
}

get fun `test progressive selling floors and hold gates`() {
    val env = setupEnv();
    val creator = testing.treasury("creator");
    val buyer = testing.treasury("buyer");

    // Standard: 50 TON seed, 250M pool tokens, and 200 TON starting market cap.
    val (pool, minter, _, _) = createLiteLaunch(env, creator.address, 50 * ONE_TON);

    // Buy 220 TON to lift the 200 TON starting market cap above open0 (5,000 TON).
    pool.sendBuyTokens(
        buyer.address,
        40,
        220 * ONE_TON,
        1,
        testing.getNow() + 60,
        { value: 220 * ONE_TON + BUY_EXECUTION_GAS },
    );
    expect(pool.getSpotMarketCap()).toBeGreater(5000 * ONE_TON);
    expect(pool.getSpotMarketCap()).toBeLess(9000 * ONE_TON);

    val (
        p1,
        _,
        _,
        _,
        _,
        _,
        _,
        _,
        _,
    ) = pool.getPoolState();
    expect(p1).toEqual(PHASE_LOCKED);

    // Hold above open0 for LITE_HOLD_SEC (600s), then buy 1 TON -> PHASE_OPEN!
    testing.setNow(testing.getNow() + LITE_HOLD_SEC);
    pool.sendBuyTokens(
        buyer.address,
        41,
        1 * ONE_TON,
        1,
        testing.getNow() + 60,
        { value: 1 * ONE_TON + BUY_EXECUTION_GAS },
    );
    val (
        p2,
        _,
        w2,
        _,
        _,
        _,
        _,
        _,
        _,
    ) = pool.getPoolState();
    expect(p2).toEqual(PHASE_OPEN);
    expect(w2).toEqual(0);

    // Small sell while PHASE_OPEN -> 0% penalty!
    val buyerWallet = getWallet(minter, buyer.address);
    val smallSell = 100000 * ONE_TOKEN;
    val (_, penOpen, breachOpen) = pool.getQuoteSell(smallSell);
    expect(breachOpen).toEqual(false);
    expect(penOpen).toEqual(0);
    buyerWallet.sendAskToTransfer(
        buyer.address,
        42,
        smallSell,
        pool.address,
        buyer.address,
        null,
        grams("0.15"),
        makeSellPayload(1, testing.getNow() + 60),
        { value: SELL_EXECUTION_GAS + grams("0.15") },
    );
    val (
        _,
        _,
        _,
        _,
        _,
        _,
        potOpen,
        _,
        _,
    ) = pool.getPoolState();
    expect(potOpen).toEqual(0);

    // Buy across the 9,000 TON close level -> window 0 closes.
    pool.sendBuyTokens(
        buyer.address,
        43,
        80 * ONE_TON,
        1,
        testing.getNow() + 60,
        { value: 80 * ONE_TON + BUY_EXECUTION_GAS },
    );
    expect(pool.getSpotMarketCap()).toBeGreater(9000 * ONE_TON);
    val (
        p3,
        _,
        w3,
        _,
        _,
        _,
        _,
        _,
        _,
    ) = pool.getPoolState();
    expect(p3).toEqual(PHASE_CLOSED);
    expect(w3).toEqual(1);

    // Buy above open1 (15,000 TON), hold 600s, then buy again to open window 1.
    pool.sendBuyTokens(
        buyer.address,
        44,
        100 * ONE_TON,
        1,
        testing.getNow() + 60,
        { value: 100 * ONE_TON + BUY_EXECUTION_GAS },
    );
    expect(pool.getSpotMarketCap()).toBeGreater(15000 * ONE_TON);
    testing.setNow(testing.getNow() + LITE_HOLD_SEC);
    pool.sendBuyTokens(
        buyer.address,
        45,
        1 * ONE_TON,
        1,
        testing.getNow() + 60,
        { value: 1 * ONE_TON + BUY_EXECUTION_GAS },
    );
    val (
        p4,
        _,
        w4,
        _,
        _,
        _,
        _,
        _,
        _,
    ) = pool.getPoolState();
    expect(p4).toEqual(PHASE_OPEN);
    expect(w4).toEqual(1);

    // Large sell that pushes MC below floor1 (9000 TON) -> triggers breach (30% forfeit + closes window 1 -> windowIdx = 2)!
    val balNow = buyerWallet.getWalletData().jettonBalance;
    val (qOutBreach, qPenBreach, isBreach) = pool.getQuoteSell(balNow / 2);
    expect(isBreach).toEqual(true);
    expect(qPenBreach).toBeGreater(0);
    expect(qOutBreach).toBeGreater(0);
    val (
        _,
        _,
        _,
        _,
        _,
        _,
        potBeforeSell,
        allocatedBeforeSell,
        _,
    ) = pool.getPoolState();

    buyerWallet.sendAskToTransfer(
        buyer.address,
        46,
        balNow / 2,
        pool.address,
        buyer.address,
        null,
        grams("0.15"),
        makeSellPayload(1, testing.getNow() + 60),
        { value: SELL_EXECUTION_GAS + grams("0.15") },
    );

    val (
        p5,
        _,
        w5,
        _,
        _,
        _,
        pot5,
        allocatedAfterSell,
        _,
    ) = pool.getPoolState();
    expect(p5).toEqual(PHASE_CLOSED);
    expect(w5).toEqual(2);
    expect(pot5 + allocatedAfterSell).toEqual(
        potBeforeSell + allocatedBeforeSell + qPenBreach,
    );
}

get fun `test full graduation to dedust escrow burn lp lock and post-graduation unlock`() {
    val env = setupEnv();
    val creator = testing.treasury("creator");
    val whale = testing.treasury("whale");
    val friend = testing.treasury("friend");

    val (pool, minter, escrow, locker) = createLiteLaunch(env, creator.address, 50 * ONE_TON);
    val treasuryBefore = testing.getAccountBalance(env.treasuryAddr);

    // Whale buys enough to cross the 20,000 TON graduation threshold.
    val buyAmt = 620 * ONE_TON;
    pool.sendBuyTokens(
        whale.address,
        50,
        buyAmt,
        1,
        testing.getNow() + 60,
        { value: buyAmt + BUY_EXECUTION_GAS },
    );

    expect(minter.isGraduated()).toEqual(true);

    val (
        phase,
        gradFee,
        lockedTon,
        gradTokens,
        tonSent,
        tokSent,
        burnSent,
        lpLocked,
    ) = pool.getGraduationState();
    val (_, _, escBurnedAtGraduation) = escrow.getEscrowState();
    expect(escBurnedAtGraduation).toEqual(true);
    expect(tonSent).toEqual(true);
    expect(tokSent).toEqual(true);
    expect(burnSent).toEqual(true);
    expect(lpLocked).toEqual(true);
    expect(phase).toEqual(PHASE_GRADUATED);
    expect(gradFee).toEqual(((50 * ONE_TON + buyAmt) * GRAD_FEE_BPS) / BPS_DENOM);
    expect(lockedTon).toEqual((50 * ONE_TON + buyAmt) - gradFee);
    expect(gradTokens).toBeGreater(0);
    expect(tonSent).toEqual(true);
    expect(tokSent).toEqual(true);
    expect(burnSent).toEqual(true);
    expect(lpLocked).toEqual(true);

    // Treasury received 5% graduation fee (minus tiny receiver compute fee on Treasury contract)
    val treasuryAfter = testing.getAccountBalance(env.treasuryAddr);
    expect(treasuryAfter).toBeGreater(treasuryBefore + gradFee - grams("0.01"));
    expect(treasuryAfter).toBeLessOrEqual(treasuryBefore + gradFee);

    // UnpairedEscrow burns the unpaired 750M tokens through the jetton wallet/minter
    val (_, _, escBurned) = escrow.getEscrowState();
    expect(escBurned).toEqual(true);
    val escrowWallet = getWallet(minter, escrow.address);
    expect(escrowWallet.getWalletData().jettonBalance).toEqual(0);
    val jData = minter.getJettonData();
    expect(jData.totalSupply).toEqual(TOTAL_SUPPLY - 750000000 * ONE_TOKEN);

    // DeDustPoolMock received lockedTon + gradTokens and minted LP tokens to LpLocker
    val dedustPoolAddr = env.dedustFactory.getVolatilePoolAddress(minter.address);
    val dedustPool = DeDustPoolMock.fromAddress(dedustPoolAddr);
    val (res0, res1) = dedustPool.getReserves();
    expect(res0).toEqual(lockedTon);
    expect(res1).toEqual(gradTokens);

    val (_, lockedPool, lockedLpAmt, _) = locker.getLockInfo();
    expect(lockedPool!).toEqual(dedustPoolAddr);
    expect(lockedLpAmt).toBeGreater(0);

    val lockerLpWalletAddr = dedustPool.getWalletAddress(locker.address);
    val lockerLpWallet = DeDustLpWalletMock.fromAddress(lockerLpWalletAddr);
    expect(lockerLpWallet.getWalletData().jettonBalance).toEqual(lockedLpAmt);

    // LpLocker rejects any arbitrary / withdrawal message permanently
    val lockAttack = locker.sendAny(
        whale.address,
        beginCell().storeUint(0x12345678, 32).endCell(),
        { value: grams("0.1") },
    );
    expect(
        lockAttack,
    ).toHaveFailedTx({ to: locker.address, exitCode: Errors.PermanentLockViolation });

    // Post-graduation: Whale can freely transfer tokens to Friend and burn tokens
    val whaleWallet = getWallet(minter, whale.address);
    val whaleBefore = whaleWallet.getWalletData().jettonBalance;
    val xferAmt = 10000 * ONE_TOKEN;
    whaleWallet.sendAskToTransfer(
        whale.address,
        51,
        xferAmt,
        friend.address,
        whale.address,
        null,
        0,
        makeEmptyPayload(),
        { value: grams("0.3") },
    );

    val friendWallet = getWallet(minter, friend.address);
    expect(whaleWallet.getWalletData().jettonBalance).toEqual(whaleBefore - xferAmt);
    expect(whaleWallet.getLoyaltyData().isGraduated).toEqual(true);
    expect(friendWallet.getWalletData().jettonBalance).toEqual(xferAmt);

    // Friend syncs graduated unlock status and burns 1000 tokens -> totalSupply drops
    friendWallet.sendWalletUnlockSync(friend.address, 52, { value: grams("0.15") });
    expect(friendWallet.getLoyaltyData().isGraduated).toEqual(true);

    val burnAmt = 1000 * ONE_TOKEN;
    friendWallet.sendAskToBurn(
        friend.address,
        53,
        burnAmt,
        friend.address,
        null,
        { value: BURN_TX_GAS + grams("0.1") },
    );
    expect(friendWallet.getWalletData().jettonBalance).toEqual(xferAmt - burnAmt);
    expect(minter.getJettonData().totalSupply).toEqual(
        TOTAL_SUPPLY - 750000000 * ONE_TOKEN - burnAmt,
    );
}

get fun `test max and pro tiers plus factory config and claim refund guard`() {
    val env = setupEnv();
    val creator = testing.treasury("creator");
    val newTreasury = testing.treasury("new_treasury");
    val metadataMax = beginCell().storeUint(2, 32).endCell();
    val metadataPro = beginCell().storeUint(3, 32).endCell();

    // Update factory config as admin
    env
        .factory
        .sendUpdateFactoryConfig(
            env.admin.address,
            60,
            newTreasury.address,
            env.dedustFactory.address,
            env.dedustNativeVaultAddr,
            { value: grams("0.2") },
        );
    val (
        _,
        treasAfter,
        _,
        _,
        _,
        _,
    ) = env.factory.getFactoryState();
    expect(treasAfter).toEqual(newTreasury.address);

    // Launch Max tier (seed = 500 TON -> openMc = 4000 TON -> 125M pool tokens)
    val (
        _,
        _,
        _,
        _,
        _,
        nonceMax,
    ) = env.factory.getFactoryState();
    val (poolMaxAddr, _, _, _) = env.factory.getLaunchAddresses(nonceMax, metadataMax);
    env
        .factory
        .sendCreateLaunch(
            creator.address,
            61,
            TIER_MAX,
            MAX_SEED_MIN,
            metadataMax,
            { value: MAX_SEED_MIN + LAUNCH_DEPLOY_GAS + GRADUATION_GAS_RESERVE + grams("0.5") },
        );
    val poolMax = LaunchPool.fromAddress(poolMaxAddr);
    val (
        pMax,
        tMax,
        _,
        tonMax,
        tokMax,
        _,
        _,
        _,
        _,
    ) = poolMax.getPoolState();
    expect(pMax).toEqual(PHASE_LOCKED);
    expect(tMax).toEqual(TIER_MAX);
    expect(tonMax).toEqual(MAX_SEED_MIN);
    expect(tokMax).toEqual(125000000 * ONE_TOKEN);
    expect(poolMax.getSpotMarketCap()).toEqual(MAX_OPEN_MC);

    // Launch Pro tier (seed = 250 TON -> openMc = 1000 TON -> 250M pool tokens)
    val (
        _,
        _,
        _,
        _,
        _,
        noncePro,
    ) = env.factory.getFactoryState();
    val (poolProAddr, _, _, _) = env.factory.getLaunchAddresses(noncePro, metadataPro);
    env
        .factory
        .sendCreateLaunch(
            creator.address,
            62,
            TIER_PRO,
            PRO_SEED_MIN,
            metadataPro,
            { value: PRO_SEED_MIN + LAUNCH_DEPLOY_GAS + GRADUATION_GAS_RESERVE + grams("0.5") },
        );
    val poolPro = LaunchPool.fromAddress(poolProAddr);
    val (
        _,
        tPro,
        _,
        tonPro,
        tokPro,
        _,
        _,
        _,
        _,
    ) = poolPro.getPoolState();
    expect(tPro).toEqual(TIER_PRO);
    expect(tonPro).toEqual(PRO_SEED_MIN);
    expect(tokPro).toEqual(250000000 * ONE_TOKEN);
    expect(poolPro.getSpotMarketCap()).toEqual(PRO_OPEN_MC);

    // ClaimTonRefund when no refund exists fails with NoRefundAvailable
    val refundRes = poolMax.sendClaimTonRefund(creator.address, 63, { value: grams("0.1") });
    expect(refundRes).toHaveFailedTx({ to: poolMax.address, exitCode: Errors.NoRefundAvailable });
}

get fun `test low-cost profile is gated and supports full graduation`() {
    val standardTier = getTierParams(TIER_LITE)!;
    val testTier = getTierParams(TIER_TEST)!;
    expect(standardTier.windowFloor(0)).toEqual(3000 * ONE_TON);
    expect(standardTier.windowFloor(1)).toEqual(9000 * ONE_TON);
    expect(standardTier.windowFloor(2)).toEqual(15000 * ONE_TON);
    expect(testTier.windowFloor(0)).toEqual(30 * ONE_TON);
    expect(testTier.windowFloor(1)).toEqual(90 * ONE_TON);
    expect(testTier.windowFloor(2)).toEqual(150 * ONE_TON);
    expect(testTier.windowOpen(0)).toEqual(30 * ONE_TON);
    expect(testTier.windowOpen(1)).toEqual(90 * ONE_TON);
    expect(testTier.windowOpen(2)).toEqual(150 * ONE_TON);
    expect(testTier.holdSec).toEqual(120);

    val disabledEnv = setupEnv(false);
    val creator = testing.treasury("test_profile_creator");
    val metadata = beginCell().storeUint(8, 32).endCell();
    val disabledResult = disabledEnv
        .factory
        .sendCreateLaunch(
            creator.address,
            800,
            TIER_TEST,
            TEST_SEED_MIN,
            metadata,
            { value: TEST_SEED_MIN + LAUNCH_DEPLOY_GAS + GRADUATION_GAS_RESERVE + grams("0.5") },
        );
    expect(disabledResult).toHaveFailedTx({
        to: disabledEnv.factory.address,
        exitCode: Errors.InvalidTier,
    });

    val env = setupEnv();
    val testCreator = testing.treasury("test_tier_creator");
    val buyer = testing.treasury("test_tier_buyer");
    val (pool, minter) = createTestLaunch(env, testCreator.address);
    expect(pool.getSpotMarketCap()).toEqual(TEST_OPEN_MC);
    val (
        _,
        _,
        _,
        testTonReserve,
        testTokenReserve,
        testUnpairedTokens,
        _,
        _,
        _,
    ) = pool.getPoolState();
    expect(testTonReserve).toEqual(grams("0.5"));
    expect(testTokenReserve).toEqual(250000000 * ONE_TOKEN);
    expect(testUnpairedTokens).toEqual(750000000 * ONE_TOKEN);

    val buyAmount = grams("5");
    pool.sendBuyTokens(
        buyer.address,
        801,
        buyAmount,
        1,
        testing.getNow() + 60,
        { value: buyAmount + BUY_EXECUTION_GAS },
    );

    expect(minter.isGraduated()).toEqual(true);
    val (
        phase,
        _,
        _,
        _,
        _,
        _,
        _,
        _,
    ) = pool.getGraduationState();
    expect(phase).toEqual(PHASE_GRADUATED);
}

get fun `test test-tier floor opens after 120-second hold and closes on breach`() {
    val env = setupEnv();
    val creator = testing.treasury("test_floor_creator");
    val buyer = testing.treasury("test_floor_buyer");
    val (pool, minter) = createTestLaunch(env, creator.address);

    val firstBuy = grams("3");
    pool.sendBuyTokens(
        buyer.address,
        820,
        firstBuy,
        1,
        testing.getNow() + 60,
        { value: firstBuy + BUY_EXECUTION_GAS },
    );
    expect(pool.getSpotMarketCap()).toBeGreater(30 * ONE_TON);

    val (
        phaseLocked,
        _,
        _,
        _,
        _,
        _,
        _,
        _,
        _,
    ) = pool.getPoolState();
    expect(phaseLocked).toEqual(PHASE_LOCKED);

    testing.setNow(testing.getNow() + 119);
    val holdBuy = grams("0.1");
    pool.sendBuyTokens(
        buyer.address,
        821,
        holdBuy,
        1,
        testing.getNow() + 60,
        { value: holdBuy + BUY_EXECUTION_GAS },
    );
    val (
        stillLocked,
        _,
        _,
        _,
        _,
        _,
        _,
        _,
        _,
    ) = pool.getPoolState();
    expect(stillLocked).toEqual(PHASE_LOCKED);

    testing.setNow(testing.getNow() + 1);
    pool.sendBuyTokens(
        buyer.address,
        822,
        holdBuy,
        1,
        testing.getNow() + 60,
        { value: holdBuy + BUY_EXECUTION_GAS },
    );
    val (
        phaseOpen,
        _,
        windowOpen,
        _,
        _,
        _,
        _,
        _,
        _,
    ) = pool.getPoolState();
    expect(phaseOpen).toEqual(PHASE_OPEN);
    expect(windowOpen).toEqual(0);

    val buyerWallet = getWallet(minter, buyer.address);
    val balance = buyerWallet.getWalletData().jettonBalance;
    val (_, forfeited, breach) = pool.getQuoteSell(balance);
    expect(breach).toEqual(true);
    expect(forfeited).toEqual((balance * SELL_FORFEIT_BPS) / BPS_DENOM);

    buyerWallet.sendAskToTransfer(
        buyer.address,
        823,
        balance,
        pool.address,
        buyer.address,
        null,
        grams("0.15"),
        makeSellPayload(1, testing.getNow() + 60),
        { value: SELL_EXECUTION_GAS + grams("0.15") },
    );

    val (
        phaseClosed,
        _,
        nextWindow,
        _,
        _,
        _,
        rewardPot,
        _,
        _,
    ) = pool.getPoolState();
    expect(phaseClosed).toEqual(PHASE_CLOSED);
    expect(nextWindow).toEqual(1);
    expect(rewardPot).toEqual(forfeited);
}

get fun `test pool test TON withdrawal is designated-wallet-only and test-tier-only`() {
    val env = setupEnv();
    val creator = testing.treasury("withdraw_test_creator");
    val (testPool, _) = createTestLaunch(env, creator.address);

    val directAttempt = testPool.sendWithdrawAllTestTon(
        env.admin.address,
        910,
        { value: grams("0.1") },
    );
    expect(directAttempt).toHaveFailedTx({
        to: testPool.address,
        exitCode: Errors.NotAuthorized,
    });

    val withdrawResult = testPool.sendWithdrawAllTestTon(
        TEST_TON_WITHDRAWAL_ADDRESS,
        912,
        { value: grams("0.2") },
    );
    expect(withdrawResult.waitForTrace() != null).toEqual(true);

    val (standardPool, _, _, _) = createLiteLaunch(env, creator.address, LITE_SEED_MIN);
    val standardPoolAttempt = standardPool.sendWithdrawAllTestTon(
        TEST_TON_WITHDRAWAL_ADDRESS,
        913,
        { value: grams("0.2") },
    );
    expect(standardPoolAttempt).toHaveFailedTx({
        to: standardPool.address,
        exitCode: Errors.InvalidTier,
    });
}
