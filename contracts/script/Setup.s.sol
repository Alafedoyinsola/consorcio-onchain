// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Script, console2} from "forge-std/Script.sol";

interface ICoordinator {
    function getSubscription(uint256 subId)
        external
        view
        returns (uint96 balance, uint96 nativeBalance, uint64 reqCount, address owner, address[] memory consumers);
    function addConsumer(uint256 subId, address consumer) external;
}

/// One signature for the post-deploy setup on Arbitrum Sepolia:
///  1. add the VRFRandomness contract as a consumer of the VRF subscription (if it isn't yet)
///  2. send a little test ETH to throwaway tester wallets so they can pay gas
///
/// Env: VRF_SUB_ID, RANDOMNESS, TESTERS (comma-separated), TESTER_ETH_WEI (default 0.001 ether)
contract Setup is Script {
    ICoordinator constant COORDINATOR = ICoordinator(0x5CE8D5A2BC84beb22a398CCA51996F7930313D61);

    function run() external {
        require(block.chainid == 421614, "not Arbitrum Sepolia");
        uint256 subId = vm.envUint("VRF_SUB_ID");
        address randomness = vm.envAddress("RANDOMNESS");
        address[] memory testers = vm.envAddress("TESTERS", ",");
        uint256 amount = vm.envOr("TESTER_ETH_WEI", uint256(0.001 ether));

        (,,,, address[] memory consumers) = COORDINATOR.getSubscription(subId);
        bool present;
        for (uint256 i; i < consumers.length; ++i) {
            if (consumers[i] == randomness) present = true;
        }

        vm.startBroadcast();
        if (!present) COORDINATOR.addConsumer(subId, randomness);
        for (uint256 i; i < testers.length; ++i) {
            if (testers[i].balance < amount) payable(testers[i]).transfer(amount);
        }
        vm.stopBroadcast();

        console2.log(present ? "consumer already present" : "consumer added", randomness);
        console2.log("testers funded:", testers.length);
    }
}
