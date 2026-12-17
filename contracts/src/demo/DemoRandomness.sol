// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IRandomnessSource, IRandomnessConsumer} from "../IRandomness.sol";

/// @notice DEMO ONLY. Not secure randomness: whoever calls fulfill() picks the block.
///         Same request/callback shape as Chainlink VRF so it can be swapped for VRFRandomness.
contract DemoRandomness is IRandomnessSource {
    struct Request {
        address consumer;
        bool fulfilled;
    }

    uint256 public nextId = 1;
    mapping(uint256 => Request) public requests;

    event Requested(uint256 indexed requestId, address indexed consumer);
    event Fulfilled(uint256 indexed requestId, uint256 randomWord);

    function requestRandomness() external returns (uint256 requestId) {
        requestId = nextId++;
        requests[requestId] = Request({consumer: msg.sender, fulfilled: false});
        emit Requested(requestId, msg.sender);
    }

    /// @notice Anyone can trigger the callback, in a later block than the request.
    function fulfill(uint256 requestId) external {
        Request storage r = requests[requestId];
        require(r.consumer != address(0) && !r.fulfilled, "bad request");
        r.fulfilled = true;
        uint256 word = uint256(keccak256(abi.encode(blockhash(block.number - 1), requestId, r.consumer, block.timestamp)));
        emit Fulfilled(requestId, word);
        IRandomnessConsumer(r.consumer).fulfillRandomness(requestId, word);
    }

    /// @notice Tests use this to force a known word.
    function fulfillWith(uint256 requestId, uint256 word) external {
        Request storage r = requests[requestId];
        require(r.consumer != address(0) && !r.fulfilled, "bad request");
        r.fulfilled = true;
        emit Fulfilled(requestId, word);
        IRandomnessConsumer(r.consumer).fulfillRandomness(requestId, word);
    }
}
