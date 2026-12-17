// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Script, console2} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ConsorcioFactory} from "../src/ConsorcioFactory.sol";
import {IRandomnessSource} from "../src/IRandomness.sol";
import {VRFRandomness, IVRFCoordinatorV2Plus, IGroupRegistry} from "../src/VRFRandomness.sol";
import {MockUSDG} from "../src/demo/MockUSDG.sol";

/// Arbitrum Sepolia deployment with Chainlink VRF v2.5.
///
/// Env:
///   VRF_SUB_ID      required: your subscription id from vrf.chain.link (Arbitrum Sepolia)
///   VRF_NATIVE      optional, default true: subscription pays in Sepolia ETH (false = LINK)
///   USDG_ADDRESS    optional: use an existing token instead of deploying MockUSDG
///   PERIOD_SECONDS  optional, default 300: length of one "month" for the sample group
///
/// Writes ../web/public/deployment.sepolia.json for the web app.
contract DeploySepolia is Script {
    // https://docs.chain.link/vrf/v2-5/supported-networks (Arbitrum Sepolia)
    address constant COORDINATOR = 0x5CE8D5A2BC84beb22a398CCA51996F7930313D61;
    bytes32 constant KEY_HASH = 0x1770bdc7eec7771f7ba4ffd640f34260d7f095b79c92d34a5b2551d6f6cfd2be;

    function run() external {
        require(block.chainid == 421614, "not Arbitrum Sepolia");
        uint256 subId = vm.envUint("VRF_SUB_ID");
        bool native = vm.envOr("VRF_NATIVE", true);
        address token = vm.envOr("USDG_ADDRESS", address(0));
        uint64 period = uint64(vm.envOr("PERIOD_SECONDS", uint256(300)));

        vm.startBroadcast();
        if (token == address(0)) token = address(new MockUSDG());
        VRFRandomness vrf = new VRFRandomness(IVRFCoordinatorV2Plus(COORDINATOR), KEY_HASH, subId, native);
        ConsorcioFactory factory = new ConsorcioFactory(IERC20(token), IRandomnessSource(address(vrf)));
        vrf.setFactory(IGroupRegistry(address(factory)));
        address sample = factory.createGroup("Moto 0km - Grupo 001", 4, 500e6, 1200, 200, period, 2, 1000);
        vm.stopBroadcast();

        console2.log("USDG", token);
        console2.log("RANDOMNESS", address(vrf));
        console2.log("FACTORY", address(factory));
        console2.log("SAMPLE_GROUP", sample);
        console2.log("NEXT: add RANDOMNESS as a consumer of subscription", subId, "at vrf.chain.link");

        string memory j = "dep";
        vm.serializeUint(j, "chainId", 421614);
        vm.serializeString(j, "rpc", "https://sepolia-rollup.arbitrum.io/rpc");
        vm.serializeString(j, "mode", "wallet");
        vm.serializeString(j, "explorer", "https://sepolia.arbiscan.io");
        vm.serializeAddress(j, "usdg", token);
        vm.serializeAddress(j, "randomness", address(vrf));
        vm.serializeAddress(j, "factory", address(factory));
        string memory out = vm.serializeAddress(j, "sampleGroup", sample);
        vm.writeJson(out, "../web/public/deployment.sepolia.json");
    }
}
