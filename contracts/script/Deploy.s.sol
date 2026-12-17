// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Script, console2} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ConsorcioFactory} from "../src/ConsorcioFactory.sol";
import {IRandomnessSource} from "../src/IRandomness.sol";
import {DemoRandomness} from "../src/demo/DemoRandomness.sol";
import {MockUSDG} from "../src/demo/MockUSDG.sol";

/// Demo deployment: MockUSDG + DemoRandomness + factory + one sample group.
/// Env: PERIOD_SECONDS (default 120 for live demos).
contract Deploy is Script {
    function run() external {
        uint64 period = uint64(vm.envOr("PERIOD_SECONDS", uint256(120)));
        vm.startBroadcast();
        MockUSDG usdg = new MockUSDG();
        DemoRandomness rng = new DemoRandomness();
        ConsorcioFactory factory = new ConsorcioFactory(IERC20(address(usdg)), IRandomnessSource(address(rng)));
        // Sample: 6 quotas, 500 USDG/month fund portion -> 3,000 USDG credit; 12% admin, 2% reserve.
        address sample = factory.createGroup("Moto 0km - Grupo 001", 6, 500e6, 1200, 200, period, 2, 1000);
        vm.stopBroadcast();

        console2.log("USDG", address(usdg));
        console2.log("RANDOMNESS", address(rng));
        console2.log("FACTORY", address(factory));
        console2.log("SAMPLE_GROUP", sample);
    }
}
