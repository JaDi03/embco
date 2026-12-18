// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {DecisionVerifier, IShopFactory} from "../src/DecisionVerifier.sol";
import {JournalAnchor} from "../src/JournalAnchor.sol";

/// @notice Deploys DecisionVerifier on Arc (mainnet or testnet) over that chain's JournalAnchor and
///         ShopPayablesFactory. It has no owner and no state: the deployer controls nothing.
///         Deploy JournalAnchor and the factory first and pass their addresses:
///
///     JOURNAL_ANCHOR=<address> SHOP_FACTORY=<address> arc-forge script \
///         script/DeployDecisionVerifier.s.sol --network arc --rpc-url <arc_mainnet|arc_testnet> \
///         --broadcast --account <keystore-name>
contract DeployDecisionVerifier is Script {
    function run() external returns (DecisionVerifier verifier) {
        if (block.chainid != 5042 && block.chainid != 5042002) revert("not an Arc chain");
        JournalAnchor journalAnchor = JournalAnchor(vm.envAddress("JOURNAL_ANCHOR"));
        if (address(journalAnchor).code.length == 0) revert("JOURNAL_ANCHOR has no code on this chain");
        IShopFactory factory = IShopFactory(vm.envAddress("SHOP_FACTORY"));
        if (address(factory).code.length == 0) revert("SHOP_FACTORY has no code on this chain");
        // reverts on a JournalAnchor without consistency proofs, and on any other kind of contract
        journalAnchor.MAX_GROWTH();
        factory.shopsOf(address(0));
        console.log("JournalAnchor:", address(journalAnchor));
        console.log("Shop factory:", address(factory));
        vm.startBroadcast();
        verifier = new DecisionVerifier(journalAnchor, factory);
        vm.stopBroadcast();
        console.log("DecisionVerifier:", address(verifier));
    }
}
