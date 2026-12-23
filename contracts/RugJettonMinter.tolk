tolk 1.5

import "@gen/RugJettonWallet.code"
import "common/constants"
import "common/errors"
import "common/messages"
import "common/utils"

contract RugJettonMinter {
    author: "RugDEX"
    version: "1.0.0"
    description: "TEP-74 / TEP-64 Jetton Minter with single-shot launch mint and graduation unlock"
    storage: RugMinterStorage
    incomingMessages: AllowedMinterMessage
}

type AllowedMinterMessage =
    | MintInitialSupply
    | MarkMinterGraduated
    | VerifyGraduatedTransfer
    | RequestWalletSync
    | BurnNotificationForMinter
    | RequestWalletAddress
    | TopUpGrams

fun RugMinterStorage.load(): RugMinterStorage {
    return RugMinterStorage.fromCell(contract.getData());
}

fun RugMinterStorage.save(self) {
    contract.setData(self.toCell());
}

fun onInternalMessage(in: InMessage) {
    val msg = lazy AllowedMinterMessage.fromSlice(in.body);

    match (msg) {
        MintInitialSupply => {
            var storage = lazy RugMinterStorage.load();
            assert (in.senderAddress == storage.factoryAddress) throw Errors.NotAuthorized;
            assert (!storage.mintedInitial) throw Errors.AlreadyInitialized;
            assert (msg.poolTokens + msg.escrowTokens == TOTAL_SUPPLY) throw Errors.InvalidAmount;
            assert (msg.poolAddress == storage.launchPoolAddress) throw Errors.NotAuthorized;

            storage.totalSupply = TOTAL_SUPPLY;
            storage.mintedInitial = true;
            storage.save();

            val walletCode = rugJettonWalletCompiledCode();
            val emptyFp = beginCell().storeBool(false).endCell().beginParse();

            val poolWalletDest = calcDeployedRugJettonWallet(
                msg.poolAddress,
                contract.getAddress(),
                storage.launchPoolAddress,
                walletCode,
            );
            val mintPoolMsg = createMessage({
                bounce: BounceMode.Only256BitsOfBody,
                dest: poolWalletDest,
                value: 150000000,
                body: InternalTransferStep {
                    queryId: msg.queryId,
                    jettonAmount: msg.poolTokens,
                    transferInitiator: null,
                    sendExcessesTo: null,
                    forwardTonAmount: 0,
                    forwardPayload: emptyFp,
                },
            });
            mintPoolMsg.send(SEND_MODE_PAY_FEES_SEPARATELY | SEND_MODE_BOUNCE_ON_ACTION_FAIL);

            val escrowWalletDest = calcDeployedRugJettonWallet(
                msg.escrowAddress,
                contract.getAddress(),
                storage.launchPoolAddress,
                walletCode,
            );
            val mintEscrowMsg = createMessage({
                bounce: BounceMode.Only256BitsOfBody,
                dest: escrowWalletDest,
                value: 150000000,
                body: InternalTransferStep {
                    queryId: msg.queryId,
                    jettonAmount: msg.escrowTokens,
                    transferInitiator: null,
                    sendExcessesTo: null,
                    forwardTonAmount: 0,
                    forwardPayload: emptyFp,
                },
            });
            mintEscrowMsg.send(SEND_MODE_PAY_FEES_SEPARATELY | SEND_MODE_BOUNCE_ON_ACTION_FAIL);
        }

        MarkMinterGraduated => {
            var storage = lazy RugMinterStorage.load();
            assert (in.senderAddress == storage.launchPoolAddress) throw Errors.NotAuthorized;
            storage.graduated = true;
            storage.save();
        }

        VerifyGraduatedTransfer => {
            val storage = lazy RugMinterStorage.load();
            val walletCode = rugJettonWalletCompiledCode();
            val expectedWallet = calcAddressOfRugJettonWallet(
                msg.walletOwner,
                contract.getAddress(),
                storage.launchPoolAddress,
                walletCode,
            );
            assert (in.senderAddress == expectedWallet) throw Errors.NotValidWallet;
            // Reverts and bounces back to wallet if not yet graduated
            assert (storage.graduated) throw Errors.TransfersLockedPreGraduation;

            val replyMsg = createMessage({
                bounce: BounceMode.NoBounce,
                dest: in.senderAddress,
                value: 0,
                body: GraduatedTransferConfirmed {
                    queryId: msg.queryId,
                    executeTransfer: msg.transferRequest,
                },
            });
            replyMsg.send(SEND_MODE_CARRY_ALL_REMAINING_MESSAGE_VALUE);
        }

        RequestWalletSync => {
            val storage = lazy RugMinterStorage.load();
            val walletCode = rugJettonWalletCompiledCode();
            val expectedWallet = calcAddressOfRugJettonWallet(
                msg.walletOwner,
                contract.getAddress(),
                storage.launchPoolAddress,
                walletCode,
            );
            assert (in.senderAddress == expectedWallet) throw Errors.NotValidWallet;
            assert (storage.graduated) throw Errors.NotGraduated;

            val replyMsg = createMessage({
                bounce: BounceMode.NoBounce,
                dest: in.senderAddress,
                value: 0,
                body: GraduatedTransferConfirmed {
                    queryId: msg.queryId,
                    executeTransfer: null,
                },
            });
            replyMsg.send(SEND_MODE_CARRY_ALL_REMAINING_MESSAGE_VALUE);
        }

        BurnNotificationForMinter => {
            var storage = lazy RugMinterStorage.load();
            assert (storage.graduated) throw Errors.BurnDisabledPreGraduation;
            val walletCode = rugJettonWalletCompiledCode();
            val expectedWallet = calcAddressOfRugJettonWallet(
                msg.burnInitiator,
                contract.getAddress(),
                storage.launchPoolAddress,
                walletCode,
            );
            assert (in.senderAddress == expectedWallet) throw Errors.NotValidWallet;
            storage.totalSupply -= msg.jettonAmount;
            storage.save();

            if (msg.sendExcessesTo != null) {
                val exMsg = createMessage({
                    bounce: BounceMode.NoBounce,
                    dest: msg.sendExcessesTo,
                    value: 0,
                    body: ReturnExcessesBack { queryId: msg.queryId },
                });
                exMsg.send(SEND_MODE_IGNORE_ERRORS | SEND_MODE_CARRY_ALL_REMAINING_MESSAGE_VALUE);

                val confirmMsg = createMessage({
                    bounce: BounceMode.NoBounce,
                    dest: msg.sendExcessesTo,
                    value: 10000000,
                    body: EscrowBurnConfirmed { queryId: msg.queryId },
                });
                confirmMsg.send(SEND_MODE_PAY_FEES_SEPARATELY);
            }
        }

        RequestWalletAddress => {
            val storage = lazy RugMinterStorage.load();
            val ownerAddr: Cell<address>? = msg.includeOwnerAddress
                ? msg.ownerAddress.toCell()
                : null;
            var walletAddr: address? = null;
            if (msg.ownerAddress.getWorkchain() == WORKCHAIN_BASE) {
                walletAddr = calcAddressOfRugJettonWallet(
                    msg.ownerAddress,
                    contract.getAddress(),
                    storage.launchPoolAddress,
                    rugJettonWalletCompiledCode(),
                );
            }
            val respMsg = createMessage({
                bounce: BounceMode.NoBounce,
                dest: in.senderAddress,
                value: 0,
                body: ResponseWalletAddress {
                    queryId: msg.queryId,
                    jettonWalletAddress: walletAddr,
                    ownerAddress: ownerAddr,
                },
            });
            respMsg.send(
                SEND_MODE_CARRY_ALL_REMAINING_MESSAGE_VALUE | SEND_MODE_BOUNCE_ON_ACTION_FAIL,
            );
        }

        TopUpGrams => {}

        else => throw 0xFFFF,
    }
}

struct JettonDataReply {
    totalSupply: int
    mintable: bool
    adminAddress: address?
    jettonContent: cell
    jettonWalletCode: cell
}

get fun get_jetton_data(): JettonDataReply {
    val storage = lazy RugMinterStorage.load();
    return {
        totalSupply: storage.totalSupply,
        mintable: !storage.mintedInitial,
        adminAddress: null,
        jettonContent: storage.metadata,
        jettonWalletCode: rugJettonWalletCompiledCode(),
    };
}

get fun get_wallet_address(ownerAddress: address): address {
    val storage = lazy RugMinterStorage.load();
    return calcAddressOfRugJettonWallet(
        ownerAddress,
        contract.getAddress(),
        storage.launchPoolAddress,
        rugJettonWalletCompiledCode(),
    );
}

get fun is_graduated(): bool {
    val storage = lazy RugMinterStorage.load();
    return storage.graduated;
}
