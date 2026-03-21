// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IPoolManager} from "@v4-core/interfaces/IPoolManager.sol";
import {PoolKey} from "@v4-core/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@v4-core/types/PoolId.sol";
import {Currency} from "@v4-core/types/Currency.sol";

import {IERC7527Agency} from "../interfaces/IERC7527Agency.sol";
import {PriceOracleHook} from "./PriceOracleHook.sol";

/**
 * @title AgencyV4Adapter
 * @notice Adapter connecting existing Agency contract to V4 PriceOracleHook
 * @dev This adapter bridges the existing ERC-7527 Agency state (target balance, pool balance)
 *      to the V4 hook system, enabling:
 *      - Existing Agency positions to be reflected in V4 pool pricing
 *      - Dual-mode operation where both standalone Agency and V4 pool can operate
 *      - Synchronized target balances between Agency and V4 hook
 */
contract AgencyV4Adapter {
    using PoolIdLibrary for PoolKey;

    /// @notice The V4 PoolManager
    IPoolManager public immutable poolManager;

    /// @notice The PriceOracleHook
    PriceOracleHook public immutable hook;

    /// @notice Owner address for admin functions
    address public owner;

    /// @notice Mapping of Agency contracts to their corresponding V4 pools
    mapping(address => PoolId) public agencyToPool;

    /// @notice Mapping of V4 pools to their corresponding Agency contracts
    mapping(PoolId => address) public poolToAgency;

    /// @notice Emitted when an Agency is linked to a V4 pool
    event AgencyLinked(address indexed agency, PoolId indexed poolId);

    /// @notice Emitted when Agency state is synced to hook
    event StateSynced(address indexed agency, PoolId indexed poolId, uint256 targetBalance0, uint256 targetBalance1);

    error OnlyOwner();
    error AgencyAlreadyLinked();
    error PoolAlreadyLinked();
    error AgencyNotLinked();
    error CurrencyMismatch();

    modifier onlyOwner() {
        if (msg.sender != owner) revert OnlyOwner();
        _;
    }

    constructor(IPoolManager _poolManager, PriceOracleHook _hook) {
        poolManager = _poolManager;
        hook = _hook;
        owner = msg.sender;
    }

    /**
     * @notice Link an existing Agency contract to a V4 pool
     * @param agency The Agency contract address
     * @param key The V4 pool key
     * @dev The Agency's base currency must match one of the pool's currencies
     */
    function linkAgency(
        address agency,
        PoolKey calldata key
    ) external onlyOwner {
        PoolId poolId = key.toId();

        // Check not already linked
        if (PoolId.unwrap(agencyToPool[agency]) != bytes32(0)) {
            revert AgencyAlreadyLinked();
        }
        if (poolToAgency[poolId] != address(0)) {
            revert PoolAlreadyLinked();
        }

        // Verify currency match
        address baseCurrency = IERC7527Agency(agency).getBaseCurrency();
        address currency0 = Currency.unwrap(key.currency0);
        address currency1 = Currency.unwrap(key.currency1);

        if (baseCurrency != currency0 && baseCurrency != currency1) {
            revert CurrencyMismatch();
        }

        // Link the Agency to the pool
        agencyToPool[agency] = poolId;
        poolToAgency[poolId] = agency;

        emit AgencyLinked(agency, poolId);

        // Sync initial state
        _syncState(agency, key);
    }

    /**
     * @notice Unlink an Agency from its V4 pool
     * @param agency The Agency contract address
     */
    function unlinkAgency(address agency) external onlyOwner {
        PoolId poolId = agencyToPool[agency];
        if (PoolId.unwrap(poolId) == bytes32(0)) {
            revert AgencyNotLinked();
        }

        delete poolToAgency[poolId];
        agencyToPool[agency] = PoolId.wrap(bytes32(0));
    }

    /**
     * @notice Sync Agency state to the V4 hook
     * @param agency The Agency contract address
     * @param key The V4 pool key
     * @dev Call this after Agency state changes (wrap/unwrap operations)
     */
    function syncState(
        address agency,
        PoolKey calldata key
    ) external {
        PoolId poolId = key.toId();
        if (poolToAgency[poolId] != agency) {
            revert AgencyNotLinked();
        }

        _syncState(agency, key);
    }

    /**
     * @notice Internal function to sync Agency state to hook
     */
    function _syncState(
        address agency,
        PoolKey calldata key
    ) internal {
        PoolId poolId = key.toId();

        // Get Agency state
        uint256 poolBalance = IERC7527Agency(agency).getPoolBalance();
        uint256 targetBalance = IERC7527Agency(agency).getTargetBalance();
        address baseCurrency = IERC7527Agency(agency).getBaseCurrency();

        // Determine which currency is the Agency's base currency
        uint256 targetBalance0;
        uint256 targetBalance1;

        if (Currency.unwrap(key.currency0) == baseCurrency) {
            // Agency base currency is currency0
            targetBalance0 = targetBalance;
            targetBalance1 = poolBalance;  // Use pool balance for the other currency
        } else {
            // Agency base currency is currency1
            targetBalance0 = poolBalance;
            targetBalance1 = targetBalance;
        }

        // Update hook configuration
        hook.configurePool(key, targetBalance0, targetBalance1);

        emit StateSynced(agency, poolId, targetBalance0, targetBalance1);
    }

    /**
     * @notice Get the linked pool for an Agency
     * @param agency The Agency contract address
     * @return poolId The linked pool ID
     */
    function getLinkedPool(address agency) external view returns (PoolId) {
        return agencyToPool[agency];
    }

    /**
     * @notice Get the linked Agency for a pool
     * @param poolId The pool ID
     * @return agency The linked Agency address
     */
    function getLinkedAgency(PoolId poolId) external view returns (address) {
        return poolToAgency[poolId];
    }

    /**
     * @notice Check if an Agency is linked to a pool
     * @param agency The Agency contract address
     * @return True if the Agency is linked
     */
    function isAgencyLinked(address agency) external view returns (bool) {
        return PoolId.unwrap(agencyToPool[agency]) != bytes32(0);
    }

    /**
     * @notice Transfer ownership
     * @param newOwner The new owner address
     */
    function transferOwnership(address newOwner) external onlyOwner {
        owner = newOwner;
    }
}
