tolk 1.5

import "@gen/DeDustLpWalletMock.code"
import "../common/constants"
import "../common/dedust_utils"
import "../common/errors"
import "../common/messages"

contract DeDustPoolMock {
    author: "RugDEX"
    version: "1.0.0"
    description: "Mock DeDust v2 Volatile Pool"
    storage: DeDustPoolStorage
    incomingMessages: AllowedDeDustPoolMessage
}

type AllowedDeDustPoolMessage =
    | InitDeDustPool
    | DeDustPoolDeposit
    | TopUpGrams

fun DeDustPoolStorage.load(): DeDustPoolStorage {
    return DeDustPoolStorage.fromCell(contract.getData());
}

fun DeDustPoolStorage.save(self) {
    contract.setData(self.toCell());
}

fun intSqrt(n: int): int {
    if (n <= 0) {
        return 0;
    }
    var x = n;
    var y = (x + 1) / 2;
    while (y < x) {
        x = y;
        y = (x + n / x) / 2;
    }
    return x;
}

fun onInternalMessage(in: InMessage) {
    val msg = lazy AllowedDeDustPoolMessage.fromSlice(in.body);

    match (msg) {
        InitDeDustPool => {
            var storage = lazy DeDustPoolStorage.load();
            assert (in.senderAddress == storage.factoryAddress) throw Errors.NotAuthorized;
            var res = DeDustPoolReserves.fromCell(storage.reserves);
            res.depositCode = msg.depositCode;
            storage.reserves = res.toCell();
            storage.save();
        }

        DeDustPoolDeposit => {
            var storage = lazy DeDustPoolStorage.load();
            var res = DeDustPoolReserves.fromCell(storage.reserves);
            if (res.depositCode != null) {
                val expectedDep = calcDeployedDeDustDeposit(
                    storage.factoryAddress,
                    msg.owner,
                    {
                        poolType: storage.poolType,
                        asset0: storage.asset0,
                        asset1: storage.asset1,
                    },
                    res.depositCode!,
                ).calculateAddress();
                assert (in.senderAddress == expectedDep) throw Errors.InvalidDeDustSender;
            }

            assert (msg.amount0 > 0 && msg.amount1 > 0) throw Errors.InvalidAmount;

            var lpAmount: coins = 0;
            if (res.totalSupply == 0) {
                lpAmount = intSqrt((msg.amount0 as int) * (msg.amount1 as int)) as coins;
            } else {
                val lp0 = ((msg.amount0 as int) * (res.totalSupply as int)) / (res.reserve0 as int);
                val lp1 = ((msg.amount1 as int) * (res.totalSupply as int)) / (res.reserve1 as int);
                lpAmount = min(lp0, lp1) as coins;
            }
            assert (lpAmount > 0 && lpAmount >= msg.minLpAmount) throw Errors.SlippageExceeded;

            res.reserve0 += msg.amount0;
            res.reserve1 += msg.amount1;
            res.totalSupply += lpAmount;
            storage.reserves = res.toCell();
            storage.save();

            val lpWalletDeploy = calcDeployedDeDustLpWallet(
                msg.owner,
                contract.getAddress(),
                deDustLpWalletMockCompiledCode(),
            );
            val fp = msg.fulfillPayload != null
                ? beginCell().storeBool(true).storeRef(msg.fulfillPayload!).endCell().beginParse()
                : beginCell().storeBool(false).endCell().beginParse();

            createMessage({
                bounce: BounceMode.NoBounce,
                dest: lpWalletDeploy,
                value: 180000000,
                body: InternalTransferStep {
                    queryId: msg.queryId,
                    jettonAmount: lpAmount,
                    transferInitiator: null,
                    sendExcessesTo: msg.owner,
                    forwardTonAmount: 100000000,
                    forwardPayload: fp,
                },
            }).send(SEND_MODE_PAY_FEES_SEPARATELY);
        }

        TopUpGrams => {}

        else => throw 0xFFFF,
    }
}

get fun get_reserves(): (coins, coins) {
    val storage = lazy DeDustPoolStorage.load();
    val res = DeDustPoolReserves.fromCell(storage.reserves);
    return (res.reserve0, res.reserve1);
}

get fun get_assets(): (DeDustAsset, DeDustAsset) {
    val storage = lazy DeDustPoolStorage.load();
    return (storage.asset0, storage.asset1);
}

get fun get_wallet_address(ownerAddress: address): address {
    return calcDeployedDeDustLpWallet(
        ownerAddress,
        contract.getAddress(),
        deDustLpWalletMockCompiledCode(),
    ).calculateAddress();
}
