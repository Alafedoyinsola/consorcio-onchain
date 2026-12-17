// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {ConsorcioFactory} from "../src/ConsorcioFactory.sol";
import {ConsorcioGroup} from "../src/ConsorcioGroup.sol";
import {DemoRandomness} from "../src/demo/DemoRandomness.sol";
import {MockUSDG} from "../src/demo/MockUSDG.sol";

contract ConsorcioGroupTest is Test {
    MockUSDG usdg;
    DemoRandomness rng;
    ConsorcioFactory factory;
    ConsorcioGroup g;

    address admin = makeAddr("administradora");
    address[] people;

    uint16 constant N = 4;
    uint256 constant INST = 1_000e6; // 1,000 USDG fund portion
    uint64 constant MONTH = 30 days;

    function setUp() public {
        usdg = new MockUSDG();
        rng = new DemoRandomness();
        factory = new ConsorcioFactory(usdg, rng);
        vm.prank(admin);
        // 15% admin fee, 2% reserve, exclude after 2 consecutive misses, 10% exit penalty
        g = ConsorcioGroup(factory.createGroup("Carro 0km", N, INST, 1500, 200, MONTH, 2, 1000));

        for (uint256 i; i < N; ++i) {
            address p = makeAddr(string.concat("membro", vm.toString(i)));
            people.push(p);
            usdg.faucet(p, 100_000e6);
            vm.prank(p);
            usdg.approve(address(g), type(uint256).max);
        }
    }

    function _joinAll() internal {
        for (uint256 i; i < N; ++i) {
            vm.prank(people[i]);
            g.join();
        }
    }

    function _payAll(uint256 skipMask) internal {
        for (uint256 i; i < N; ++i) {
            if (skipMask & (1 << i) != 0) continue;
            (,,,, uint16 remaining,,,,) = g.members(people[i]);
            if (g.paidFor(g.currentPeriod(), people[i]) || remaining == 0) continue;
            (bool excluded) = _excluded(people[i]);
            if (excluded) continue;
            vm.prank(people[i]);
            g.pay(1);
        }
    }

    function _excluded(address a) internal view returns (bool ex) {
        (, ex,,,,,,,) = g.members(a);
    }

    function _contemplation(address a) internal view returns (ConsorcioGroup.Contemplation c) {
        (,, c,,,,,,) = g.members(a);
    }

    function _assembly(uint256 word) internal {
        vm.warp(g.periodEnd(g.currentPeriod()));
        g.holdAssembly();
        if (g.status() == ConsorcioGroup.Status.AwaitingDraw) {
            vm.roll(block.number + 1);
            rng.fulfillWith(g.pendingRequestId(), word);
        }
    }

    // ------------------------------------------------------------------

    function test_installmentMath() public view {
        assertEq(g.creditValue(), 4_000e6);
        assertEq(g.installmentTotal(), 1_170e6); // 1000 + 150 + 20
    }

    function test_joinStartsGroupWhenFull() public {
        _joinAll();
        assertEq(uint8(g.status()), uint8(ConsorcioGroup.Status.Active));
        assertEq(g.fundBalance(), 4_000e6);
        assertEq(g.reserveBalance(), 80e6);
        assertEq(usdg.balanceOf(admin), 600e6);
        vm.expectRevert(abi.encodeWithSelector(ConsorcioGroup.WrongStatus.selector, 0, 1));
        g.join();
    }

    function test_cannotHoldAssemblyEarly() public {
        _joinAll();
        vm.expectRevert(ConsorcioGroup.PeriodNotOver.selector);
        g.holdAssembly();
    }

    function test_fullLifecycle_everyoneContemplatedOnce() public {
        _joinAll();
        for (uint256 p; p < N; ++p) {
            if (p > 0) _payAll(0);
            _assembly(uint256(keccak256(abi.encode(p))));
        }
        assertEq(uint8(g.status()), uint8(ConsorcioGroup.Status.Ended));
        assertEq(g.contemplatedCount(), N);
        for (uint256 i; i < N; ++i) {
            assertTrue(_contemplation(people[i]) == ConsorcioGroup.Contemplation.Draw);
            assertEq(g.creditOf(people[i]), 4_000e6);
        }
        assertEq(g.fundBalance(), 0);

        g.close();
        // Reserve (4 periods * 4 members * 20) split equally among the 4 good members.
        for (uint256 i; i < N; ++i) {
            assertEq(g.claimable(people[i]), 80e6);
        }
        // Contract holds exactly credits + claimables.
        assertEq(usdg.balanceOf(address(g)), g.creditsOutstanding() + 320e6);
    }

    function test_bidRefundedWhenFundShort() public {
        _joinAll();
        // Member 3 bids 2 installments in period 0 (already paid period 0 at join).
        vm.prank(people[3]);
        g.placeBid(2);
        // word=0 -> draw picks eligible[0] = people[0]
        _assembly(0);
        assertTrue(_contemplation(people[0]) == ConsorcioGroup.Contemplation.Draw);
        // fund after draw = 0, bid adds 2,000 < 4,000 -> bid loses, refunded
        assertTrue(_contemplation(people[3]) == ConsorcioGroup.Contemplation.None);
        assertEq(g.claimable(people[3]), 2 * 1_170e6);
        assertEq(g.bidEscrow(), 0);

        // Period 1: everyone pays (4,000 in fund). Member 3 bids all 3 remaining.
        _payAll(0);
        vm.prank(people[3]);
        g.placeBid(2);
        vm.prank(people[2]);
        g.placeBid(1);
        _assembly(1); // draw among people[1..3] -> index 1 -> people[2]
        assertTrue(_contemplation(people[2]) == ConsorcioGroup.Contemplation.Draw);
        // fund 0 + 2,000 < 4,000: bid still loses
        assertTrue(_contemplation(people[3]) == ConsorcioGroup.Contemplation.None);
    }

    function test_bidContemplatesSecondMemberWithExtraFunds() public {
        _joinAll();
        // Period 0: one member prepays 3 installments -> fund = 4,000 + 3,000.
        vm.prank(people[1]);
        g.pay(3);
        // Member 2 bids 1 installment -> fund after draw 3,000 + 1,000 = 4,000 -> bid wins.
        vm.prank(people[2]);
        g.placeBid(1);
        _assembly(0); // draw picks people[0]
        assertTrue(_contemplation(people[0]) == ConsorcioGroup.Contemplation.Draw);
        assertTrue(_contemplation(people[2]) == ConsorcioGroup.Contemplation.Bid);
        (,,,, uint16 remaining,,,,) = g.members(people[2]);
        assertEq(remaining, 2); // 4 - 1 (join) - 1 (bid)
        assertEq(g.fundBalance(), 0);
        assertEq(g.contemplatedCount(), 2);
    }

    function test_drawWinnerBidIsRefunded() public {
        _joinAll();
        vm.prank(people[0]);
        g.placeBid(1);
        _assembly(0); // people[0] wins by draw
        assertTrue(_contemplation(people[0]) == ConsorcioGroup.Contemplation.Draw);
        assertEq(g.claimable(people[0]), 1_170e6);
        vm.prank(people[0]);
        g.withdraw();
        assertEq(g.claimable(people[0]), 0);
    }

    function test_nonContemplatedMemberExcludedAfterMisses() public {
        _joinAll();
        _assembly(0); // people[0] contemplated
        // people[3] stops paying for 3 periods (maxMissed = 2 -> excluded on 3rd miss)
        for (uint256 i; i < 3; ++i) {
            _payAll(1 << 3);
            _assembly(0);
        }
        assertTrue(_excluded(people[3]));
        assertFalse(g.isEligibleForDraw(people[3]));
        assertTrue(_contemplation(people[3]) == ConsorcioGroup.Contemplation.None);
    }

    function test_twoMissesDoNotExclude() public {
        _joinAll();
        _assembly(0);
        _payAll(1 << 3);
        _assembly(0);
        _payAll(1 << 3);
        _assembly(0); // 2 misses: still in
        assertFalse(_excluded(people[3]));
        // Third assembly would end the group (N=4), so exclusion is checked in the test above.
    }

    function test_reserveCoversContemplatedDefaulter() public {
        // Large reserve fee so the reserve can cover a full installment in period 1.
        vm.prank(admin);
        ConsorcioGroup h = ConsorcioGroup(factory.createGroup("Reserva alta", N, INST, 1000, 3000, MONTH, 2, 1000));
        for (uint256 i; i < N; ++i) {
            vm.startPrank(people[i]);
            usdg.approve(address(h), type(uint256).max);
            h.join();
            vm.stopPrank();
        }
        assertEq(h.reserveBalance(), 1_200e6);
        vm.warp(h.periodEnd(0));
        h.holdAssembly();
        vm.roll(block.number + 1);
        rng.fulfillWith(h.pendingRequestId(), 0); // people[0] contemplated

        // people[0] skips period 1; the reserve covers the fund portion.
        for (uint256 i = 1; i < N; ++i) {
            vm.prank(people[i]);
            h.pay(1);
        }
        vm.warp(h.periodEnd(1));
        h.holdAssembly();
        (,,,, uint16 remaining,,,, uint256 arrears) = h.members(people[0]);
        assertEq(arrears, h.installmentTotal());
        assertEq(remaining, 2);
        assertEq(h.reserveBalance(), 1_200e6 + 3 * 300e6 - 1_000e6);
        assertEq(h.fundBalance(), 4_000e6);

        uint256 adminBefore = usdg.balanceOf(admin);
        vm.prank(people[0]);
        usdg.approve(address(h), type(uint256).max);
        vm.prank(people[0]);
        h.payArrears();
        (,,,,,,,, arrears) = h.members(people[0]);
        assertEq(arrears, 0);
        assertEq(usdg.balanceOf(admin) - adminBefore, 100e6);
        assertEq(h.reserveBalance(), 1_200e6 + 3 * 300e6 - 1_000e6 + 1_300e6);
    }

    function test_creditRelease_adminOrQuitado() public {
        _joinAll();
        _assembly(0); // people[0]
        address dealer = makeAddr("concessionaria");

        vm.prank(people[0]);
        vm.expectRevert(ConsorcioGroup.NotAuthorized.selector);
        g.releaseCredit(people[0], people[0]);

        vm.prank(admin);
        g.releaseCredit(people[0], dealer);
        assertEq(usdg.balanceOf(dealer), 4_000e6);
        assertEq(g.creditsOutstanding(), 0);

        // A member who prepays everything can self-release.
        _payAll(0);
        vm.prank(people[1]);
        g.pay(2); // remaining for people[1] now 0
        _assembly(0); // draw among eligible -> people[1] first eligible
        assertTrue(_contemplation(people[1]) == ConsorcioGroup.Contemplation.Draw);
        vm.prank(people[1]);
        g.releaseCredit(people[1], people[1]);
    }

    function test_closeRefundsExcludedWithPenalty() public {
        _joinAll();
        _assembly(0); // people[0] contemplated
        for (uint256 i; i < 3; ++i) {
            _payAll(1 << 3);
            _assembly(0);
        }
        assertTrue(_excluded(people[3]));
        assertEq(uint8(g.status()), uint8(ConsorcioGroup.Status.Ended));
        g.close();
        // people[3] paid 1 installment (1,000 fund) -> refund 900
        assertGe(g.claimable(people[3]), 900e6);
    }

    /// Money is conserved: contract balance always equals its internal ledger.
    function testFuzz_conservation(uint256 seed, uint8 skipMask) public {
        _joinAll();
        for (uint256 p; p < N; ++p) {
            if (p > 0) _payAll(skipMask & 0x0f);
            // random member bids 1 if allowed
            address b = people[uint256(keccak256(abi.encode(seed, p))) % N];
            if (g.isEligibleForDraw(b)) {
                (,,,, uint16 rem,,,,) = g.members(b);
                if (rem > 0) {
                    vm.prank(b);
                    g.placeBid(1);
                }
            }
            _assembly(uint256(keccak256(abi.encode(seed, p, "w"))));
            _checkLedger();
        }
        g.close();
        _checkLedger();
    }

    function _checkLedger() internal view {
        uint256 claims;
        for (uint256 i; i < N; ++i) {
            claims += g.claimable(people[i]);
        }
        claims += g.claimable(admin);
        assertEq(
            usdg.balanceOf(address(g)),
            g.fundBalance() + g.reserveBalance() + g.bidEscrow() + g.creditsOutstanding() + claims,
            "ledger mismatch"
        );
    }
}
