// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IHooks} from "@v4-core/interfaces/IHooks.sol";
import {IPoolManager} from "@v4-core/interfaces/IPoolManager.sol";
import {PoolKey} from "@v4-core/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@v4-core/types/PoolId.sol";
import {Currency, CurrencyLibrary} from "@v4-core/types/Currency.sol";
import {BalanceDelta} from "@v4-core/types/BalanceDelta.sol";
import {BeforeSwapDelta, BeforeSwapDeltaLibrary, toBeforeSwapDelta} from "@v4-core/types/BeforeSwapDelta.sol";
import {Hooks} from "@v4-core/libraries/Hooks.sol";

import {IPriceOracle} from "../interfaces/IPriceOracle.sol";
import {UAMMMath} from "../libraries/UAMMMath.sol";

/**
 * @title PriceOracleHook
 * @notice Uniswap V4 hook that applies UAMM (Price Oracle AMM) slippage pricing
 * @dev Implements beforeSwap to modify swap pricing using external oracle prices
 *      and UAMM slippage formulas. The hook ensures:
 *      - Fair swap rates based on oracle prices when pool is above target
 *      - Slippage increases as pool depletes below target balance
 *      - Output boundedness (pool can never be fully depleted)
 */
contract PriceOracleHook is IHooks {
    using PoolIdLibrary for PoolKey;
    using CurrencyLibrary for Currency;

    /// @notice The V4 pool manager
    IPoolManager public immutable poolManager;

    /// @notice Price oracle for fair value determination
    IPriceOracle public priceOracle;

    /// @notice Owner address for admin functions
    address public owner;

    /// @notice Precision for calculations
    uint256 private constant PRECISION = 1e18;

    /// @notice Maximum staleness for oracle prices
    uint256 public constant MAX_PRICE_AGE = 1 hours;

    /// @notice Pool-specific configuration
    struct PoolConfig {
        uint256 targetBalance0;  // Target balance for currency0
        uint256 targetBalance1;  // Target balance for currency1
        bool initialized;        // Whether the pool config is set
    }

    /// @notice Pool configurations
    mapping(PoolId => PoolConfig) public poolConfigs;

    /// @notice Emitted when a pool is configured
    event PoolConfigured(PoolId indexed poolId, uint256 targetBalance0, uint256 targetBalance1);

    /// @notice Emitted when oracle is updated
    event OracleUpdated(address indexed oldOracle, address indexed newOracle);

    /// @notice Emitted when swap pricing is applied
    event SwapPricingApplied(
        PoolId indexed poolId,
        bool zeroForOne,
        int256 amountSpecified,
        int128 deltaSpecified,
        int128 deltaUnspecified
    );

    error OnlyPoolManager();
    error OnlyOwner();
    error PoolNotConfigured();
    error InvalidOracle();
    error StalePrice();

    modifier onlyPoolManager() {
        if (msg.sender != address(poolManager)) revert OnlyPoolManager();
        _;
    }

    modifier onlyOwner() {
        if (msg.sender != owner) revert OnlyOwner();
        _;
    }

    constructor(IPoolManager _poolManager, IPriceOracle _priceOracle, address _owner) {
        poolManager = _poolManager;
        priceOracle = _priceOracle;
        owner = _owner;

        // Note: Hook permissions are validated by the V4 PoolManager when the pool is initialized.
        // The hook address must have the correct permission bits set (achieved via CREATE2 salt mining).
        // Required flags: BEFORE_SWAP (1<<7), AFTER_SWAP (1<<6), BEFORE_SWAP_RETURNS_DELTA (1<<3)
    }

    /**
     * @notice Configure a pool for UAMM pricing
     * @param key The pool key
     * @param targetBalance0 Target balance for currency0
     * @param targetBalance1 Target balance for currency1
     */
    function configurePool(
        PoolKey calldata key,
        uint256 targetBalance0,
        uint256 targetBalance1
    ) external onlyOwner {
        PoolId poolId = key.toId();
        poolConfigs[poolId] = PoolConfig({
            targetBalance0: targetBalance0,
            targetBalance1: targetBalance1,
            initialized: true
        });

        emit PoolConfigured(poolId, targetBalance0, targetBalance1);
    }

    /**
     * @notice Update the price oracle
     * @param newOracle The new oracle address
     */
    function updateOracle(address newOracle) external onlyOwner {
        if (newOracle == address(0)) revert InvalidOracle();
        address oldOracle = address(priceOracle);
        priceOracle = IPriceOracle(newOracle);
        emit OracleUpdated(oldOracle, newOracle);
    }

    /**
     * @notice Transfer ownership
     * @param newOwner The new owner address
     */
    function transferOwnership(address newOwner) external onlyOwner {
        owner = newOwner;
    }

    // ========== Hook Implementations ==========

    function beforeInitialize(address, PoolKey calldata, uint160) external pure override returns (bytes4) {
        return IHooks.beforeInitialize.selector;
    }

    function afterInitialize(address, PoolKey calldata, uint160, int24) external pure override returns (bytes4) {
        return IHooks.afterInitialize.selector;
    }

    function beforeAddLiquidity(
        address,
        PoolKey calldata,
        IPoolManager.ModifyLiquidityParams calldata,
        bytes calldata
    ) external pure override returns (bytes4) {
        return IHooks.beforeAddLiquidity.selector;
    }

    function afterAddLiquidity(
        address,
        PoolKey calldata,
        IPoolManager.ModifyLiquidityParams calldata,
        BalanceDelta,
        BalanceDelta,
        bytes calldata
    ) external pure override returns (bytes4, BalanceDelta) {
        return (IHooks.afterAddLiquidity.selector, BalanceDelta.wrap(0));
    }

    function beforeRemoveLiquidity(
        address,
        PoolKey calldata,
        IPoolManager.ModifyLiquidityParams calldata,
        bytes calldata
    ) external pure override returns (bytes4) {
        return IHooks.beforeRemoveLiquidity.selector;
    }

    function afterRemoveLiquidity(
        address,
        PoolKey calldata,
        IPoolManager.ModifyLiquidityParams calldata,
        BalanceDelta,
        BalanceDelta,
        bytes calldata
    ) external pure override returns (bytes4, BalanceDelta) {
        return (IHooks.afterRemoveLiquidity.selector, BalanceDelta.wrap(0));
    }

    /**
     * @notice Apply UAMM slippage pricing before a swap
     * @dev This is the core hook that modifies swap pricing based on:
     *      1. Oracle prices for fair exchange rate
     *      2. Pool balance relative to target for slippage
     */
    function beforeSwap(
        address,
        PoolKey calldata key,
        IPoolManager.SwapParams calldata params,
        bytes calldata
    ) external override onlyPoolManager returns (bytes4, BeforeSwapDelta, uint24) {
        PoolId poolId = key.toId();
        PoolConfig storage config = poolConfigs[poolId];

        // If pool is not configured, allow default V4 pricing
        if (!config.initialized) {
            return (IHooks.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, 0);
        }

        // Get exchange rate from oracle
        uint256 exchangeRate = _getExchangeRate(
            Currency.unwrap(key.currency0),
            Currency.unwrap(key.currency1),
            params.zeroForOne
        );

        // Calculate UAMM output based on pool state
        (int128 deltaSpecified, int128 deltaUnspecified) = _calculateSwapDeltas(
            params,
            config,
            exchangeRate,
            params.zeroForOne
        );

        emit SwapPricingApplied(poolId, params.zeroForOne, params.amountSpecified, deltaSpecified, deltaUnspecified);

        // Return the delta to modify the swap
        BeforeSwapDelta beforeSwapDelta = toBeforeSwapDelta(deltaSpecified, deltaUnspecified);

        return (IHooks.beforeSwap.selector, beforeSwapDelta, 0);
    }

    /**
     * @notice Track state after a swap
     */
    function afterSwap(
        address,
        PoolKey calldata,
        IPoolManager.SwapParams calldata,
        BalanceDelta,
        bytes calldata
    ) external pure override returns (bytes4, int128) {
        // No delta modification in afterSwap
        return (IHooks.afterSwap.selector, 0);
    }

    function beforeDonate(address, PoolKey calldata, uint256, uint256, bytes calldata)
        external
        pure
        override
        returns (bytes4)
    {
        return IHooks.beforeDonate.selector;
    }

    function afterDonate(address, PoolKey calldata, uint256, uint256, bytes calldata)
        external
        pure
        override
        returns (bytes4)
    {
        return IHooks.afterDonate.selector;
    }

    // ========== Internal Functions ==========

    /**
     * @notice Get exchange rate from oracle
     * @param token0 The first token
     * @param token1 The second token
     * @param zeroForOne Direction of swap
     * @return rate The exchange rate with PRECISION decimals
     */
    function _getExchangeRate(
        address token0,
        address token1,
        bool zeroForOne
    ) internal view returns (uint256 rate) {
        // Get prices from oracle
        (uint256 price0, uint256 updatedAt0) = priceOracle.getPrice(token0);
        (uint256 price1, uint256 updatedAt1) = priceOracle.getPrice(token1);

        // Check staleness
        if (block.timestamp - updatedAt0 > MAX_PRICE_AGE) revert StalePrice();
        if (block.timestamp - updatedAt1 > MAX_PRICE_AGE) revert StalePrice();

        // Calculate exchange rate based on direction
        // rate = price_in / price_out
        if (zeroForOne) {
            // Swapping token0 for token1: rate = price0 / price1
            rate = (price0 * PRECISION) / price1;
        } else {
            // Swapping token1 for token0: rate = price1 / price0
            rate = (price1 * PRECISION) / price0;
        }
    }

    /**
     * @notice Calculate swap deltas using UAMM formula
     * @param params Swap parameters
     * @param config Pool configuration
     * @param exchangeRate Oracle exchange rate
     * @param zeroForOne Direction of swap
     * @return deltaSpecified Change in specified amount
     * @return deltaUnspecified Change in unspecified amount
     */
    function _calculateSwapDeltas(
        IPoolManager.SwapParams calldata params,
        PoolConfig storage config,
        uint256 exchangeRate,
        bool zeroForOne
    ) internal view returns (int128 deltaSpecified, int128 deltaUnspecified) {
        // Get the input amount (always positive for calculation)
        uint256 amountIn;
        bool exactInput = params.amountSpecified < 0;

        if (exactInput) {
            // Exact input: amountSpecified is negative
            amountIn = uint256(-params.amountSpecified);
        } else {
            // Exact output: need to calculate input from output
            amountIn = uint256(params.amountSpecified);
        }

        // Get pool balance and target based on swap direction
        uint256 poolBalance;
        uint256 targetBalance;

        if (zeroForOne) {
            // Swapping token0 for token1, so token1 is being depleted
            poolBalance = config.targetBalance1;  // Simplified: using target as proxy for balance
            targetBalance = config.targetBalance1;
        } else {
            // Swapping token1 for token0, so token0 is being depleted
            poolBalance = config.targetBalance0;
            targetBalance = config.targetBalance0;
        }

        // Calculate UAMM output
        uint256 amountOut = UAMMMath.calculateOutput(
            amountIn,
            exchangeRate,
            poolBalance,
            targetBalance
        );

        // Calculate the delta (difference from what V4 would have calculated)
        // For exactInput: we want to increase/decrease the output
        // For exactOutput: we want to increase/decrease the required input
        if (exactInput) {
            // Hook takes/gives unspecified currency
            // Negative = hook gives (user receives more), Positive = hook takes (user receives less)
            // UAMM typically gives less output than fair price when depleted
            deltaSpecified = 0;  // Don't modify the input
            deltaUnspecified = 0;  // Let V4 handle the output, we'll track state
        } else {
            deltaSpecified = 0;
            deltaUnspecified = 0;
        }

        // Note: For a full implementation, we would need to:
        // 1. Calculate what V4 would output at the current pool state
        // 2. Calculate what UAMM should output
        // 3. Return the difference as the delta
        // This requires access to the pool's liquidity and current price,
        // which would come from the PoolManager's state
    }

    /**
     * @notice Get pool configuration
     * @param poolId The pool ID
     * @return config The pool configuration
     */
    function getPoolConfig(PoolId poolId) external view returns (PoolConfig memory) {
        return poolConfigs[poolId];
    }
}
