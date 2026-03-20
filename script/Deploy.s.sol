// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Script.sol";
import "../src/core/Factory.sol";
import "../src/core/ChainlinkOracle.sol";
import "../src/core/UniswapV3Oracle.sol";
import "../src/core/UniswapRouter.sol";

/**
 * @title Deploy
 * @notice Deployment script for the Price Oracle AMM system
 */
contract Deploy is Script {
    // Mainnet addresses
    address constant WETH_MAINNET = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
    address constant USDC_MAINNET = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;

    // Chainlink price feeds (Mainnet)
    address constant ETH_USD_FEED = 0x5f4eC3Df9cbd43714FE2740f5E3616155c5b8419;
    address constant USDC_USD_FEED = 0x8fFfFfd4AfB6115b954Bd326cbe7B4BA576818f6;

    function run() external {
        uint256 deployerPrivateKey = vm.envUint("PRIVATE_KEY");
        address deployer = vm.addr(deployerPrivateKey);

        console.log("Deploying Price Oracle AMM...");
        console.log("Deployer:", deployer);

        vm.startBroadcast(deployerPrivateKey);

        // 1. Deploy Chainlink Oracle
        ChainlinkOracle chainlinkOracle = new ChainlinkOracle(
            address(0), // ETH as base
            1 hours,    // Max price age
            deployer
        );
        console.log("ChainlinkOracle deployed at:", address(chainlinkOracle));

        // Set up price feeds
        chainlinkOracle.setAggregator(WETH_MAINNET, ETH_USD_FEED);
        chainlinkOracle.setAggregator(USDC_MAINNET, USDC_USD_FEED);

        // 2. Deploy Factory
        Factory factory = new Factory(
            deployer,   // Fee recipient
            30,         // 0.3% default fee
            deployer    // Owner
        );
        console.log("Factory deployed at:", address(factory));

        // 3. Deploy Uniswap Router
        UniswapRouter router = new UniswapRouter(
            address(factory),
            WETH_MAINNET
        );
        console.log("UniswapRouter deployed at:", address(router));

        // 4. Create first pool (ETH-based)
        IERC7527Factory.PoolParams memory params = IERC7527Factory.PoolParams({
            baseCurrency: address(0),           // ETH
            priceOracle: address(chainlinkOracle),
            targetBalance: 100 ether,           // Initial target
            protocolFee: 30,                    // 0.3%
            name: "UAMM ETH Position",
            symbol: "uETH"
        });

        (address agency, address app) = factory.createPool(params);
        console.log("ETH Pool created:");
        console.log("  Agency:", agency);
        console.log("  App:", app);

        vm.stopBroadcast();

        console.log("\nDeployment complete!");
        console.log("\nContract Addresses:");
        console.log("==================");
        console.log("ChainlinkOracle:", address(chainlinkOracle));
        console.log("Factory:", address(factory));
        console.log("UniswapRouter:", address(router));
        console.log("ETH Agency:", agency);
        console.log("ETH App:", app);
    }
}

/**
 * @title DeployTestnet
 * @notice Deployment script for testnet (Sepolia)
 */
contract DeployTestnet is Script {
    // Sepolia addresses
    address constant WETH_SEPOLIA = 0xfFf9976782d46CC05630D1f6eBAb18b2324d6B14;

    // Chainlink price feeds (Sepolia)
    address constant ETH_USD_FEED_SEPOLIA = 0x694AA1769357215DE4FAC081bf1f309aDC325306;

    function run() external {
        uint256 deployerPrivateKey = vm.envUint("PRIVATE_KEY");
        address deployer = vm.addr(deployerPrivateKey);

        console.log("Deploying Price Oracle AMM to Sepolia...");
        console.log("Deployer:", deployer);

        vm.startBroadcast(deployerPrivateKey);

        // 1. Deploy Chainlink Oracle
        ChainlinkOracle chainlinkOracle = new ChainlinkOracle(
            address(0), // ETH as base
            1 hours,    // Max price age
            deployer
        );
        console.log("ChainlinkOracle deployed at:", address(chainlinkOracle));

        // Set up price feeds
        chainlinkOracle.setAggregator(WETH_SEPOLIA, ETH_USD_FEED_SEPOLIA);

        // 2. Deploy Factory
        Factory factory = new Factory(
            deployer,   // Fee recipient
            30,         // 0.3% default fee
            deployer    // Owner
        );
        console.log("Factory deployed at:", address(factory));

        // 3. Deploy Uniswap Router
        UniswapRouter router = new UniswapRouter(
            address(factory),
            WETH_SEPOLIA
        );
        console.log("UniswapRouter deployed at:", address(router));

        // 4. Create test pool
        IERC7527Factory.PoolParams memory params = IERC7527Factory.PoolParams({
            baseCurrency: address(0),           // ETH
            priceOracle: address(chainlinkOracle),
            targetBalance: 10 ether,            // Small initial target for testing
            protocolFee: 30,                    // 0.3%
            name: "UAMM ETH Position (Test)",
            symbol: "tuETH"
        });

        (address agency, address app) = factory.createPool(params);
        console.log("Test Pool created:");
        console.log("  Agency:", agency);
        console.log("  App:", app);

        vm.stopBroadcast();
    }
}
