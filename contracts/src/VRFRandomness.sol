// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IRandomnessSource, IRandomnessConsumer} from "./IRandomness.sol";

/// Minimal Chainlink VRF v2.5 coordinator interface (subscription model).
interface IVRFCoordinatorV2Plus {
    struct RandomWordsRequest {
        bytes32 keyHash;
        uint256 subId;
        uint16 requestConfirmations;
        uint32 callbackGasLimit;
        uint32 numWords;
        bytes extraArgs;
    }

    function requestRandomWords(RandomWordsRequest calldata req) external returns (uint256 requestId);
}

interface IGroupRegistry {
    function isGroup(address) external view returns (bool);
}

/// @notice Routes consórcio draw requests to Chainlink VRF v2.5 and forwards the callback to the requesting group.
///         Add this contract as a consumer of the VRF subscription. Every group created by the registered
///         factory may request; the owner can also allow-list other consumers.
contract VRFRandomness is IRandomnessSource {
    bytes4 private constant EXTRA_ARGS_V1_TAG = 0x92fd1338; // bytes4(keccak256("VRF ExtraArgsV1"))

    IVRFCoordinatorV2Plus public immutable coordinator;
    bytes32 public immutable keyHash;
    uint256 public immutable subId;
    bool public immutable nativePayment; // true: subscription pays in ETH, false: in LINK
    uint32 public constant CALLBACK_GAS_LIMIT = 2_000_000;
    uint16 public constant REQUEST_CONFIRMATIONS = 3;

    address public immutable owner;
    IGroupRegistry public factory;
    mapping(address => bool) public allowedConsumer;
    mapping(uint256 => address) public consumerOf;

    event FactorySet(address factory);
    event ConsumerAllowed(address indexed consumer, bool allowed);
    event Requested(uint256 indexed requestId, address indexed consumer);
    event Forwarded(uint256 indexed requestId, address indexed consumer, bool ok);

    error OnlyCoordinator();
    error OnlyOwner();
    error NotAllowed();
    error FactoryAlreadySet();

    constructor(IVRFCoordinatorV2Plus coordinator_, bytes32 keyHash_, uint256 subId_, bool nativePayment_) {
        coordinator = coordinator_;
        keyHash = keyHash_;
        subId = subId_;
        nativePayment = nativePayment_;
        owner = msg.sender;
    }

    function setFactory(IGroupRegistry factory_) external {
        if (msg.sender != owner) revert OnlyOwner();
        if (address(factory) != address(0)) revert FactoryAlreadySet();
        factory = factory_;
        emit FactorySet(address(factory_));
    }

    function setAllowed(address consumer, bool allowed) external {
        if (msg.sender != owner) revert OnlyOwner();
        allowedConsumer[consumer] = allowed;
        emit ConsumerAllowed(consumer, allowed);
    }

    function canRequest(address consumer) public view returns (bool) {
        return allowedConsumer[consumer] || (address(factory) != address(0) && factory.isGroup(consumer));
    }

    function requestRandomness() external returns (uint256 requestId) {
        if (!canRequest(msg.sender)) revert NotAllowed();
        requestId = coordinator.requestRandomWords(
            IVRFCoordinatorV2Plus.RandomWordsRequest({
                keyHash: keyHash,
                subId: subId,
                requestConfirmations: REQUEST_CONFIRMATIONS,
                callbackGasLimit: CALLBACK_GAS_LIMIT,
                numWords: 1,
                extraArgs: abi.encodeWithSelector(EXTRA_ARGS_V1_TAG, nativePayment)
            })
        );
        consumerOf[requestId] = msg.sender;
        emit Requested(requestId, msg.sender);
    }

    /// @notice Called by the VRF coordinator. A failing consumer does not revert the coordinator's call;
    ///         the group can request again (ConsorcioGroup.retryDraw).
    function rawFulfillRandomWords(uint256 requestId, uint256[] calldata randomWords) external {
        if (msg.sender != address(coordinator)) revert OnlyCoordinator();
        address consumer = consumerOf[requestId];
        delete consumerOf[requestId];
        if (consumer == address(0)) return;
        (bool ok,) = consumer.call(abi.encodeCall(IRandomnessConsumer.fulfillRandomness, (requestId, randomWords[0])));
        emit Forwarded(requestId, consumer, ok);
    }
}
