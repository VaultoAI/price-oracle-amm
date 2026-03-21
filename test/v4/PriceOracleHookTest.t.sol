// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console.sol";

import {IPoolManager} from "@v4-core/interfaces/IPoolManager.sol";
import {IHooks} from "@v4-core/interfaces/IHooks.sol";
import {PoolManager} from "@v4-core/PoolManager.sol";
import {PoolKey} from "@v4-core/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@v4-core/types/PoolId.sol";
import {Currency, CurrencyLibrary} from "@v4-core/types/Currency.sol";
import {BalanceDelta} from "@v4-core/types/BalanceDelta.sol";
import {BeforeSwapDelta, BeforeSwapDeltaLibrary} from "@v4-core/types/BeforeSwapDelta.sol";
import {Hooks} from "@v4-core/libraries/Hooks.sol";

import {PriceOracleHook} from "../../src/v4/PriceOracleHook.sol";
import {HookDeployer} from "../../src/v4/HookDeployer.sol";
import {AgencyV4Adapter} from "../../src/v4/AgencyV4Adapter.sol";
import {V4PoolFactory} from "../../src/v4/V4PoolFactory.sol";
import {IPriceOracle} from "../../src/interfaces/IPriceOracle.sol";
import {UAMMMath} from "../../src/libraries/UAMMMath.sol";

/**
 * @title MockPriceOracle
 * @notice Mock price oracle for testing
 */
contract MockPriceOracle is IPriceOracle {
    mapping(address => uint256) public prices;
    mapping(address => uint256) public updateTimes;

    function setPrice(address token, uint256 price) external {
        prices[token] = price;
        updateTimes[token] = block.timestamp;
    }

    function getPrice(address token) external view override returns (uint256 price, uint256 updatedAt) {
        return (prices[token], updateTimes[token]);
    }

    function getPriceWithStalenessCheck(address token, uint256) external view override returns (uint256 price) {
        return prices[token];
    }

    function getExchangeRate(address tokenIn, address tokenOut) external view override returns (uint256 rate) {
        uint256 priceIn = prices[tokenIn];
        uint256 priceOut = prices[tokenOut];
        if (priceOut == 0) return 1e18;
        return (priceIn * 1e18) / priceOut;
    }

    function supportsToken(address token) external view override returns (bool) {
        return prices[token] > 0;
    }

    function baseCurrency() external pure override returns (address) {
        return address(0);
    }

    function decimals() external pure override returns (uint8) {
        return 18;
    }
}

/**
 * @title MockERC20
 * @notice Mock ERC20 for testing
 */
contract MockERC20 {
    string public name;
    string public symbol;
    uint8 public decimals;
    uint256 public totalSupply;

    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    constructor(string memory _name, string memory _symbol, uint8 _decimals) {
        name = _name;
        symbol = _symbol;
        decimals = _decimals;
    }

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
        totalSupply += amount;
    }

    function burn(address from, uint256 amount) external {
        balanceOf[from] -= amount;
        totalSupply -= amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

/**
 * @title HookDeployerTest
 * @notice Tests for the HookDeployer contract
 */
contract HookDeployerTest is Test {
    HookDeployer deployer;
    MockPriceOracle oracle;
    PoolManager poolManager;

    function setUp() public {
        poolManager = new PoolManager(address(this));
        oracle = new MockPriceOracle();
        deployer = new HookDeployer();
    }

    function test_computeAddress() public view {
        bytes32 salt = bytes32(uint256(1));
        address computed = deployer.computeAddress(salt, poolManager, oracle, address(this));
        assertTrue(computed != address(0), "Should compute non-zero address");
    }

    function test_findValidSalt() public view {
        (bytes32 salt, address hookAddress) = deployer.findValidSalt(
            poolManager,
            oracle,
            address(this),
            bytes32(0),
            100000
        );

        // Check that the address has required flags
        uint160 flags = uint160(hookAddress) & Hooks.ALL_HOOK_MASK;
        uint160 requiredFlags = Hooks.BEFORE_SWAP_FLAG | Hooks.AFTER_SWAP_FLAG | Hooks.BEFORE_SWAP_RETURNS_DELTA_FLAG;

        assertEq(flags & requiredFlags, requiredFlags, "Should have required hook flags");
        assertTrue(salt != bytes32(0) || hookAddress != address(0), "Should find valid salt");
    }

    function test_deployHook() public {
        // First find a valid salt
        (bytes32 salt, address expectedAddress) = deployer.findValidSalt(
            poolManager,
            oracle,
            address(this),
            bytes32(0),
            100000
        );

        // Deploy the hook
        address hook = deployer.deployHook(salt, poolManager, oracle, address(this));

        assertEq(hook, expectedAddress, "Deployed address should match computed");
        assertTrue(hook != address(0), "Hook should be deployed");
    }

    function test_findSaltAndDeploy() public {
        (address hook, bytes32 salt) = deployer.findSaltAndDeploy(
            poolManager,
            oracle,
            address(this),
            100000
        );

        assertTrue(hook != address(0), "Hook should be deployed");
        assertTrue(salt != bytes32(0) || hook != address(0), "Should have valid salt");

        // Verify hook has correct flags
        uint160 flags = uint160(hook) & Hooks.ALL_HOOK_MASK;
        uint160 requiredFlags = Hooks.BEFORE_SWAP_FLAG | Hooks.AFTER_SWAP_FLAG | Hooks.BEFORE_SWAP_RETURNS_DELTA_FLAG;
        assertEq(flags & requiredFlags, requiredFlags, "Hook should have required flags");
    }
}

/**
 * @title PriceOracleHookTest
 * @notice Tests for the PriceOracleHook contract
 */
contract PriceOracleHookTest is Test {
    using PoolIdLibrary for PoolKey;

    PoolManager poolManager;
    PriceOracleHook hook;
    MockPriceOracle oracle;
    HookDeployer deployer;

    MockERC20 token0;
    MockERC20 token1;

    address owner = address(this);

    function setUp() public {
        // Deploy pool manager
        poolManager = new PoolManager(address(this));

        // Deploy oracle and set prices
        oracle = new MockPriceOracle();

        // Deploy tokens
        token0 = new MockERC20("Token0", "TK0", 18);
        token1 = new MockERC20("Token1", "TK1", 18);

        // Ensure token0 < token1 for V4 ordering
        if (address(token0) > address(token1)) {
            (token0, token1) = (token1, token0);
        }

        // Set prices
        oracle.setPrice(address(token0), 1e18);  // $1
        oracle.setPrice(address(token1), 2e18);  // $2

        // Deploy hook via deployer
        deployer = new HookDeployer();
        (address hookAddr, ) = deployer.findSaltAndDeploy(
            poolManager,
            oracle,
            owner,
            100000
        );
        hook = PriceOracleHook(hookAddr);
    }

    function test_constructor() public view {
        assertEq(address(hook.poolManager()), address(poolManager), "Pool manager should be set");
        assertEq(address(hook.priceOracle()), address(oracle), "Oracle should be set");
        assertEq(hook.owner(), owner, "Owner should be test contract");
    }

    function test_configurePool() public {
        PoolKey memory key = _createPoolKey();
        PoolId poolId = key.toId();

        // Owner is already this test contract from deployment
        // Configure pool
        hook.configurePool(key, 100e18, 200e18);

        // Verify configuration
        PriceOracleHook.PoolConfig memory config = hook.getPoolConfig(poolId);
        assertTrue(config.initialized, "Pool should be initialized");
        assertEq(config.targetBalance0, 100e18, "Target balance 0 should be set");
        assertEq(config.targetBalance1, 200e18, "Target balance 1 should be set");
    }

    function test_configurePool_onlyOwner() public {
        PoolKey memory key = _createPoolKey();

        vm.prank(address(0x1234));
        vm.expectRevert(PriceOracleHook.OnlyOwner.selector);
        hook.configurePool(key, 100e18, 200e18);
    }

    function test_updateOracle() public {
        MockPriceOracle newOracle = new MockPriceOracle();

        // Owner is already this test contract
        hook.updateOracle(address(newOracle));

        assertEq(address(hook.priceOracle()), address(newOracle), "Oracle should be updated");
    }

    function test_updateOracle_invalidAddress() public {
        // Owner is already this test contract
        vm.expectRevert(PriceOracleHook.InvalidOracle.selector);
        hook.updateOracle(address(0));
    }

    function test_hookHasCorrectPermissions() public view {
        // Verify the hook address has the correct permission bits
        uint160 hookAddress = uint160(address(hook));
        uint160 flagMask = Hooks.ALL_HOOK_MASK;
        uint160 flags = hookAddress & flagMask;

        // Should have BEFORE_SWAP, AFTER_SWAP, and BEFORE_SWAP_RETURNS_DELTA
        assertTrue(flags & Hooks.BEFORE_SWAP_FLAG != 0, "Should have BEFORE_SWAP_FLAG");
        assertTrue(flags & Hooks.AFTER_SWAP_FLAG != 0, "Should have AFTER_SWAP_FLAG");
        assertTrue(flags & Hooks.BEFORE_SWAP_RETURNS_DELTA_FLAG != 0, "Should have BEFORE_SWAP_RETURNS_DELTA_FLAG");
    }

    function _createPoolKey() internal view returns (PoolKey memory) {
        return PoolKey({
            currency0: Currency.wrap(address(token0)),
            currency1: Currency.wrap(address(token1)),
            fee: 3000, // 0.3%
            tickSpacing: 60,
            hooks: IHooks(address(hook))
        });
    }
}

/**
 * @title AgencyV4AdapterTest
 * @notice Tests for the AgencyV4Adapter contract
 */
contract AgencyV4AdapterTest is Test {
    using PoolIdLibrary for PoolKey;

    PoolManager poolManager;
    PriceOracleHook hook;
    AgencyV4Adapter adapter;
    MockPriceOracle oracle;
    HookDeployer deployer;

    MockERC20 token0;
    MockERC20 token1;

    function setUp() public {
        // Deploy pool manager
        poolManager = new PoolManager(address(this));

        // Deploy oracle
        oracle = new MockPriceOracle();
        oracle.setPrice(address(0), 1e18);

        // Deploy tokens
        token0 = new MockERC20("Token0", "TK0", 18);
        token1 = new MockERC20("Token1", "TK1", 18);

        if (address(token0) > address(token1)) {
            (token0, token1) = (token1, token0);
        }

        oracle.setPrice(address(token0), 1e18);
        oracle.setPrice(address(token1), 2e18);

        // Deploy hook via deployer
        deployer = new HookDeployer();
        (address hookAddr, ) = deployer.findSaltAndDeploy(
            poolManager,
            oracle,
            address(this),
            100000
        );
        hook = PriceOracleHook(hookAddr);

        // Deploy adapter
        adapter = new AgencyV4Adapter(poolManager, hook);
    }

    function test_constructor() public view {
        assertEq(address(adapter.poolManager()), address(poolManager), "Pool manager should be set");
        assertEq(address(adapter.hook()), address(hook), "Hook should be set");
        assertEq(adapter.owner(), address(this), "Owner should be test contract");
    }

    function test_transferOwnership() public {
        address newOwner = address(0x1234);
        adapter.transferOwnership(newOwner);
        assertEq(adapter.owner(), newOwner, "Owner should be updated");
    }

    function test_transferOwnership_onlyOwner() public {
        vm.prank(address(0x5678));
        vm.expectRevert(AgencyV4Adapter.OnlyOwner.selector);
        adapter.transferOwnership(address(0x1234));
    }
}

/**
 * @title UAMMMathV4Test
 * @notice Additional UAMM math tests for V4 integration
 */
contract UAMMMathV4Test is Test {
    uint256 constant PRECISION = 1e18;

    function test_calculateOutput_exactInput() public pure {
        // Simulate exact input swap
        uint256 amountIn = 100e18;
        uint256 exchangeRate = PRECISION; // 1:1
        uint256 poolBalance = 1000e18;
        uint256 targetBalance = 500e18;

        uint256 output = UAMMMath.calculateOutput(amountIn, exchangeRate, poolBalance, targetBalance);

        // When above target, should get fair price
        assertEq(output, amountIn, "Should get fair output when above target");
    }

    function test_calculateOutput_belowTarget() public pure {
        uint256 amountIn = 100e18;
        uint256 exchangeRate = PRECISION;
        uint256 poolBalance = 200e18;
        uint256 targetBalance = 500e18;

        uint256 output = UAMMMath.calculateOutput(amountIn, exchangeRate, poolBalance, targetBalance);

        // Should get less than fair due to slippage
        assertLt(output, amountIn, "Should get less output when below target");
        assertGt(output, 0, "Should get some output");
    }

    function test_calculateOutput_crossesTarget() public pure {
        // Test when trade crosses from above to below target
        uint256 amountIn = 200e18;
        uint256 exchangeRate = PRECISION;
        uint256 poolBalance = 600e18;
        uint256 targetBalance = 500e18;

        uint256 output = UAMMMath.calculateOutput(amountIn, exchangeRate, poolBalance, targetBalance);

        // Part at fair price, part with slippage
        assertLt(output, amountIn, "Should get less than fair when crossing target");
        assertGt(output, amountIn / 2, "Should get more than half (partial fair price)");
    }

    function test_outputBoundedness_largeInput() public pure {
        // Even with huge input, output should never exceed pool balance
        uint256 amountIn = 1e30;
        uint256 exchangeRate = PRECISION;
        uint256 poolBalance = 1000e18;
        uint256 targetBalance = 500e18;

        uint256 output = UAMMMath.calculateOutput(amountIn, exchangeRate, poolBalance, targetBalance);

        assertLt(output, poolBalance, "Output must be bounded by pool balance");
    }

    function testFuzz_outputAlwaysBounded(
        uint256 amountIn,
        uint256 exchangeRate,
        uint256 poolBalance,
        uint256 targetBalance
    ) public pure {
        // Bound to reasonable values
        amountIn = bound(amountIn, 1, 1e30);
        exchangeRate = bound(exchangeRate, 1e15, 1e21); // 0.001 to 1000
        poolBalance = bound(poolBalance, 1, 1e30);
        targetBalance = bound(targetBalance, 0, 1e30);

        uint256 output = UAMMMath.calculateOutput(amountIn, exchangeRate, poolBalance, targetBalance);

        // Core invariant: output < poolBalance
        assertLt(output, poolBalance, "Output boundedness violated");
    }
}

/**
 * @title V4IntegrationTest
 * @notice Integration tests for the complete V4 system
 */
contract V4IntegrationTest is Test {
    using PoolIdLibrary for PoolKey;

    PoolManager poolManager;
    HookDeployer hookDeployer;
    V4PoolFactory factory;
    AgencyV4Adapter adapter;
    MockPriceOracle oracle;

    MockERC20 token0;
    MockERC20 token1;

    function setUp() public {
        // Deploy core contracts
        poolManager = new PoolManager(address(this));
        oracle = new MockPriceOracle();
        hookDeployer = new HookDeployer();

        // Deploy factory
        factory = new V4PoolFactory(poolManager, hookDeployer, oracle);

        // Deploy tokens
        token0 = new MockERC20("Token0", "TK0", 18);
        token1 = new MockERC20("Token1", "TK1", 18);

        // Ensure correct ordering
        if (address(token0) > address(token1)) {
            (token0, token1) = (token1, token0);
        }

        // Set prices
        oracle.setPrice(address(token0), 1e18);
        oracle.setPrice(address(token1), 2e18);
    }

    function test_factoryDeployment() public view {
        assertEq(address(factory.poolManager()), address(poolManager), "Pool manager should be set");
        assertEq(address(factory.hookDeployer()), address(hookDeployer), "Hook deployer should be set");
        assertEq(address(factory.priceOracle()), address(oracle), "Oracle should be set");
    }

    function test_createPool() public {
        Currency currency0 = Currency.wrap(address(token0));
        Currency currency1 = Currency.wrap(address(token1));

        // Initial sqrt price (1:1 = sqrt(1) * 2^96)
        uint160 sqrtPriceX96 = 79228162514264337593543950336; // ~1:1

        (PoolId poolId, address hook) = factory.createPool(
            currency0,
            currency1,
            3000, // 0.3% fee
            60,   // tick spacing
            sqrtPriceX96,
            100e18, // target balance 0
            200e18  // target balance 1
        );

        // Verify deployment
        assertTrue(hook != address(0), "Hook should be deployed");
        assertTrue(PoolId.unwrap(poolId) != bytes32(0), "Pool ID should be valid");

        // Verify hook configuration
        V4PoolFactory.PoolDeployment memory deployment = factory.getDeployment(poolId);
        assertEq(deployment.hook, hook, "Hook address should match");
        assertEq(deployment.targetBalance0, 100e18, "Target balance 0 should match");
        assertEq(deployment.targetBalance1, 200e18, "Target balance 1 should match");
    }

    function test_createPoolWithDefaults() public {
        Currency currency0 = Currency.wrap(address(token0));
        Currency currency1 = Currency.wrap(address(token1));
        uint160 sqrtPriceX96 = 79228162514264337593543950336;

        (PoolId poolId, address hook) = factory.createPoolWithDefaults(
            currency0,
            currency1,
            sqrtPriceX96,
            100e18,
            200e18
        );

        assertTrue(hook != address(0), "Hook should be deployed");
        assertTrue(PoolId.unwrap(poolId) != bytes32(0), "Pool ID should be valid");

        // Verify default fee and tick spacing
        V4PoolFactory.PoolDeployment memory deployment = factory.getDeployment(poolId);
        assertEq(deployment.key.fee, 3000, "Default fee should be 0.3%");
        assertEq(deployment.key.tickSpacing, 60, "Default tick spacing should be 60");
    }

    function test_poolCount() public {
        Currency currency0 = Currency.wrap(address(token0));
        Currency currency1 = Currency.wrap(address(token1));
        uint160 sqrtPriceX96 = 79228162514264337593543950336;

        assertEq(factory.getPoolCount(), 0, "Initial pool count should be 0");

        factory.createPoolWithDefaults(
            currency0,
            currency1,
            sqrtPriceX96,
            100e18,
            200e18
        );

        assertEq(factory.getPoolCount(), 1, "Pool count should be 1 after creation");
    }

    function test_invalidCurrencyOrder() public {
        // Try to create pool with currencies in wrong order
        Currency currency0 = Currency.wrap(address(token1)); // Higher address
        Currency currency1 = Currency.wrap(address(token0)); // Lower address
        uint160 sqrtPriceX96 = 79228162514264337593543950336;

        vm.expectRevert(V4PoolFactory.InvalidCurrencies.selector);
        factory.createPool(
            currency0,
            currency1,
            3000,
            60,
            sqrtPriceX96,
            100e18,
            200e18
        );
    }
}
