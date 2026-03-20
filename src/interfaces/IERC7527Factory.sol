// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/**
 * @title IERC7527Factory
 * @notice Interface for deploying bounded App/Agency pairs
 * @dev The Factory creates new Price Oracle AMM pools with their associated NFT contracts
 */
interface IERC7527Factory {
    /**
     * @notice Emitted when a new Agency/App pair is created
     * @param agency The deployed Agency contract address
     * @param app The deployed App contract address
     * @param baseCurrency The base currency for the pool
     * @param oracle The price oracle address
     * @param name The pool/token name
     * @param symbol The pool/token symbol
     */
    event PoolCreated(
        address indexed agency,
        address indexed app,
        address indexed baseCurrency,
        address oracle,
        string name,
        string symbol
    );

    /**
     * @notice Pool configuration parameters
     */
    struct PoolParams {
        address baseCurrency;      // ERC-20 token or address(0) for ETH
        address priceOracle;       // Price oracle contract
        uint256 targetBalance;     // Initial target balance (TB)
        uint256 protocolFee;       // Protocol fee in basis points (e.g., 30 = 0.3%)
        string name;               // NFT collection name
        string symbol;             // NFT collection symbol
    }

    /**
     * @notice Create a new Price Oracle AMM pool
     * @param params Pool configuration parameters
     * @return agency The deployed Agency contract address
     * @return app The deployed App contract address
     */
    function createPool(PoolParams calldata params) external returns (address agency, address app);

    /**
     * @notice Get the number of pools created
     * @return The total number of pools
     */
    function poolCount() external view returns (uint256);

    /**
     * @notice Get pool addresses by index
     * @param index The pool index
     * @return agency The Agency contract address
     * @return app The App contract address
     */
    function getPool(uint256 index) external view returns (address agency, address app);

    /**
     * @notice Check if an address is a valid Agency created by this factory
     * @param agency The address to check
     * @return True if the address is a valid Agency
     */
    function isValidAgency(address agency) external view returns (bool);

    /**
     * @notice Get the protocol fee recipient
     * @return The address receiving protocol fees
     */
    function feeRecipient() external view returns (address);

    /**
     * @notice Set the protocol fee recipient (only owner)
     * @param recipient The new fee recipient address
     */
    function setFeeRecipient(address recipient) external;
}
