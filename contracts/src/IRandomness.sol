// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/// @notice Asynchronous randomness, shaped like Chainlink VRF: request now, callback later.
interface IRandomnessSource {
    /// @return requestId identifier passed back in the callback
    function requestRandomness() external returns (uint256 requestId);
}

interface IRandomnessConsumer {
    function fulfillRandomness(uint256 requestId, uint256 randomWord) external;
}
