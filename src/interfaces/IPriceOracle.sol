// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/**
 * @title IPriceOracle
 * @notice Interface for price oracle adapters used by the UAMM
 * @dev Implementations can wrap Chainlink, Uniswap V3 TWAP, or other oracles
 */
interface IPriceOracle {
    /**
     * @notice Get the current price of a token in terms of the base currency
     * @param token The token address to get the price for
     * @return price The price with 18 decimals of precision
     * @return updatedAt Timestamp of the last price update
     */
    function getPrice(address token) external view returns (uint256 price, uint256 updatedAt);

    /**
     * @notice Get the price with a maximum staleness check
     * @param token The token address to get the price for
     * @param maxAge Maximum acceptable age of the price in seconds
     * @return price The price with 18 decimals of precision
     */
    function getPriceWithStalenessCheck(address token, uint256 maxAge) external view returns (uint256 price);

    /**
     * @notice Get the fair exchange rate between two tokens
     * @param tokenIn The input token address
     * @param tokenOut The output token address
     * @return rate The exchange rate (tokenIn per tokenOut) with 18 decimals
     */
    function getExchangeRate(address tokenIn, address tokenOut) external view returns (uint256 rate);

    /**
     * @notice Check if the oracle supports a specific token
     * @param token The token address to check
     * @return True if the oracle can provide prices for this token
     */
    function supportsToken(address token) external view returns (bool);

    /**
     * @notice Get the base currency used for pricing
     * @return The base currency address (address(0) for ETH)
     */
    function baseCurrency() external view returns (address);

    /**
     * @notice Get the number of decimals used for price values
     * @return The decimal precision (typically 18)
     */
    function decimals() external view returns (uint8);
}

/**
 * @title IChainlinkAggregator
 * @notice Minimal interface for Chainlink price feeds
 */
interface IChainlinkAggregator {
    function latestRoundData()
        external
        view
        returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound);

    function decimals() external view returns (uint8);

    function description() external view returns (string memory);
}

/**
 * @title IUniswapV3Pool
 * @notice Minimal interface for Uniswap V3 pool TWAP
 */
interface IUniswapV3Pool {
    function observe(uint32[] calldata secondsAgos)
        external
        view
        returns (int56[] memory tickCumulatives, uint160[] memory secondsPerLiquidityCumulativeX128s);

    function token0() external view returns (address);
    function token1() external view returns (address);
    function fee() external view returns (uint24);
    function slot0()
        external
        view
        returns (
            uint160 sqrtPriceX96,
            int24 tick,
            uint16 observationIndex,
            uint16 observationCardinality,
            uint16 observationCardinalityNext,
            uint8 feeProtocol,
            bool unlocked
        );
}
