tolk 1.5

import "@acton/build"
import "@acton/io"
import "@acton/emulation/network"
import "@acton/emulation/scripts"
import "@acton/testing/assert"
import "@contracts/LaunchpadFactory"
import "@wrappers/DeDustFactoryMock.gen"
import "@wrappers/LaunchpadFactory.gen"
import "@contracts/common/messages"
import "@contracts/dedust/DeDustFactoryMock"

fun main() {
    val deployer = scripts.wallet("rugdex-deploy");

    val dedustFactory = DeDustFactoryMock.fromStorage({
        adminAddress: deployer.address,
    });

    if (!scripts.isContractDeployed(dedustFactory.address)) {
        println("Deploying the Rugdex DeDust mock factory...");
        val result = dedustFactory.deploy(deployer.address, { value: grams("0.2") });
        if (result.waitForTrace() == null) {
            Assert.fail("DeDust mock factory deployment did not confirm");
        }
    } else {
        println("Using existing DeDust mock factory at {}", dedustFactory.address);
    }

    val nativeVaultAddress = dedustFactory.getNativeVaultAddress();
    if (!scripts.isContractDeployed(nativeVaultAddress)) {
        println("Creating the mock native vault...");
        val result = dedustFactory.sendDeDustCreateVault(
            deployer.address,
            1,
            DeDustAssetNative {},
            { value: grams("0.5") },
        );
        if (result.waitForTrace() == null) {
            Assert.fail("Mock native vault deployment did not confirm");
        }
        if (!scripts.isContractDeployed(nativeVaultAddress)) {
            Assert.fail("Mock native vault is not deployed");
        }
    } else {
        println("Using existing mock native vault at {}", nativeVaultAddress);
    }

    val factoryConfig = FactoryConfig {
        treasuryAddress: deployer.address,
        dedustFactory: dedustFactory.address,
        dedustNativeVault: nativeVaultAddress,
    };
    val dedustCodes = DeDustCodeConfig {
        jettonVaultCode: build("DeDustJettonVaultMock"),
        poolCode: build("DeDustPoolMock"),
        lpWalletCode: build("DeDustLpWalletMock"),
    };
    val launchpad = LaunchpadFactory.fromStorage({
        adminAddress: deployer.address,
        paused: false,
        launchCount: 0,
        config: factoryConfig.toCell(),
        dedustCodes: dedustCodes.toCell(),
        testProfileEnabled: true,
    });

    if (!scripts.isContractDeployed(launchpad.address)) {
        println("Deploying the Rugdex launchpad factory...");
        val result = launchpad.deploy(deployer.address, { value: grams("0.2") });
        if (result.waitForTrace() == null) {
            Assert.fail("Launchpad factory deployment did not confirm");
        }
    } else {
        println("Using existing launchpad factory at {}", launchpad.address);
    }

    if (!scripts.isContractDeployed(launchpad.address)) {
        Assert.fail("Launchpad factory deployment did not appear on the selected network");
    }

    println("Testnet DeDust mock factory: {}", dedustFactory.address);
    println("Testnet mock native vault: {}", nativeVaultAddress);
    println("Testnet launchpad factory: {}", launchpad.address);
}
