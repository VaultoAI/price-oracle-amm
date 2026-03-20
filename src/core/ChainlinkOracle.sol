// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "../interfaces/IPriceOracle.sol";
import "@openzeppelin/contracts/access/Ownable.sol";

/**
 * @title ChainlinkOracle
 * @notice Price oracle adapter that uses Chainlink price feeds
 * @dev Aggregates multiple Chainlink feeds to provide token prices
 */
contract ChainlinkOracle is IPriceOracle, Ownable {
    /// @notice Mapping of token address to Chainlink aggregator
    mapping(address => IChainlinkAggregator) public aggregators;

    /// @notice Base currency for all prices (address(0) for ETH/USD)
    address public immutable override baseCurrency;

    /// @notice Maximum acceptable price age in seconds
    uint256 public maxPriceAge;

    /// @notice Decimals for price output
    uint8 public constant override decimals = 18;

    /// @notice ETH placeholder address
    address public constant ETH = address(0);

    event AggregatorUpdated(address indexed token, address indexed aggregator);
    event MaxPriceAgeUpdated(uint256 newMaxAge);

    error StalePrice(address token, uint256 updatedAt, uint256 maxAge);
    error UnsupportedToken(address token);
    error InvalidPrice(address token);

    /**
     * @notice Constructor
     * @param _baseCurrency Base currency address (address(0) for ETH)
     * @param _maxPriceAge Maximum acceptable price age
     * @param initialOwner Owner address
     */
    constructor(
        address _baseCurrency,
        uint256 _maxPriceAge,
        address initialOwner
    ) Ownable(initialOwner) {
        baseCurrency = _baseCurrency;
        maxPriceAge = _maxPriceAge;
    }

    /**
     * @notice Set or update a Chainlink aggregator for a token
     * @param token The token address
     * @param aggregator The Chainlink aggregator address
     */
    function setAggregator(address token, address aggregator) external onlyOwner {
        aggregators[token] = IChainlinkAggregator(aggregator);
        emit AggregatorUpdated(token, aggregator);
    }

    /**
     * @notice Set multiple aggregators at once
     * @param tokens Array of token addresses
     * @param _aggregators Array of aggregator addresses
     */
    function setAggregators(
        address[] calldata tokens,
        address[] calldata _aggregators
    ) external onlyOwner {
        require(tokens.length == _aggregators.length, "Length mismatch");
        for (uint256 i = 0; i < tokens.length; i++) {
            aggregators[tokens[i]] = IChainlinkAggregator(_aggregators[i]);
            emit AggregatorUpdated(tokens[i], _aggregators[i]);
        }
    }

    /**
     * @notice Update maximum price age
     * @param _maxPriceAge New maximum price age
     */
    function setMaxPriceAge(uint256 _maxPriceAge) external onlyOwner {
        maxPriceAge = _maxPriceAge;
        emit MaxPriceAgeUpdated(_maxPriceAge);
    }

    /**
     * @inheritdoc IPriceOracle
     */
    function getPrice(address token) public view override returns (uint256 price, uint256 updatedAt) {
        IChainlinkAggregator aggregator = aggregators[token];
        if (address(aggregator) == address(0)) revert UnsupportedToken(token);

        (
            uint80 roundId,
            int256 answer,
            ,
            uint256 _updatedAt,
            uint80 answeredInRound
        ) = aggregator.latestRoundData();

        // Validate the price data
        if (answer <= 0) revert InvalidPrice(token);
        if (answeredInRound < roundId) revert StalePrice(token, _updatedAt, maxPriceAge);

        // Normalize to 18 decimals
        uint8 feedDecimals = aggregator.decimals();
        if (feedDecimals < 18) {
            price = uint256(answer) * 10 ** (18 - feedDecimals);
        } else if (feedDecimals > 18) {
            price = uint256(answer) / 10 ** (feedDecimals - 18);
        } else {
            price = uint256(answer);
        }

        updatedAt = _updatedAt;
    }

    /**
     * @inheritdoc IPriceOracle
     */
    function getPriceWithStalenessCheck(
        address token,
        uint256 maxAge
    ) external view override returns (uint256 price) {
        uint256 updatedAt;
        (price, updatedAt) = getPrice(token);

        if (block.timestamp - updatedAt > maxAge) {
            revert StalePrice(token, updatedAt, maxAge);
        }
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

        if (priceOut == 0) revert InvalidPrice(tokenOut);

        // rate = priceIn / priceOut (with 18 decimal precision)
        rate = (priceIn * 1e18) / priceOut;
    }

    /**
     * @inheritdoc IPriceOracle
     */
    function supportsToken(address token) external view override returns (bool) {
        return address(aggregators[token]) != address(0);
    }
}
