// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "../interfaces/IUniswapInterop.sol";
import "../interfaces/IERC7527Agency.sol";
import "../interfaces/IERC7527Factory.sol";
import "../libraries/UAMMMath.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/**
 * @title UniswapRouter
 * @notice Uniswap-compatible router for the Price Oracle AMM
 * @dev Enables interoperability with Uniswap routers and aggregators
 *      by implementing standard swap interfaces
 */
contract UniswapRouter is IUniswapInterop, ReentrancyGuard {
    using SafeERC20 for IERC20;
    using UAMMMath for uint256;

    /// @notice Factory contract for validating pools
    IERC7527Factory public immutable factory;

    /// @notice WETH contract address
    address public immutable WETH;

    /// @notice Mapping of token pair to Agency pool
    mapping(bytes32 => address) public pools;

    /// @notice Precision for calculations
    uint256 private constant PRECISION = 1e18;

    event PoolRegistered(address indexed tokenA, address indexed tokenB, address indexed agency);
    event Swap(
        address indexed sender,
        address indexed tokenIn,
        address indexed tokenOut,
        uint256 amountIn,
        uint256 amountOut,
        address to
    );

    error DeadlineExpired();
    error InsufficientOutput();
    error ExcessiveInput();
    error InvalidPath();
    error PoolNotFound();

    /**
     * @notice Constructor
     * @param _factory Factory contract address
     * @param _weth WETH contract address
     */
    constructor(address _factory, address _weth) {
        require(_factory != address(0), "Invalid factory");
        require(_weth != address(0), "Invalid WETH");
        factory = IERC7527Factory(_factory);
        WETH = _weth;
    }

    /**
     * @notice Register a pool for a token pair
     * @param tokenA First token address
     * @param tokenB Second token address
     * @param agency Agency pool address
     */
    function registerPool(address tokenA, address tokenB, address agency) external {
        require(factory.isValidAgency(agency), "Invalid agency");

        bytes32 pairHash = _getPairHash(tokenA, tokenB);
        pools[pairHash] = agency;

        emit PoolRegistered(tokenA, tokenB, agency);
    }

    /**
     * @inheritdoc IUniswapInterop
     */
    function swapExactTokensForTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external override nonReentrant returns (uint256[] memory amounts) {
        if (block.timestamp > deadline) revert DeadlineExpired();
        if (path.length < 2) revert InvalidPath();

        amounts = getAmountsOut(amountIn, path);
        if (amounts[amounts.length - 1] < amountOutMin) revert InsufficientOutput();

        // Transfer tokens from sender
        IERC20(path[0]).safeTransferFrom(msg.sender, address(this), amountIn);

        // Execute swaps along the path
        _executeSwaps(path, amounts, to);

        emit Swap(msg.sender, path[0], path[path.length - 1], amountIn, amounts[amounts.length - 1], to);
    }

    /**
     * @inheritdoc IUniswapInterop
     */
    function swapTokensForExactTokens(
        uint256 amountOut,
        uint256 amountInMax,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external override nonReentrant returns (uint256[] memory amounts) {
        if (block.timestamp > deadline) revert DeadlineExpired();
        if (path.length < 2) revert InvalidPath();

        amounts = getAmountsIn(amountOut, path);
        if (amounts[0] > amountInMax) revert ExcessiveInput();

        // Transfer tokens from sender
        IERC20(path[0]).safeTransferFrom(msg.sender, address(this), amounts[0]);

        // Execute swaps along the path
        _executeSwaps(path, amounts, to);

        emit Swap(msg.sender, path[0], path[path.length - 1], amounts[0], amountOut, to);
    }

    /**
     * @inheritdoc IUniswapInterop
     */
    function swapExactETHForTokens(uint256 amountOutMin, address[] calldata path, address to, uint256 deadline)
        external
        payable
        override
        nonReentrant
        returns (uint256[] memory amounts)
    {
        if (block.timestamp > deadline) revert DeadlineExpired();
        if (path.length < 2 || path[0] != WETH) revert InvalidPath();

        amounts = getAmountsOut(msg.value, path);
        if (amounts[amounts.length - 1] < amountOutMin) revert InsufficientOutput();

        // Wrap ETH
        IWETH(WETH).deposit{value: msg.value}();

        // Execute swaps along the path
        _executeSwaps(path, amounts, to);

        emit Swap(msg.sender, path[0], path[path.length - 1], msg.value, amounts[amounts.length - 1], to);
    }

    /**
     * @inheritdoc IUniswapInterop
     */
    function swapExactTokensForETH(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external override nonReentrant returns (uint256[] memory amounts) {
        if (block.timestamp > deadline) revert DeadlineExpired();
        if (path.length < 2 || path[path.length - 1] != WETH) revert InvalidPath();

        amounts = getAmountsOut(amountIn, path);
        if (amounts[amounts.length - 1] < amountOutMin) revert InsufficientOutput();

        // Transfer tokens from sender
        IERC20(path[0]).safeTransferFrom(msg.sender, address(this), amountIn);

        // Execute swaps along the path (to this contract for unwrapping)
        _executeSwaps(path, amounts, address(this));

        // Unwrap WETH and send ETH
        IWETH(WETH).withdraw(amounts[amounts.length - 1]);
        (bool success,) = payable(to).call{value: amounts[amounts.length - 1]}("");
        require(success, "ETH transfer failed");

        emit Swap(msg.sender, path[0], path[path.length - 1], amountIn, amounts[amounts.length - 1], to);
    }

    /**
     * @inheritdoc IUniswapInterop
     */
    function getAmountsOut(uint256 amountIn, address[] calldata path)
        public
        view
        override
        returns (uint256[] memory amounts)
    {
        if (path.length < 2) revert InvalidPath();

        amounts = new uint256[](path.length);
        amounts[0] = amountIn;

        for (uint256 i = 0; i < path.length - 1; i++) {
            address agency = _getPool(path[i], path[i + 1]);
            if (agency == address(0)) revert PoolNotFound();

            // Get oracle quote for this hop
            bytes memory data = abi.encode(amounts[i]);
            (uint256 premium, uint256 fee) = IERC7527Agency(agency).getWrapOracle(data);
            amounts[i + 1] = premium - fee;
        }
    }

    /**
     * @inheritdoc IUniswapInterop
     */
    function getAmountsIn(uint256 amountOut, address[] calldata path)
        public
        view
        override
        returns (uint256[] memory amounts)
    {
        if (path.length < 2) revert InvalidPath();

        amounts = new uint256[](path.length);
        amounts[amounts.length - 1] = amountOut;

        for (uint256 i = path.length - 1; i > 0; i--) {
            address agency = _getPool(path[i - 1], path[i]);
            if (agency == address(0)) revert PoolNotFound();

            // Get oracle quote for this hop (inverse)
            bytes memory data = abi.encode(amounts[i]);
            (uint256 premium, uint256 fee) = IERC7527Agency(agency).getWrapOracle(data);
            amounts[i - 1] = premium + fee;
        }
    }

    /**
     * @notice Execute swaps along a path
     */
    function _executeSwaps(address[] calldata path, uint256[] memory amounts, address to) internal {
        for (uint256 i = 0; i < path.length - 1; i++) {
            address agency = _getPool(path[i], path[i + 1]);
            address recipient = i == path.length - 2 ? to : address(this);

            // Approve and wrap
            IERC20(path[i]).approve(agency, amounts[i]);

            bytes memory data = abi.encode(amounts[i + 1], "");
            IERC7527Agency(agency).wrap{value: 0}(recipient, data);
        }
    }

    /**
     * @notice Get pool for a token pair
     */
    function _getPool(address tokenA, address tokenB) internal view returns (address) {
        bytes32 pairHash = _getPairHash(tokenA, tokenB);
        return pools[pairHash];
    }

    /**
     * @notice Get canonical pair hash
     */
    function _getPairHash(address tokenA, address tokenB) internal pure returns (bytes32) {
        (address token0, address token1) = tokenA < tokenB ? (tokenA, tokenB) : (tokenB, tokenA);
        return keccak256(abi.encodePacked(token0, token1));
    }

    /**
     * @notice Receive ETH from WETH withdrawals
     */
    receive() external payable {}
}
