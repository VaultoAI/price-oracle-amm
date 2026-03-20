// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/**
 * @title IUniswapInterop
 * @notice Interface for Uniswap-compatible swap operations
 * @dev Enables the Price Oracle AMM to be used through Uniswap routers and aggregators
 */
interface IUniswapInterop {
    /**
     * @notice Swap exact tokens for tokens
     * @param amountIn The amount of input tokens
     * @param amountOutMin Minimum amount of output tokens
     * @param path Array of token addresses [tokenIn, tokenOut]
     * @param to Recipient of the output tokens
     * @param deadline Transaction deadline
     * @return amounts Array of amounts [amountIn, amountOut]
     */
    function swapExactTokensForTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external returns (uint256[] memory amounts);

    /**
     * @notice Swap tokens for exact tokens
     * @param amountOut The exact amount of output tokens
     * @param amountInMax Maximum amount of input tokens
     * @param path Array of token addresses [tokenIn, tokenOut]
     * @param to Recipient of the output tokens
     * @param deadline Transaction deadline
     * @return amounts Array of amounts [amountIn, amountOut]
     */
    function swapTokensForExactTokens(
        uint256 amountOut,
        uint256 amountInMax,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external returns (uint256[] memory amounts);

    /**
     * @notice Swap exact ETH for tokens
     * @param amountOutMin Minimum amount of output tokens
     * @param path Array of token addresses [WETH, tokenOut]
     * @param to Recipient of the output tokens
     * @param deadline Transaction deadline
     * @return amounts Array of amounts [amountIn, amountOut]
     */
    function swapExactETHForTokens(
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external payable returns (uint256[] memory amounts);

    /**
     * @notice Swap exact tokens for ETH
     * @param amountIn The amount of input tokens
     * @param amountOutMin Minimum amount of ETH
     * @param path Array of token addresses [tokenIn, WETH]
     * @param to Recipient of ETH
     * @param deadline Transaction deadline
     * @return amounts Array of amounts [amountIn, amountOut]
     */
    function swapExactTokensForETH(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external returns (uint256[] memory amounts);

    /**
     * @notice Get the output amount for a given input
     * @param amountIn The input amount
     * @param path Array of token addresses
     * @return amounts Array of amounts along the path
     */
    function getAmountsOut(uint256 amountIn, address[] calldata path)
        external
        view
        returns (uint256[] memory amounts);

    /**
     * @notice Get the input amount for a desired output
     * @param amountOut The desired output amount
     * @param path Array of token addresses
     * @return amounts Array of amounts along the path
     */
    function getAmountsIn(uint256 amountOut, address[] calldata path)
        external
        view
        returns (uint256[] memory amounts);
}

/**
 * @title IWETH
 * @notice Interface for Wrapped ETH
 */
interface IWETH {
    function deposit() external payable;
    function withdraw(uint256) external;
    function balanceOf(address) external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
    function approve(address, uint256) external returns (bool);
    function transferFrom(address, address, uint256) external returns (bool);
}
