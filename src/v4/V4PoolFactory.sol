// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IPoolManager} from "@v4-core/interfaces/IPoolManager.sol";
import {IHooks} from "@v4-core/interfaces/IHooks.sol";
import {PoolKey} from "@v4-core/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@v4-core/types/PoolId.sol";
import {Currency} from "@v4-core/types/Currency.sol";

import {PriceOracleHook} from "./PriceOracleHook.sol";
import {HookDeployer} from "./HookDeployer.sol";
import {AgencyV4Adapter} from "./AgencyV4Adapter.sol";
import {IPriceOracle} from "../interfaces/IPriceOracle.sol";

/**
 * @title V4PoolFactory
 * @notice Factory for creating UAMM-enabled V4 pools
 * @dev This factory handles the complete deployment flow:
 *      1. Deploy PriceOracleHook via HookDeployer (with correct address prefix)
 *      2. Initialize V4 pool via PoolManager
 *      3. Configure hook with target balances
 *      4. Optionally link to existing Agency via AgencyV4Adapter
 */
contract V4PoolFactory {
    using PoolIdLibrary for PoolKey;

    /// @notice The V4 PoolManager
    IPoolManager public immutable poolManager;

    /// @notice The HookDeployer for deploying hooks with correct address
    HookDeployer public immutable hookDeployer;

    /// @notice The price oracle
    IPriceOracle public priceOracle;

    /// @notice The AgencyV4Adapter for linking agencies
    AgencyV4Adapter public adapter;

    /// @notice Owner address for admin functions
    address public owner;

    /// @notice Default fee for pools (0.3%)
    uint24 public constant DEFAULT_FEE = 3000;

    /// @notice Default tick spacing
    int24 public constant DEFAULT_TICK_SPACING = 60;

    /// @notice Maximum iterations for salt mining
    uint256 public constant MAX_SALT_ITERATIONS = 100000;

    /// @notice Deployed hooks
    mapping(PoolId => address) public poolHooks;

    /// @notice Pool configurations
    struct PoolDeployment {
        address hook;
        PoolKey key;
        int24 initialTick;
        uint256 targetBalance0;
        uint256 targetBalance1;
        uint256 deployedAt;
    }

    /// @notice All deployed pools
    mapping(PoolId => PoolDeployment) public deployments;

    /// @notice List of all deployed pool IDs
    PoolId[] public allPools;

    /// @notice Emitted when a new UAMM pool is created
    event PoolCreated(
        PoolId indexed poolId,
        address indexed hook,
        Currency currency0,
        Currency currency1,
        uint24 fee,
        int24 tickSpacing
    );

    /// @notice Emitted when adapter is set
    event AdapterSet(address indexed adapter);

    error OnlyOwner();
    error InvalidCurrencies();
    error PoolAlreadyExists();
    error HookDeploymentFailed();

    modifier onlyOwner() {
        if (msg.sender != owner) revert OnlyOwner();
        _;
    }

    constructor(
        IPoolManager _poolManager,
        HookDeployer _hookDeployer,
        IPriceOracle _priceOracle
    ) {
        poolManager = _poolManager;
        hookDeployer = _hookDeployer;
        priceOracle = _priceOracle;
        owner = msg.sender;
    }

    /**
     * @notice Set the AgencyV4Adapter
     * @param _adapter The adapter address
     */
    function setAdapter(AgencyV4Adapter _adapter) external onlyOwner {
        adapter = _adapter;
        emit AdapterSet(address(_adapter));
    }

    /**
     * @notice Create a new UAMM-enabled V4 pool
     * @param currency0 The first currency (must be < currency1)
     * @param currency1 The second currency
     * @param fee The pool fee in hundredths of a bip
     * @param tickSpacing The tick spacing
     * @param sqrtPriceX96 The initial sqrt price as a Q64.96
     * @param targetBalance0 Target balance for currency0
     * @param targetBalance1 Target balance for currency1
     * @return poolId The created pool ID
     * @return hook The deployed hook address
     */
    function createPool(
        Currency currency0,
        Currency currency1,
        uint24 fee,
        int24 tickSpacing,
        uint160 sqrtPriceX96,
        uint256 targetBalance0,
        uint256 targetBalance1
    ) external returns (PoolId poolId, address hook) {
        // Validate currencies are in correct order
        if (currency0 >= currency1) revert InvalidCurrencies();

        // Deploy hook with correct address prefix, with this factory as owner
        (hook, ) = hookDeployer.findSaltAndDeploy(
            poolManager,
            priceOracle,
            address(this),
            MAX_SALT_ITERATIONS
        );

        if (hook == address(0)) revert HookDeploymentFailed();

        // Create pool key
        PoolKey memory key = PoolKey({
            currency0: currency0,
            currency1: currency1,
            fee: fee,
            tickSpacing: tickSpacing,
            hooks: IHooks(hook)
        });

        poolId = key.toId();

        // Check pool doesn't already exist
        if (deployments[poolId].deployedAt != 0) revert PoolAlreadyExists();

        // Initialize pool in PoolManager
        int24 tick = poolManager.initialize(key, sqrtPriceX96);

        // Configure hook with target balances
        PriceOracleHook(hook).configurePool(key, targetBalance0, targetBalance1);

        // Store deployment info
        deployments[poolId] = PoolDeployment({
            hook: hook,
            key: key,
            initialTick: tick,
            targetBalance0: targetBalance0,
            targetBalance1: targetBalance1,
            deployedAt: block.timestamp
        });

        poolHooks[poolId] = hook;
        allPools.push(poolId);

        emit PoolCreated(poolId, hook, currency0, currency1, fee, tickSpacing);
    }

    /**
     * @notice Create a pool with default parameters
     * @param currency0 The first currency
     * @param currency1 The second currency
     * @param sqrtPriceX96 The initial sqrt price
     * @param targetBalance0 Target balance for currency0
     * @param targetBalance1 Target balance for currency1
     * @return poolId The created pool ID
     * @return hook The deployed hook address
     */
    function createPoolWithDefaults(
        Currency currency0,
        Currency currency1,
        uint160 sqrtPriceX96,
        uint256 targetBalance0,
        uint256 targetBalance1
    ) external returns (PoolId poolId, address hook) {
        return this.createPool(
            currency0,
            currency1,
            DEFAULT_FEE,
            DEFAULT_TICK_SPACING,
            sqrtPriceX96,
            targetBalance0,
            targetBalance1
        );
    }

    /**
     * @notice Create a pool and link it to an existing Agency
     * @param agency The Agency contract to link
     * @param counterCurrency The currency to pair with Agency's base currency
     * @param sqrtPriceX96 The initial sqrt price
     * @return poolId The created pool ID
     * @return hook The deployed hook address
     */
    function createPoolForAgency(
        address agency,
        Currency counterCurrency,
        uint160 sqrtPriceX96
    ) external returns (PoolId poolId, address hook) {
        require(address(adapter) != address(0), "Adapter not set");

        // Get Agency's base currency
        address baseCurrency = _getAgencyBaseCurrency(agency);
        Currency agencyCurrency = Currency.wrap(baseCurrency);

        // Order currencies correctly
        Currency currency0;
        Currency currency1;
        if (agencyCurrency < counterCurrency) {
            currency0 = agencyCurrency;
            currency1 = counterCurrency;
        } else {
            currency0 = counterCurrency;
            currency1 = agencyCurrency;
        }

        // Get target balance from Agency
        uint256 targetBalance = _getAgencyTargetBalance(agency);

        // Create pool
        uint256 targetBalance0 = currency0 == agencyCurrency ? targetBalance : 0;
        uint256 targetBalance1 = currency1 == agencyCurrency ? targetBalance : 0;

        (poolId, hook) = this.createPool(
            currency0,
            currency1,
            DEFAULT_FEE,
            DEFAULT_TICK_SPACING,
            sqrtPriceX96,
            targetBalance0,
            targetBalance1
        );

        // Link Agency to the pool
        PoolKey memory key = deployments[poolId].key;
        adapter.linkAgency(agency, key);
    }

    /**
     * @notice Get deployment info for a pool
     * @param poolId The pool ID
     * @return The pool deployment info
     */
    function getDeployment(PoolId poolId) external view returns (PoolDeployment memory) {
        return deployments[poolId];
    }

    /**
     * @notice Get the number of deployed pools
     * @return The number of pools
     */
    function getPoolCount() external view returns (uint256) {
        return allPools.length;
    }

    /**
     * @notice Get all deployed pool IDs
     * @return The array of pool IDs
     */
    function getAllPools() external view returns (PoolId[] memory) {
        return allPools;
    }

    /**
     * @notice Update the price oracle
     * @param newOracle The new oracle address
     */
    function updateOracle(IPriceOracle newOracle) external onlyOwner {
        priceOracle = newOracle;
    }

    /**
     * @notice Transfer ownership
     * @param newOwner The new owner address
     */
    function transferOwnership(address newOwner) external onlyOwner {
        owner = newOwner;
    }

    // ========== Internal Functions ==========

    function _getAgencyBaseCurrency(address agency) internal view returns (address) {
        // Interface call to get base currency
        (bool success, bytes memory data) = agency.staticcall(
            abi.encodeWithSignature("getBaseCurrency()")
        );
        require(success, "Failed to get base currency");
        return abi.decode(data, (address));
    }

    function _getAgencyTargetBalance(address agency) internal view returns (uint256) {
        // Interface call to get target balance
        (bool success, bytes memory data) = agency.staticcall(
            abi.encodeWithSignature("getTargetBalance()")
        );
        require(success, "Failed to get target balance");
        return abi.decode(data, (uint256));
    }
}
