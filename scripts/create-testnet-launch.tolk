tolk 1.5

import "@acton/io"
import "@acton/emulation/network"
import "@acton/emulation/scripts"
import "@acton/testing/assert"
import "@contracts/LaunchpadFactory"
import "@wrappers/LaunchpadFactory.gen"
import "@contracts/common/constants"

fun main(factoryAddress: address) {
    val deployer = scripts.wallet("rugdex-deploy");
    val factory = LaunchpadFactory.fromAddress(factoryAddress);
    if (!factory.getTestProfileEnabled()) {
        Assert.fail("The selected factory does not have the testnet profile enabled");
    }

    val (
        _,
        _,
        _,
        _,
        _,
        nonce,
    ) = factory.getFactoryState();
    val metadata = beginCell().storeUint(1, 32).endCell();
    val (poolAddress, minterAddress, escrowAddress, lockerAddress) = factory.getLaunchAddresses(
        nonce,
        metadata,
    );
    val result = factory.sendCreateLaunch(
        deployer.address,
        nonce,
        TIER_TEST,
        TEST_SEED_MIN,
        metadata,
        { value: TEST_SEED_MIN + LAUNCH_DEPLOY_GAS + GRADUATION_GAS_RESERVE },
    );
    if (result.waitForTrace() == null) {
        Assert.fail("Testnet launch creation did not confirm");
    }

    println("Testnet launch pool: {}", poolAddress);
    println("Testnet jetton minter: {}", minterAddress);
    println("Testnet escrow: {}", escrowAddress);
    println("Testnet LP locker: {}", lockerAddress);
}
