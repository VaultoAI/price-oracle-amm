// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "../interfaces/IPriceOracle.sol";
import "@openzeppelin/contracts/access/Ownable.sol";

/**
 * @title UniswapV3Oracle
 * @notice Price oracle adapter that uses Uniswap V3 TWAP
 * @dev Calculates time-weighted average prices from Uniswap V3 pools
 */
contract UniswapV3Oracle is IPriceOracle, Ownable {
    /// @notice Mapping of token to its Uniswap V3 pool for price discovery
    mapping(address => address) public tokenPools;

    /// @notice TWAP observation window in seconds
    uint32 public twapWindow;

    /// @notice Base currency for all prices
    address public immutable override baseCurrency;

    /// @notice WETH address for ETH price lookups
    address public immutable weth;

    /// @notice Decimals for price output
    uint8 public constant override decimals = 18;

    /// @notice Square root of 2^96 for price conversion
    uint256 private constant Q96 = 2 ** 96;

    event PoolUpdated(address indexed token, address indexed pool);
    event TwapWindowUpdated(uint32 newWindow);

    error UnsupportedToken(address token);
    error InvalidPool(address pool);
    error InsufficientObservations();

    /**
     * @notice Constructor
     * @param _baseCurrency Base currency address
     * @param _weth WETH address
     * @param _twapWindow TWAP observation window in seconds
     * @param initialOwner Owner address
     */
    constructor(
        address _baseCurrency,
        address _weth,
        uint32 _twapWindow,
        address initialOwner
    ) Ownable(initialOwner) {
        baseCurrency = _baseCurrency;
        weth = _weth;
        twapWindow = _twapWindow;
    }

    /**
     * @notice Set or update a Uniswap V3 pool for a token
     * @param token The token address
     * @param pool The Uniswap V3 pool address
     */
    function setPool(address token, address pool) external onlyOwner {
        if (pool != address(0)) {
            IUniswapV3Pool poolContract = IUniswapV3Pool(pool);
            address token0 = poolContract.token0();
            address token1 = poolContract.token1();

            // Verify the pool contains the token
            require(
                token0 == token || token1 == token,
                "Token not in pool"
            );
        }

        tokenPools[token] = pool;
        emit PoolUpdated(token, pool);
    }

    /**
     * @notice Update TWAP observation window
     * @param _twapWindow New TWAP window in seconds
     */
    function setTwapWindow(uint32 _twapWindow) external onlyOwner {
        require(_twapWindow > 0, "Window must be > 0");
        twapWindow = _twapWindow;
        emit TwapWindowUpdated(_twapWindow);
    }

    /**
     * @inheritdoc IPriceOracle
     */
    function getPrice(address token) public view override returns (uint256 price, uint256 updatedAt) {
        address pool = tokenPools[token];
        if (pool == address(0)) revert UnsupportedToken(token);

        price = _getTwapPrice(pool, token);
        updatedAt = block.timestamp;
    }

    /**
     * @inheritdoc IPriceOracle
     */
    function getPriceWithStalenessCheck(
        address token,
        uint256 /* maxAge */
    ) external view override returns (uint256 price) {
        // TWAP is always fresh (calculated from current observations)
        (price, ) = getPrice(token);
    }

    /**
     * @inheritdoc IPriceOracle
     */
    function getExchangeRate(
        address tokenIn,
        address tokenOut
    ) external view override returns (uint256 rate) {
        (uint256 priceIn, ) = getPrice(tokenIn);
        (uint256 priceOut, ) = getPrice(tokenOut);

        require(priceOut > 0, "Invalid output price");

        // rate = priceIn / priceOut (with 18 decimal precision)
        rate = (priceIn * 1e18) / priceOut;
    }

    /**
     * @inheritdoc IPriceOracle
     */
    function supportsToken(address token) external view override returns (bool) {
        return tokenPools[token] != address(0);
    }

    /**
     * @notice Calculate TWAP price from Uniswap V3 pool
     * @param pool The Uniswap V3 pool address
     * @param token The token to get price for
     * @return price The TWAP price with 18 decimals
     */
    function _getTwapPrice(address pool, address token) internal view returns (uint256 price) {
        IUniswapV3Pool poolContract = IUniswapV3Pool(pool);

        uint32[] memory secondsAgos = new uint32[](2);
        secondsAgos[0] = twapWindow;
        secondsAgos[1] = 0;

        (int56[] memory tickCumulatives, ) = poolContract.observe(secondsAgos);

        // Calculate the time-weighted average tick
        int56 tickCumulativesDelta = tickCumulatives[1] - tickCumulatives[0];
        int24 avgTick = int24(tickCumulativesDelta / int56(uint56(twapWindow)));

        // Handle rounding for negative ticks
        if (tickCumulativesDelta < 0 && (tickCumulativesDelta % int56(uint56(twapWindow)) != 0)) {
            avgTick--;
        }

        // Convert tick to sqrtPriceX96
        uint160 sqrtPriceX96 = _getSqrtRatioAtTick(avgTick);

        // Convert sqrtPriceX96 to price
        // price = (sqrtPriceX96 / Q96)^2
        uint256 priceX192 = uint256(sqrtPriceX96) * uint256(sqrtPriceX96);

        // Determine if token is token0 or token1
        address token0 = poolContract.token0();

        if (token == token0) {
            // Price is in terms of token1 per token0
            price = (priceX192 * 1e18) / (Q96 * Q96);
        } else {
            // Price is in terms of token0 per token1 (invert)
            price = (Q96 * Q96 * 1e18) / priceX192;
        }
    }

    /**
     * @notice Calculate sqrt price ratio at a given tick
     * @dev Using the formula: sqrt(1.0001^tick) * 2^96
     */
    function _getSqrtRatioAtTick(int24 tick) internal pure returns (uint160 sqrtPriceX96) {
        uint256 absTick = tick < 0 ? uint256(uint24(-tick)) : uint256(uint24(tick));
        require(absTick <= uint256(int256(type(int24).max)), "Tick out of bounds");

        // Calculate the ratio using bit shifts and multiplications
        uint256 ratio = absTick & 0x1 != 0
            ? 0xfffcb933bd6fad37aa2d162d1a594001
            : 0x100000000000000000000000000000000;

        if (absTick & 0x2 != 0) ratio = (ratio * 0xfff97272373d413259a46990580e213a) >> 128;
        if (absTick & 0x4 != 0) ratio = (ratio * 0xfff2e50f5f656932ef12357cf3c7fdcc) >> 128;
        if (absTick & 0x8 != 0) ratio = (ratio * 0xffe5caca7e10e4e61c3624eaa0941cd0) >> 128;
        if (absTick & 0x10 != 0) ratio = (ratio * 0xffcb9843d60f6159c9db58835c926644) >> 128;
        if (absTick & 0x20 != 0) ratio = (ratio * 0xff973b41fa98c081472e6896dfb254c0) >> 128;
        if (absTick & 0x40 != 0) ratio = (ratio * 0xff2ea16466c96a3843ec78b326b52861) >> 128;
        if (absTick & 0x80 != 0) ratio = (ratio * 0xfe5dee046a99a2a811c461f1969c3053) >> 128;
        if (absTick & 0x100 != 0) ratio = (ratio * 0xfcbe86c7900a88aedcffc83b479aa3a4) >> 128;
        if (absTick & 0x200 != 0) ratio = (ratio * 0xf987a7253ac413176f2b074cf7815e54) >> 128;
        if (absTick & 0x400 != 0) ratio = (ratio * 0xf3392b0822b70005940c7a398e4b70f3) >> 128;
        if (absTick & 0x800 != 0) ratio = (ratio * 0xe7159475a2c29b7443b29c7fa6e889d9) >> 128;
        if (absTick & 0x1000 != 0) ratio = (ratio * 0xd097f3bdfd2022b8845ad8f792aa5825) >> 128;
        if (absTick & 0x2000 != 0) ratio = (ratio * 0xa9f746462d870fdf8a65dc1f90e061e5) >> 128;
        if (absTick & 0x4000 != 0) ratio = (ratio * 0x70d869a156d2a1b890bb3df62baf32f7) >> 128;
        if (absTick & 0x8000 != 0) ratio = (ratio * 0x31be135f97d08fd981231505542fcfa6) >> 128;
        if (absTick & 0x10000 != 0) ratio = (ratio * 0x9aa508b5b7a84e1c677de54f3e99bc9) >> 128;
        if (absTick & 0x20000 != 0) ratio = (ratio * 0x5d6af8dedb81196699c329225ee604) >> 128;
        if (absTick & 0x40000 != 0) ratio = (ratio * 0x2216e584f5fa1ea926041bedfe98) >> 128;
        if (absTick & 0x80000 != 0) ratio = (ratio * 0x48a170391f7dc42444e8fa2) >> 128;

        if (tick > 0) ratio = type(uint256).max / ratio;

        // Shift down by 32 to get sqrtPriceX96
        sqrtPriceX96 = uint160((ratio >> 32) + (ratio % (1 << 32) == 0 ? 0 : 1));
    }
}
