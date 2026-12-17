// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ConsorcioGroup} from "./ConsorcioGroup.sol";
import {IRandomnessSource} from "./IRandomness.sol";

/// @notice Deploys consórcio groups. Whoever creates a group is its administrator (administradora).
contract ConsorcioFactory {
    IERC20 public immutable token;
    IRandomnessSource public immutable randomness;
    address[] internal _groups;
    mapping(address => bool) public isGroup;

    event GroupCreated(address indexed group, address indexed administrator, string name);

    constructor(IERC20 token_, IRandomnessSource randomness_) {
        token = token_;
        randomness = randomness_;
    }

    function createGroup(
        string calldata name,
        uint16 memberCount,
        uint256 installment,
        uint16 adminFeeBps,
        uint16 reserveFeeBps,
        uint64 periodDuration,
        uint8 maxMissed,
        uint16 exitPenaltyBps
    ) external returns (address group) {
        ConsorcioGroup g = new ConsorcioGroup(
            ConsorcioGroup.Config({
                name: name,
                token: token,
                administrator: msg.sender,
                randomness: randomness,
                memberCount: memberCount,
                installment: installment,
                adminFeeBps: adminFeeBps,
                reserveFeeBps: reserveFeeBps,
                periodDuration: periodDuration,
                maxMissed: maxMissed,
                exitPenaltyBps: exitPenaltyBps
            })
        );
        group = address(g);
        _groups.push(group);
        isGroup[group] = true;
        emit GroupCreated(group, msg.sender, name);
    }

    function allGroups() external view returns (address[] memory) {
        return _groups;
    }

    function groupCount() external view returns (uint256) {
        return _groups.length;
    }
}
