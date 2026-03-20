// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../src/core/Factory.sol";
import "../src/core/Agency.sol";
import "../src/core/App.sol";
import "../src/core/ChainlinkOracle.sol";
import "../src/core/UniswapRouter.sol";
import "../src/libraries/UAMMMath.sol";
import "../src/interfaces/IPriceOracle.sol";
import "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/**
 * @title MockERC20
 * @notice Mock ERC20 token for testing
 */
contract MockERC20 is ERC20 {
    uint8 private _decimals;

    constructor(string memory name, string memory symbol, uint8 decimals_) ERC20(name, symbol) {
        _decimals = decimals_;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function decimals() public view override returns (uint8) {
        return _decimals;
    }
}

/**
 * @title MockChainlinkAggregator
 * @notice Mock Chainlink price feed for testing
 */
contract MockChainlinkAggregator {
    int256 public price;
    uint8 public decimals;
    uint256 public updatedAt;

    constructor(int256 _price, uint8 _decimals) {
        price = _price;
        decimals = _decimals;
        updatedAt = block.timestamp;
    }

    function setPrice(int256 _price) external {
        price = _price;
        updatedAt = block.timestamp;
    }

    function latestRoundData() external view returns (
        uint80 roundId,
        int256 answer,
        uint256 startedAt,
        uint256 _updatedAt,
        uint80 answeredInRound
    ) {
        return (1, price, block.timestamp, updatedAt, 1);
    }

    function description() external pure returns (string memory) {
        return "Mock Price Feed";
    }
}

/**
 * @title UAMMMathTest
 * @notice Tests for the UAMM math library
 */
contract UAMMMathTest is Test {
    uint256 constant PRECISION = 1e18;

    function test_calculateOutput_noSlippage() public pure {
        // When pool is above target, no slippage
        uint256 amountIn = 100 * PRECISION;
        uint256 exchangeRate = PRECISION; // 1:1
        uint256 poolBalance = 1000 * PRECISION;
        uint256 targetBalance = 500 * PRECISION;

        uint256 output = UAMMMath.calculateOutput(amountIn, exchangeRate, poolBalance, targetBalance);

        // Should get fair output (no slippage)
        assertEq(output, amountIn, "Should get 1:1 output when above target");
    }

    function test_calculateOutput_withSlippage() public pure {
        // When pool is below target, slippage applies
        uint256 amountIn = 100 * PRECISION;
        uint256 exchangeRate = PRECISION;
        uint256 poolBalance = 500 * PRECISION;
        uint256 targetBalance = 1000 * PRECISION; // Pool below target

        uint256 output = UAMMMath.calculateOutput(amountIn, exchangeRate, poolBalance, targetBalance);

        // Should get less than fair output due to slippage
        assertLt(output, amountIn, "Should get less output when below target");
        assertGt(output, 0, "Output should be positive");
    }

    function test_calculateOutput_boundedness() public pure {
        // Output should never exceed pool balance
        uint256 amountIn = 10000 * PRECISION; // Large input
        uint256 exchangeRate = PRECISION;
        uint256 poolBalance = 100 * PRECISION;
        uint256 targetBalance = 50 * PRECISION;

        uint256 output = UAMMMath.calculateOutput(amountIn, exchangeRate, poolBalance, targetBalance);

        assertLt(output, poolBalance, "Output must be less than pool balance");
    }

    function test_calculateSlippage() public pure {
        uint256 amountIn = 100 * PRECISION;
        uint256 amountOut = 95 * PRECISION;
        uint256 exchangeRate = PRECISION;

        uint256 slippage = UAMMMath.calculateSlippage(amountIn, amountOut, exchangeRate);

        // 5% slippage
        assertEq(slippage, 5 * PRECISION / 100, "Should calculate 5% slippage");
    }

    function test_applyFee() public pure {
        uint256 amount = 1000 * PRECISION;
        uint256 feeBps = 30; // 0.3%

        (uint256 netAmount, uint256 fee) = UAMMMath.applyFee(amount, feeBps);

        assertEq(fee, 3 * PRECISION, "Fee should be 0.3% of amount");
        assertEq(netAmount, 997 * PRECISION, "Net should be 99.7% of amount");
    }

    function testFuzz_calculateOutput_alwaysBounded(
        uint256 amountIn,
        uint256 poolBalance,
        uint256 targetBalance
    ) public pure {
        // Bound inputs to reasonable ranges
        amountIn = bound(amountIn, 1, 1e30);
        poolBalance = bound(poolBalance, 1, 1e30);
        targetBalance = bound(targetBalance, 0, 1e30);

        uint256 exchangeRate = PRECISION;

        uint256 output = UAMMMath.calculateOutput(amountIn, exchangeRate, poolBalance, targetBalance);

        // Output must always be less than pool balance
        assertLt(output, poolBalance, "Output boundedness violated");
    }
}

/**
 * @title ChainlinkOracleTest
 * @notice Tests for the Chainlink oracle adapter
 */
contract ChainlinkOracleTest is Test {
    ChainlinkOracle oracle;
    MockChainlinkAggregator mockFeed;
    address constant MOCK_TOKEN = address(0x1234);

    function setUp() public {
        oracle = new ChainlinkOracle(address(0), 1 hours, address(this));
        mockFeed = new MockChainlinkAggregator(2000e8, 8); // $2000 with 8 decimals

        oracle.setAggregator(MOCK_TOKEN, address(mockFeed));
    }

    function test_getPrice() public view {
        (uint256 price, ) = oracle.getPrice(MOCK_TOKEN);

        // Should normalize to 18 decimals
        assertEq(price, 2000e18, "Price should be normalized to 18 decimals");
    }

    function test_getPrice_unsupportedToken() public {
        vm.expectRevert(abi.encodeWithSelector(ChainlinkOracle.UnsupportedToken.selector, address(0x5678)));
        oracle.getPrice(address(0x5678));
    }

    function test_supportsToken() public view {
        assertTrue(oracle.supportsToken(MOCK_TOKEN), "Should support registered token");
        assertFalse(oracle.supportsToken(address(0x5678)), "Should not support unregistered token");
    }

    function test_getExchangeRate() public {
        // Add another token
        MockChainlinkAggregator mockFeed2 = new MockChainlinkAggregator(1e8, 8); // $1
        address token2 = address(0x5678);
        oracle.setAggregator(token2, address(mockFeed2));

        uint256 rate = oracle.getExchangeRate(MOCK_TOKEN, token2);

        // $2000 / $1 = 2000
        assertEq(rate, 2000e18, "Exchange rate should be 2000");
    }
}

/**
 * @title FactoryTest
 * @notice Tests for the Factory contract
 */
contract FactoryTest is Test {
    Factory factory;
    ChainlinkOracle oracle;
    MockChainlinkAggregator mockFeed;

    address owner = address(this);
    address feeRecipient = address(0x1111);

    function setUp() public {
        // Deploy oracle
        oracle = new ChainlinkOracle(address(0), 1 hours, owner);
        mockFeed = new MockChainlinkAggregator(2000e8, 8);
        oracle.setAggregator(address(0), address(mockFeed)); // ETH price

        // Deploy factory
        factory = new Factory(feeRecipient, 30, owner);
    }

    function test_createPool() public {
        IERC7527Factory.PoolParams memory params = IERC7527Factory.PoolParams({
            baseCurrency: address(0),
            priceOracle: address(oracle),
            targetBalance: 100 ether,
            protocolFee: 30,
            name: "Test Position",
            symbol: "TEST"
        });

        (address agency, address app) = factory.createPool(params);

        assertTrue(agency != address(0), "Agency should be deployed");
        assertTrue(app != address(0), "App should be deployed");
        assertTrue(factory.isValidAgency(agency), "Agency should be valid");
        assertEq(factory.poolCount(), 1, "Pool count should be 1");
    }

    function test_createPool_invalidOracle() public {
        IERC7527Factory.PoolParams memory params = IERC7527Factory.PoolParams({
            baseCurrency: address(0),
            priceOracle: address(0), // Invalid
            targetBalance: 100 ether,
            protocolFee: 30,
            name: "Test",
            symbol: "TEST"
        });

        vm.expectRevert("Invalid oracle");
        factory.createPool(params);
    }

    function test_setFeeRecipient() public {
        address newRecipient = address(0x2222);
        factory.setFeeRecipient(newRecipient);
        assertEq(factory.feeRecipient(), newRecipient, "Fee recipient should be updated");
    }

    function test_setFeeRecipient_onlyOwner() public {
        vm.prank(address(0x9999));
        vm.expectRevert();
        factory.setFeeRecipient(address(0x2222));
    }
}

/**
 * @title AgencyTest
 * @notice Tests for the Agency contract
 */
contract AgencyTest is Test {
    Factory factory;
    ChainlinkOracle oracle;
    MockChainlinkAggregator mockFeed;
    Agency agency;
    App app;

    address owner = address(this);
    address user = address(0x1234);

    function setUp() public {
        // Deploy oracle
        oracle = new ChainlinkOracle(address(0), 1 hours, owner);
        mockFeed = new MockChainlinkAggregator(2000e8, 8);
        oracle.setAggregator(address(0), address(mockFeed));

        // Deploy factory and create pool
        factory = new Factory(owner, 30, owner);

        IERC7527Factory.PoolParams memory params = IERC7527Factory.PoolParams({
            baseCurrency: address(0),
            priceOracle: address(oracle),
            targetBalance: 100 ether,
            protocolFee: 30,
            name: "Test Position",
            symbol: "TEST"
        });

        (address agencyAddr, address appAddr) = factory.createPool(params);
        agency = Agency(payable(agencyAddr));
        app = App(appAddr);

        // Fund user
        vm.deal(user, 1000 ether);
    }

    function test_wrap() public {
        uint256 amount = 10 ether;

        // Get expected premium
        bytes memory data = abi.encode(amount);
        (uint256 premium, uint256 fee) = agency.getWrapOracle(data);

        uint256 totalRequired = premium;

        // Wrap
        vm.prank(user);
        bytes memory wrapData = abi.encode(amount, "");
        uint256 tokenId = agency.wrap{value: totalRequired}(user, wrapData);

        // Verify
        assertEq(tokenId, 1, "Should mint token ID 1");
        assertEq(app.ownerOf(tokenId), user, "User should own the token");
        assertEq(app.balanceOf(user), 1, "User should have 1 NFT");

        (uint256 posAmount, , ) = app.getPosition(tokenId);
        assertEq(posAmount, amount, "Position should have correct amount");
    }

    function test_unwrap() public {
        // First wrap
        uint256 amount = 10 ether;
        bytes memory data = abi.encode(amount);
        (uint256 premium, ) = agency.getWrapOracle(data);

        vm.prank(user);
        bytes memory wrapData = abi.encode(amount, "");
        uint256 tokenId = agency.wrap{value: premium}(user, wrapData);

        uint256 balanceBefore = user.balance;

        // Now unwrap
        vm.prank(user);
        agency.unwrap(user, tokenId, "");

        // Verify
        uint256 balanceAfter = user.balance;
        assertGt(balanceAfter, balanceBefore, "User should receive ETH back");

        vm.expectRevert();
        app.ownerOf(tokenId); // Token should be burned
    }

    function test_getPoolBalance() public view {
        uint256 balance = agency.getPoolBalance();
        assertEq(balance, 0, "Initial pool balance should be 0");
    }

    function test_wrap_insufficientETH() public {
        uint256 amount = 10 ether;
        bytes memory data = abi.encode(amount);
        (uint256 premium, ) = agency.getWrapOracle(data);

        vm.prank(user);
        bytes memory wrapData = abi.encode(amount, "");
        vm.expectRevert("Insufficient ETH");
        agency.wrap{value: premium - 1}(user, wrapData);
    }
}

/**
 * @title AppTest
 * @notice Tests for the App contract
 */
contract AppTest is Test {
    App app;
    address mockAgency = address(0x1111);

    function setUp() public {
        app = new App("Test Position", "TEST");
        app.initialize(mockAgency);
    }

    function test_initialize() public view {
        assertEq(app.getAgency(), mockAgency, "Agency should be set");
    }

    function test_initialize_onlyOnce() public {
        vm.expectRevert("Already initialized");
        app.initialize(address(0x2222));
    }

    function test_mint_onlyAgency() public {
        vm.prank(address(0x9999));
        vm.expectRevert("App: caller is not the Agency");
        app.mint(address(0x1234), abi.encode(100e18, 1e18, ""));
    }

    function test_mint() public {
        vm.prank(mockAgency);
        uint256 tokenId = app.mint(address(0x1234), abi.encode(100e18, 2000e18, ""));

        assertEq(tokenId, 1, "Should mint token ID 1");
        assertEq(app.ownerOf(1), address(0x1234), "Should mint to correct address");

        (uint256 amount, uint256 mintPrice, uint256 mintTimestamp) = app.getPosition(1);
        assertEq(amount, 100e18, "Amount should match");
        assertEq(mintPrice, 2000e18, "Mint price should match");
        assertEq(mintTimestamp, block.timestamp, "Timestamp should match");
    }

    function test_burn() public {
        vm.prank(mockAgency);
        uint256 tokenId = app.mint(address(0x1234), abi.encode(100e18, 2000e18, ""));

        vm.prank(mockAgency);
        app.burn(tokenId, "");

        vm.expectRevert();
        app.ownerOf(tokenId);
    }

    function test_tokenURI() public {
        vm.prank(mockAgency);
        uint256 tokenId = app.mint(address(0x1234), abi.encode(100e18, 2000e18, ""));

        string memory uri = app.tokenURI(tokenId);
        assertTrue(bytes(uri).length > 0, "Token URI should not be empty");
        // Should start with data:application/json;base64,
        assertTrue(
            _startsWith(uri, "data:application/json;base64,"),
            "Should be a data URI"
        );
    }

    function _startsWith(string memory str, string memory prefix) internal pure returns (bool) {
        bytes memory strBytes = bytes(str);
        bytes memory prefixBytes = bytes(prefix);
        if (strBytes.length < prefixBytes.length) return false;
        for (uint256 i = 0; i < prefixBytes.length; i++) {
            if (strBytes[i] != prefixBytes[i]) return false;
        }
        return true;
    }
}

/**
 * @title IntegrationTest
 * @notice End-to-end integration tests
 */
contract IntegrationTest is Test {
    Factory factory;
    ChainlinkOracle oracle;
    MockChainlinkAggregator mockFeed;
    UniswapRouter router;
    MockERC20 weth;

    Agency agency;
    App app;

    address owner = address(this);
    address user1 = address(0x1111);
    address user2 = address(0x2222);

    function setUp() public {
        // Deploy mock WETH
        weth = new MockERC20("Wrapped ETH", "WETH", 18);

        // Deploy oracle
        oracle = new ChainlinkOracle(address(0), 1 hours, owner);
        mockFeed = new MockChainlinkAggregator(2000e8, 8);
        oracle.setAggregator(address(0), address(mockFeed));

        // Deploy factory
        factory = new Factory(owner, 30, owner);

        // Deploy router
        router = new UniswapRouter(address(factory), address(weth));

        // Create pool
        IERC7527Factory.PoolParams memory params = IERC7527Factory.PoolParams({
            baseCurrency: address(0),
            priceOracle: address(oracle),
            targetBalance: 100 ether,
            protocolFee: 30,
            name: "Test Position",
            symbol: "TEST"
        });

        (address agencyAddr, address appAddr) = factory.createPool(params);
        agency = Agency(payable(agencyAddr));
        app = App(appAddr);

        // Fund users
        vm.deal(user1, 1000 ether);
        vm.deal(user2, 1000 ether);
    }

    function test_fullLifecycle() public {
        // User 1 wraps ETH
        uint256 wrapAmount = 10 ether;
        bytes memory data = abi.encode(wrapAmount);
        (uint256 premium, ) = agency.getWrapOracle(data);

        vm.prank(user1);
        bytes memory wrapData = abi.encode(wrapAmount, "");
        uint256 tokenId = agency.wrap{value: premium}(user1, wrapData);

        // Verify position
        assertEq(app.ownerOf(tokenId), user1, "User1 should own position");
        assertEq(app.totalSupply(), 1, "Should have 1 position");

        // User 1 transfers to User 2
        vm.prank(user1);
        app.transferFrom(user1, user2, tokenId);
        assertEq(app.ownerOf(tokenId), user2, "User2 should now own position");

        // User 2 unwraps
        uint256 user2BalanceBefore = user2.balance;

        vm.prank(user2);
        agency.unwrap(user2, tokenId, "");

        uint256 user2BalanceAfter = user2.balance;
        assertGt(user2BalanceAfter, user2BalanceBefore, "User2 should receive ETH");
        assertEq(app.totalSupply(), 0, "Should have 0 positions after unwrap");
    }

    function test_multiplePositions() public {
        // User 1 creates multiple positions
        uint256[] memory tokenIds = new uint256[](3);

        for (uint256 i = 0; i < 3; i++) {
            uint256 amount = (i + 1) * 5 ether;
            bytes memory data = abi.encode(amount);
            (uint256 premium, ) = agency.getWrapOracle(data);

            vm.prank(user1);
            bytes memory wrapData = abi.encode(amount, "");
            tokenIds[i] = agency.wrap{value: premium}(user1, wrapData);
        }

        assertEq(app.balanceOf(user1), 3, "User1 should have 3 positions");
        assertEq(app.totalSupply(), 3, "Total supply should be 3");

        // Unwrap middle position
        vm.prank(user1);
        agency.unwrap(user1, tokenIds[1], "");

        assertEq(app.balanceOf(user1), 2, "User1 should have 2 positions");
    }

    function test_priceChange() public {
        // User wraps at initial price
        uint256 wrapAmount = 10 ether;
        bytes memory data = abi.encode(wrapAmount);
        (uint256 premium1, ) = agency.getWrapOracle(data);

        vm.prank(user1);
        bytes memory wrapData = abi.encode(wrapAmount, "");
        uint256 tokenId = agency.wrap{value: premium1}(user1, wrapData);

        // Price increases 50%
        mockFeed.setPrice(3000e8);

        // Get unwrap quote - should reflect price change in slippage calculation
        bytes memory unwrapData = abi.encode(tokenId);
        (uint256 unwrapPremium, ) = agency.getUnwrapOracle(unwrapData);

        // Unwrap and check
        uint256 balanceBefore = user1.balance;
        vm.prank(user1);
        agency.unwrap(user1, tokenId, "");
        uint256 received = user1.balance - balanceBefore;

        assertTrue(received > 0, "Should receive some ETH back");
    }
}
