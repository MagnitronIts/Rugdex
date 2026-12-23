tolk 1.5

import "@acton/io"
import "@acton/emulation/network"
import "@acton/emulation/scripts"
import "@acton/testing/assert"

fun main() {
    val deployer = scripts.wallet("rugdex-deploy");
    val message = createMessage({
        bounce: BounceMode.NoBounce,
        dest: deployer.address,
        value: grams("0.01"),
    });
    val result = net.send(deployer.address, message);

    if (result.waitForTrace() == null) {
        Assert.fail("Testnet wallet initialization transaction did not confirm");
    }

    println("Wallet self-transfer confirmed for {}", deployer.address);
}
