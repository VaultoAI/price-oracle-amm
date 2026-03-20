// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/**
 * @title IERC7527Agency
 * @notice Interface for the ERC-7527 Agency contract (Vault/Pool)
 * @dev The Agency serves as the liquidity pool that provides wrap/unwrap oracle pricing
 *      using the UAMM slippage formulas. It holds ERC-20/ETH premiums and executes
 *      wrap/unwrap operations with the bounded App contract.
 */
interface IERC7527Agency {
    /**
     * @notice Emitted when tokens are wrapped (minted)
     * @param to Address receiving the minted NFT
     * @param tokenId The minted token ID
     * @param premium Amount of base currency paid
     * @param fee Protocol fee charged
     */
    event Wrap(
        address indexed to,
        uint256 indexed tokenId,
        uint256 premium,
        uint256 fee
    );

    /**
     * @notice Emitted when tokens are unwrapped (burned)
     * @param to Address receiving the base currency
     * @param tokenId The burned token ID
     * @param premium Amount of base currency returned
     * @param fee Protocol fee charged
     */
    event Unwrap(
        address indexed to,
        uint256 indexed tokenId,
        uint256 premium,
        uint256 fee
    );

    /**
     * @notice Get the wrap (buy/mint) oracle price
     * @param data Additional parameters for price calculation
     * @return premium The amount of base currency required
     * @return fee The protocol fee to be charged
     */
    function getWrapOracle(bytes calldata data) external view returns (uint256 premium, uint256 fee);

    /**
     * @notice Get the unwrap (sell/burn) oracle price
     * @param data Additional parameters for price calculation
     * @return premium The amount of base currency to be returned
     * @return fee The protocol fee to be charged
     */
    function getUnwrapOracle(bytes calldata data) external view returns (uint256 premium, uint256 fee);

    /**
     * @notice Wrap base currency into an NFT position
     * @param to Address to receive the minted NFT
     * @param data Additional parameters (e.g., token ID specification)
     * @return tokenId The minted token ID
     */
    function wrap(address to, bytes calldata data) external payable returns (uint256 tokenId);

    /**
     * @notice Unwrap an NFT position back to base currency
     * @param to Address to receive the base currency
     * @param tokenId The token ID to burn
     * @param data Additional parameters
     */
    function unwrap(address to, uint256 tokenId, bytes calldata data) external;

    /**
     * @notice Get the bounded App contract address
     * @return The App contract address
     */
    function getApp() external view returns (address);

    /**
     * @notice Get the base currency (ERC-20 token or ETH)
     * @return token The base currency address (address(0) for ETH)
     */
    function getBaseCurrency() external view returns (address token);

    /**
     * @notice Get the current pool balance
     * @return The total base currency held in the Agency
     */
    function getPoolBalance() external view returns (uint256);

    /**
     * @notice Get the target balance for slippage calculations
     * @return The target investment balance (TB)
     */
    function getTargetBalance() external view returns (uint256);
}
