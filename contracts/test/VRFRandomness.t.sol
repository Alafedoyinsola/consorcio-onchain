// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ConsorcioFactory} from "../src/ConsorcioFactory.sol";
import {ConsorcioGroup} from "../src/ConsorcioGroup.sol";
import {VRFRandomness, IVRFCoordinatorV2Plus, IGroupRegistry} from "../src/VRFRandomness.sol";
import {IRandomnessSource} from "../src/IRandomness.sol";
import {MockUSDG} from "../src/demo/MockUSDG.sol";

/// Stand-in coordinator: records requests and lets the test deliver words.
contract MockCoordinator is IVRFCoordinatorV2Plus {
    uint256 public next = 100;
    RandomWordsRequest public last;
    mapping(uint256 => address) public requester;

    function requestRandomWords(RandomWordsRequest calldata req) external returns (uint256 id) {
        id = next++;
        last = req;
        requester[id] = msg.sender;
    }

    function deliver(uint256 id, uint256 word) external {
        uint256[] memory words = new uint256[](1);
        words[0] = word;
        VRFRandomness(requester[id]).rawFulfillRandomWords(id, words);
    }
}

contract VRFRandomnessTest is Test {
    MockCoordinator coord;
    VRFRandomness vrf;
    ConsorcioFactory factory;
    MockUSDG usdg;
    ConsorcioGroup g;
    address[] people;

    function setUp() public {
        coord = new MockCoordinator();
        vrf = new VRFRandomness(coord, bytes32(uint256(1)), 42, true);
        usdg = new MockUSDG();
        factory = new ConsorcioFactory(IERC20(address(usdg)), IRandomnessSource(address(vrf)));
        vrf.setFactory(IGroupRegistry(address(factory)));
        g = ConsorcioGroup(factory.createGroup("VRF", 3, 100e6, 1000, 200, 1 days, 2, 1000));
        for (uint256 i; i < 3; ++i) {
            address p = makeAddr(string.concat("p", vm.toString(i)));
            people.push(p);
            usdg.faucet(p, 10_000e6);
            vm.startPrank(p);
            usdg.approve(address(g), type(uint256).max);
            g.join();
            vm.stopPrank();
        }
    }

    function test_extraArgsSelector() public pure {
        assertEq(bytes4(keccak256("VRF ExtraArgsV1")), bytes4(0x92fd1338));
    }

    function test_requestShape() public {
        vm.warp(g.periodEnd(0));
        g.holdAssembly();
        (bytes32 keyHash, uint256 subId, uint16 conf, uint32 gas, uint32 n, bytes memory extra) = coord.last();
        assertEq(keyHash, bytes32(uint256(1)));
        assertEq(subId, 42);
        assertEq(conf, 3);
        assertEq(gas, 2_000_000);
        assertEq(n, 1);
        assertEq(extra, abi.encodeWithSelector(bytes4(0x92fd1338), true));
    }

    function test_endToEndDraw() public {
        vm.warp(g.periodEnd(0));
        g.holdAssembly();
        coord.deliver(g.pendingRequestId(), 1); // index 1
        (,, ConsorcioGroup.Contemplation c,,,,,,) = g.members(people[1]);
        assertTrue(c == ConsorcioGroup.Contemplation.Draw);
        assertEq(g.currentPeriod(), 1);
    }

    function test_rejectsUnknownConsumer() public {
        vm.expectRevert(VRFRandomness.NotAllowed.selector);
        vrf.requestRandomness();
    }

    function test_onlyCoordinatorCanFulfill() public {
        uint256[] memory w = new uint256[](1);
        vm.expectRevert(VRFRandomness.OnlyCoordinator.selector);
        vrf.rawFulfillRandomWords(1, w);
    }

    function test_staleCallbackDoesNotRevertAndRetryWorks() public {
        vm.warp(g.periodEnd(0));
        g.holdAssembly();
        uint256 first = g.pendingRequestId();

        vm.expectRevert(ConsorcioGroup.PeriodNotOver.selector);
        g.retryDraw();

        vm.warp(block.timestamp + 1 hours);
        g.retryDraw();
        uint256 second = g.pendingRequestId();
        assertTrue(second != first);

        coord.deliver(first, 7); // stale: group rejects it, coordinator call still succeeds
        assertEq(uint8(g.status()), uint8(ConsorcioGroup.Status.AwaitingDraw));
        coord.deliver(second, 0);
        assertEq(uint8(g.status()), uint8(ConsorcioGroup.Status.Active));
        assertEq(g.contemplatedCount(), 1);
    }
}

/// Runs against the real Arbitrum Sepolia VRF v2.5 coordinator on a fork.
/// RUN_FORK=true forge test --match-contract VRFForkTest
contract VRFForkTest is Test {
    address constant COORDINATOR = 0x5CE8D5A2BC84beb22a398CCA51996F7930313D61;
    bytes32 constant KEY_HASH = 0x1770bdc7eec7771f7ba4ffd640f34260d7f095b79c92d34a5b2551d6f6cfd2be;

    function test_fork_realCoordinatorAcceptsRequest() public {
        if (!vm.envOr("RUN_FORK", false)) return;
        vm.createSelectFork(vm.envOr("ARB_SEPOLIA_RPC", string("https://sepolia-rollup.arbitrum.io/rpc")));

        // Fresh subscription owned by this test contract.
        (bool ok, bytes memory ret) = COORDINATOR.call(abi.encodeWithSignature("createSubscription()"));
        require(ok, "createSubscription");
        uint256 subId = abi.decode(ret, (uint256));

        VRFRandomness vrf = new VRFRandomness(IVRFCoordinatorV2Plus(COORDINATOR), KEY_HASH, subId, true);
        (ok,) = COORDINATOR.call(abi.encodeWithSignature("addConsumer(uint256,address)", subId, address(vrf)));
        require(ok, "addConsumer");
        vrf.setAllowed(address(this), true);

        // If the struct or extraArgs encoding were wrong, the real coordinator would revert here.
        uint256 id = vrf.requestRandomness();
        assertGt(id, 0);
        assertEq(vrf.consumerOf(id), address(this));

        // Coordinator delivers: callback reaches us.
        uint256[] memory words = new uint256[](1);
        words[0] = 12345;
        vm.prank(COORDINATOR);
        vrf.rawFulfillRandomWords(id, words);
        assertEq(received, 12345);
    }

    uint256 received;

    function fulfillRandomness(uint256, uint256 word) external {
        received = word;
    }
}
