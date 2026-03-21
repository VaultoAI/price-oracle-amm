// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IPoolManager} from "@v4-core/interfaces/IPoolManager.sol";
import {Hooks} from "@v4-core/libraries/Hooks.sol";

import {PriceOracleHook} from "./PriceOracleHook.sol";
import {IPriceOracle} from "../interfaces/IPriceOracle.sol";

/**
 * @title HookDeployer
 * @notice Helper contract for deploying PriceOracleHook with the correct address prefix
 * @dev V4 hooks must have specific bits set in their address to enable callbacks.
 *      This deployer uses CREATE2 with salt mining to achieve the required address bits.
 *
 *      Required hook flags for PriceOracleHook:
 *      - BEFORE_SWAP_FLAG (bit 7): 0x80
 *      - AFTER_SWAP_FLAG (bit 6): 0x40
 *      - BEFORE_SWAP_RETURNS_DELTA_FLAG (bit 3): 0x08
 *      Combined: 0xC8 (bits 3, 6, 7 set)
 */
contract HookDeployer {
    /// @notice The required hook flags for PriceOracleHook
    /// @dev BEFORE_SWAP (1<<7) | AFTER_SWAP (1<<6) | BEFORE_SWAP_RETURNS_DELTA (1<<3)
    uint160 public constant REQUIRED_FLAGS =
        Hooks.BEFORE_SWAP_FLAG |
        Hooks.AFTER_SWAP_FLAG |
        Hooks.BEFORE_SWAP_RETURNS_DELTA_FLAG;

    /// @notice Mask for checking the lowest 14 bits (all hook flags)
    uint160 public constant FLAG_MASK = Hooks.ALL_HOOK_MASK;

    /// @notice Event emitted when a hook is deployed
    event HookDeployed(address indexed hook, bytes32 salt, address deployer);

    /// @notice Error when no valid salt is found within iterations
    error NoValidSaltFound();

    /// @notice Error when salt produces wrong address
    error InvalidHookAddress(address computed, address required);

    /**
     * @notice Compute the CREATE2 address for a hook deployment
     * @param salt The deployment salt
     * @param poolManager The V4 PoolManager address
     * @param priceOracle The price oracle address
     * @param hookOwner The owner address for the deployed hook
     * @return The computed address
     */
    function computeAddress(
        bytes32 salt,
        IPoolManager poolManager,
        IPriceOracle priceOracle,
        address hookOwner
    ) public view returns (address) {
        bytes memory bytecode = _getCreationBytecode(poolManager, priceOracle, hookOwner);
        bytes32 hash = keccak256(
            abi.encodePacked(
                bytes1(0xff),
                address(this),
                salt,
                keccak256(bytecode)
            )
        );
        return address(uint160(uint256(hash)));
    }

    /**
     * @notice Find a valid salt that produces an address with required hook flags
     * @param poolManager The V4 PoolManager address
     * @param priceOracle The price oracle address
     * @param hookOwner The owner address for the deployed hook
     * @param startSalt Starting salt for the search
     * @param maxIterations Maximum number of salts to try
     * @return salt The valid salt
     * @return hookAddress The resulting hook address
     */
    function findValidSalt(
        IPoolManager poolManager,
        IPriceOracle priceOracle,
        address hookOwner,
        bytes32 startSalt,
        uint256 maxIterations
    ) public view returns (bytes32 salt, address hookAddress) {
        bytes memory bytecode = _getCreationBytecode(poolManager, priceOracle, hookOwner);
        bytes32 bytecodeHash = keccak256(bytecode);

        uint256 startValue = uint256(startSalt);

        for (uint256 i = 0; i < maxIterations; i++) {
            salt = bytes32(startValue + i);
            bytes32 hash = keccak256(
                abi.encodePacked(
                    bytes1(0xff),
                    address(this),
                    salt,
                    bytecodeHash
                )
            );
            hookAddress = address(uint160(uint256(hash)));

            // Check if the address has the required flags
            if (_hasRequiredFlags(hookAddress)) {
                return (salt, hookAddress);
            }
        }

        revert NoValidSaltFound();
    }

    /**
     * @notice Deploy a PriceOracleHook with the given salt
     * @param salt The deployment salt (should be found via findValidSalt)
     * @param poolManager The V4 PoolManager address
     * @param priceOracle The price oracle address
     * @param hookOwner The owner address for the deployed hook
     * @return hook The deployed hook address
     */
    function deployHook(
        bytes32 salt,
        IPoolManager poolManager,
        IPriceOracle priceOracle,
        address hookOwner
    ) external returns (address hook) {
        // Verify the salt produces a valid address
        address computed = computeAddress(salt, poolManager, priceOracle, hookOwner);
        if (!_hasRequiredFlags(computed)) {
            revert InvalidHookAddress(computed, address(0));
        }

        // Deploy with CREATE2
        bytes memory bytecode = _getCreationBytecode(poolManager, priceOracle, hookOwner);
        assembly {
            hook := create2(0, add(bytecode, 0x20), mload(bytecode), salt)
        }

        require(hook != address(0), "Create2 failed");
        require(hook == computed, "Address mismatch");

        emit HookDeployed(hook, salt, msg.sender);
    }

    /**
     * @notice Check if an address has the required hook flags and valid flag combinations
     * @param hookAddress The address to check
     * @return True if the address has all required flags and no invalid combinations
     * @dev V4 requires that if a "returns delta" flag is set, the corresponding action flag must also be set
     */
    function _hasRequiredFlags(address hookAddress) internal pure returns (bool) {
        uint160 addressFlags = uint160(hookAddress) & FLAG_MASK;

        // 1. Must have all required flags
        if ((addressFlags & REQUIRED_FLAGS) != REQUIRED_FLAGS) return false;

        // 2. Must not have invalid "returns delta" combinations
        // V4 requires: if a "returns delta" flag is set, the corresponding action flag MUST also be set

        // If AFTER_ADD_LIQUIDITY_RETURNS_DELTA (bit 1) is set, AFTER_ADD_LIQUIDITY (bit 10) must be set
        uint160 AFTER_ADD_LIQUIDITY_FLAG = 1 << 10;
        uint160 AFTER_ADD_LIQUIDITY_RETURNS_DELTA = 1 << 1;
        if ((addressFlags & AFTER_ADD_LIQUIDITY_RETURNS_DELTA) != 0 &&
            (addressFlags & AFTER_ADD_LIQUIDITY_FLAG) == 0) return false;

        // If AFTER_SWAP_RETURNS_DELTA (bit 2) is set, AFTER_SWAP (bit 6) must be set
        uint160 AFTER_SWAP_RETURNS_DELTA = 1 << 2;
        if ((addressFlags & AFTER_SWAP_RETURNS_DELTA) != 0 &&
            (addressFlags & Hooks.AFTER_SWAP_FLAG) == 0) return false;

        // If AFTER_REMOVE_LIQUIDITY_RETURNS_DELTA (bit 0) is set, AFTER_REMOVE_LIQUIDITY (bit 8) must be set
        uint160 AFTER_REMOVE_LIQUIDITY_FLAG = 1 << 8;
        uint160 AFTER_REMOVE_LIQUIDITY_RETURNS_DELTA = 1 << 0;
        if ((addressFlags & AFTER_REMOVE_LIQUIDITY_RETURNS_DELTA) != 0 &&
            (addressFlags & AFTER_REMOVE_LIQUIDITY_FLAG) == 0) return false;

        return true;
    }

    /**
     * @notice Get the creation bytecode for PriceOracleHook
     * @param poolManager The V4 PoolManager address
     * @param priceOracle The price oracle address
     * @param hookOwner The owner address for the deployed hook
     * @return The creation bytecode with constructor args
     */
    function _getCreationBytecode(
        IPoolManager poolManager,
        IPriceOracle priceOracle,
        address hookOwner
    ) internal pure returns (bytes memory) {
        return abi.encodePacked(
            type(PriceOracleHook).creationCode,
            abi.encode(poolManager, priceOracle, hookOwner)
        );
    }

    /**
     * @notice Convenience function to find salt and deploy in one call
     * @param poolManager The V4 PoolManager address
     * @param priceOracle The price oracle address
     * @param hookOwner The owner address for the deployed hook
     * @param maxIterations Maximum salt mining iterations
     * @return hook The deployed hook address
     * @return salt The salt used for deployment
     */
    function findSaltAndDeploy(
        IPoolManager poolManager,
        IPriceOracle priceOracle,
        address hookOwner,
        uint256 maxIterations
    ) external returns (address hook, bytes32 salt) {
        (salt, ) = findValidSalt(poolManager, priceOracle, hookOwner, bytes32(0), maxIterations);
        hook = this.deployHook(salt, poolManager, priceOracle, hookOwner);
    }
}
