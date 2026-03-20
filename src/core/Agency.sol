// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "../interfaces/IERC7527Agency.sol";
import "../interfaces/IERC7527App.sol";
import "../interfaces/IPriceOracle.sol";
import "../libraries/UAMMMath.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/**
 * @title Agency
 * @notice ERC-7527 Agency contract implementing the UAMM (Price Oracle AMM)
 * @dev The Agency serves as the liquidity pool that:
 *      - Holds base currency (ERC-20 or ETH)
 *      - Provides wrap/unwrap oracle pricing using UAMM slippage formulas
 *      - Is mutually bounded to an App contract for NFT minting/burning
 *      - Uses external price oracles for fair value determination
 */
contract Agency is IERC7527Agency, ReentrancyGuard {
    using SafeERC20 for IERC20;
    using UAMMMath for uint256;

    /// @notice The bounded App contract
    address public immutable app;

    /// @notice Base currency (address(0) for ETH)
    address public immutable baseCurrency;

    /// @notice Price oracle for fair value
    IPriceOracle public priceOracle;

    /// @notice Target balance for slippage calculations
    uint256 public targetBalance;

    /// @notice Protocol fee in basis points (e.g., 30 = 0.3%)
    uint256 public protocolFee;

    /// @notice Fee recipient address
    address public feeRecipient;

    /// @notice Total collected fees
    uint256 public accumulatedFees;

    /// @notice Wrapped token for pricing (if different from base)
    address public wrappedToken;

    /// @notice Maximum staleness for oracle prices
    uint256 public constant MAX_PRICE_AGE = 1 hours;

    /// @notice Precision for calculations
    uint256 private constant PRECISION = 1e18;

    /// @notice Modifier to restrict access to the bounded App
    modifier onlyApp() {
        require(msg.sender == app, "Agency: caller is not the App");
        _;
    }

    /**
     * @notice Constructor
     * @param _app The bounded App contract address
     * @param _baseCurrency Base currency (address(0) for ETH)
     * @param _priceOracle Price oracle contract
     * @param _targetBalance Initial target balance
     * @param _protocolFee Protocol fee in basis points
     * @param _feeRecipient Fee recipient address
     * @param _wrappedToken Token to use for oracle pricing
     */
    constructor(
        address _app,
        address _baseCurrency,
        address _priceOracle,
        uint256 _targetBalance,
        uint256 _protocolFee,
        address _feeRecipient,
        address _wrappedToken
    ) {
        require(_app != address(0), "Invalid app");
        require(_priceOracle != address(0), "Invalid oracle");
        require(_protocolFee <= 1000, "Fee too high"); // Max 10%

        app = _app;
        baseCurrency = _baseCurrency;
        priceOracle = IPriceOracle(_priceOracle);
        targetBalance = _targetBalance;
        protocolFee = _protocolFee;
        feeRecipient = _feeRecipient;
        wrappedToken = _wrappedToken;
    }

    /**
     * @inheritdoc IERC7527Agency
     */
    function getWrapOracle(bytes calldata data) external view override returns (uint256 premium, uint256 fee) {
        // Decode the amount from data
        uint256 amount = abi.decode(data, (uint256));

        // Get current exchange rate from oracle
        uint256 exchangeRate = _getExchangeRate();

        // For WRAP (deposit): Always use fair price
        // Slippage only applies to UNWRAP (withdrawal) to protect the pool
        // When depositing, we're ADDING to the pool, so no slippage penalty needed
        premium = (amount * PRECISION) / exchangeRate;

        // Apply protocol fee
        fee = (premium * protocolFee) / 10000;
        premium = premium + fee;
    }

    /**
     * @inheritdoc IERC7527Agency
     */
    function getUnwrapOracle(bytes calldata data) external view override returns (uint256 premium, uint256 fee) {
        // Decode the token ID to get position value
        uint256 tokenId = abi.decode(data, (uint256));

        // Get position data from App
        (uint256 positionAmount, , ) = IERC7527App(app).getPosition(tokenId);

        // Get current exchange rate from oracle
        uint256 exchangeRate = _getExchangeRate();

        // Calculate the output using UAMM formula
        uint256 poolBalance = getPoolBalance();

        premium = UAMMMath.calculateOutput(
            positionAmount,
            exchangeRate,
            poolBalance,
            targetBalance
        );

        // Apply protocol fee
        fee = (premium * protocolFee) / 10000;
        premium = premium - fee;
    }

    /**
     * @inheritdoc IERC7527Agency
     */
    function wrap(address to, bytes calldata data) external payable override nonReentrant returns (uint256 tokenId) {
        // Decode amount from data
        (uint256 amount, bytes memory extraData) = abi.decode(data, (uint256, bytes));

        // Get oracle price and calculate premium
        uint256 exchangeRate = _getExchangeRate();

        // For WRAP (deposit): Always use fair price
        // Slippage only applies to UNWRAP (withdrawal) to protect the pool
        uint256 premium = (amount * PRECISION) / exchangeRate;

        uint256 fee = (premium * protocolFee) / 10000;
        uint256 totalRequired = premium + fee;

        // Collect payment
        if (baseCurrency == address(0)) {
            require(msg.value >= totalRequired, "Insufficient ETH");
            // Refund excess
            if (msg.value > totalRequired) {
                (bool success, ) = payable(msg.sender).call{value: msg.value - totalRequired}("");
                require(success, "ETH refund failed");
            }
        } else {
            IERC20(baseCurrency).safeTransferFrom(msg.sender, address(this), totalRequired);
        }

        // Accumulate fees
        accumulatedFees += fee;

        // Update target balance
        targetBalance += premium;

        // Mint position NFT through App
        bytes memory mintData = abi.encode(amount, exchangeRate, extraData);
        tokenId = IERC7527App(app).mint(to, mintData);

        emit Wrap(to, tokenId, premium, fee);
    }

    /**
     * @inheritdoc IERC7527Agency
     */
    function unwrap(address to, uint256 tokenId, bytes calldata data) external override nonReentrant {
        // Verify ownership
        require(IERC721(app).ownerOf(tokenId) == msg.sender, "Not token owner");

        // Get position data
        (uint256 positionAmount, , ) = IERC7527App(app).getPosition(tokenId);

        // Get oracle price and calculate premium
        uint256 exchangeRate = _getExchangeRate();
        uint256 poolBalance = getPoolBalance();

        uint256 premium = UAMMMath.calculateOutput(
            positionAmount,
            exchangeRate,
            poolBalance,
            targetBalance
        );

        uint256 fee = (premium * protocolFee) / 10000;
        uint256 netPremium = premium - fee;

        // Accumulate fees
        accumulatedFees += fee;

        // Update target balance
        if (targetBalance > premium) {
            targetBalance -= premium;
        } else {
            targetBalance = 0;
        }

        // Burn position NFT through App
        IERC7527App(app).burn(tokenId, data);

        // Transfer funds to user
        if (baseCurrency == address(0)) {
            (bool success, ) = payable(to).call{value: netPremium}("");
            require(success, "ETH transfer failed");
        } else {
            IERC20(baseCurrency).safeTransfer(to, netPremium);
        }

        emit Unwrap(to, tokenId, netPremium, fee);
    }

    /**
     * @inheritdoc IERC7527Agency
     */
    function getApp() external view override returns (address) {
        return app;
    }

    /**
     * @inheritdoc IERC7527Agency
     */
    function getBaseCurrency() external view override returns (address) {
        return baseCurrency;
    }

    /**
     * @inheritdoc IERC7527Agency
     */
    function getPoolBalance() public view override returns (uint256) {
        if (baseCurrency == address(0)) {
            return address(this).balance - accumulatedFees;
        } else {
            return IERC20(baseCurrency).balanceOf(address(this)) - accumulatedFees;
        }
    }

    /**
     * @inheritdoc IERC7527Agency
     */
    function getTargetBalance() external view override returns (uint256) {
        return targetBalance;
    }

    /**
     * @notice Withdraw accumulated fees
     */
    function withdrawFees() external {
        require(msg.sender == feeRecipient, "Not fee recipient");
        require(accumulatedFees > 0, "No fees to withdraw");

        uint256 fees = accumulatedFees;
        accumulatedFees = 0;

        if (baseCurrency == address(0)) {
            (bool success, ) = payable(feeRecipient).call{value: fees}("");
            require(success, "ETH transfer failed");
        } else {
            IERC20(baseCurrency).safeTransfer(feeRecipient, fees);
        }
    }

    /**
     * @notice Get the current exchange rate from oracle
     * @return rate The exchange rate with PRECISION decimals
     */
    function _getExchangeRate() internal view returns (uint256 rate) {
        if (wrappedToken == address(0) || wrappedToken == baseCurrency) {
            // 1:1 rate when same token or ETH
            return PRECISION;
        }

        // Get price from oracle
        (uint256 price, uint256 updatedAt) = priceOracle.getPrice(wrappedToken);
        require(block.timestamp - updatedAt <= MAX_PRICE_AGE, "Stale price");

        return price;
    }

    /**
     * @notice Update the price oracle
     * @param newOracle New oracle address
     */
    function updateOracle(address newOracle) external {
        require(msg.sender == feeRecipient, "Not authorized");
        require(newOracle != address(0), "Invalid oracle");
        priceOracle = IPriceOracle(newOracle);
    }

    /**
     * @notice Update the fee recipient
     * @param newRecipient New fee recipient address
     */
    function updateFeeRecipient(address newRecipient) external {
        require(msg.sender == feeRecipient, "Not authorized");
        require(newRecipient != address(0), "Invalid recipient");
        feeRecipient = newRecipient;
    }

    /**
     * @notice Receive ETH
     */
    receive() external payable {}
}
