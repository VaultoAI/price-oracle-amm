// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "../interfaces/IERC7527Factory.sol";
import "./Agency.sol";
import "./App.sol";
import "@openzeppelin/contracts/access/Ownable.sol";

/**
 * @title Factory
 * @notice Factory contract for deploying ERC-7527 Agency/App pairs
 * @dev Creates bounded pairs of Agency (vault) and App (NFT) contracts
 *      for the Price Oracle AMM system
 */
contract Factory is IERC7527Factory, Ownable {
    /// @notice Array of all deployed pools
    Pool[] public pools;

    /// @notice Mapping to check if an address is a valid Agency
    mapping(address => bool) public override isValidAgency;

    /// @notice Protocol fee recipient
    address public override feeRecipient;

    /// @notice Default protocol fee in basis points
    uint256 public defaultProtocolFee;

    struct Pool {
        address agency;
        address app;
    }

    /**
     * @notice Constructor
     * @param _feeRecipient Initial fee recipient
     * @param _defaultProtocolFee Default protocol fee in basis points
     * @param initialOwner Owner address
     */
    constructor(
        address _feeRecipient,
        uint256 _defaultProtocolFee,
        address initialOwner
    ) Ownable(initialOwner) {
        require(_feeRecipient != address(0), "Invalid fee recipient");
        require(_defaultProtocolFee <= 1000, "Fee too high"); // Max 10%

        feeRecipient = _feeRecipient;
        defaultProtocolFee = _defaultProtocolFee;
    }

    /**
     * @inheritdoc IERC7527Factory
     */
    function createPool(PoolParams calldata params) external override returns (address agency, address app) {
        require(params.priceOracle != address(0), "Invalid oracle");

        // Use default fee if not specified
        uint256 fee = params.protocolFee > 0 ? params.protocolFee : defaultProtocolFee;
        require(fee <= 1000, "Fee too high");

        // Deploy App first (needs Agency address later)
        App newApp = new App(params.name, params.symbol);
        app = address(newApp);

        // Deploy Agency with App reference
        Agency newAgency = new Agency(
            app,
            params.baseCurrency,
            params.priceOracle,
            params.targetBalance,
            fee,
            feeRecipient,
            params.baseCurrency // wrappedToken same as base for now
        );
        agency = address(newAgency);

        // Initialize App with Agency reference
        newApp.initialize(agency);

        // Store pool info
        pools.push(Pool({
            agency: agency,
            app: app
        }));

        isValidAgency[agency] = true;

        emit PoolCreated(
            agency,
            app,
            params.baseCurrency,
            params.priceOracle,
            params.name,
            params.symbol
        );
    }

    /**
     * @inheritdoc IERC7527Factory
     */
    function poolCount() external view override returns (uint256) {
        return pools.length;
    }

    /**
     * @inheritdoc IERC7527Factory
     */
    function getPool(uint256 index) external view override returns (address agency, address app) {
        require(index < pools.length, "Index out of bounds");
        Pool memory pool = pools[index];
        return (pool.agency, pool.app);
    }

    /**
     * @inheritdoc IERC7527Factory
     */
    function setFeeRecipient(address recipient) external override onlyOwner {
        require(recipient != address(0), "Invalid recipient");
        feeRecipient = recipient;
    }

    /**
     * @notice Set default protocol fee
     * @param fee New default fee in basis points
     */
    function setDefaultProtocolFee(uint256 fee) external onlyOwner {
        require(fee <= 1000, "Fee too high");
        defaultProtocolFee = fee;
    }

    /**
     * @notice Get all pools
     * @return Array of Pool structs
     */
    function getAllPools() external view returns (Pool[] memory) {
        return pools;
    }
}
