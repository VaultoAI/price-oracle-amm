# Price Oracle AMM (UAMM)

A novel Automated Market Maker implementing the ERC-7527 Token Bound Function Oracle AMM standard. This AMM uses external price oracles to eliminate arbitrage opportunities and protect liquidity providers from impermanent loss and sandwich attacks.

## Overview

Traditional AMMs like Uniswap use constant-product curves (x*y=k) which create arbitrage opportunities and expose LPs to impermanent loss. The Price Oracle AMM solves these issues by:

- **Using external oracle prices** as the fair market rate baseline
- **Applying piece-wise slippage functions** only when withdrawing from the pool
- **Guaranteeing output-boundedness** - the pool mathematically cannot be depleted
- **Self-providing liquidity** - no external LPs needed, funds locked in the Agency contract

## Architecture

```
┌─────────────────────────────────────────────────────────────────┐
│                         Factory                                  │
│                   (Deploys Pool Pairs)                          │
└─────────────────────┬───────────────────────────────────────────┘
                      │ creates
          ┌───────────┴───────────┐
          ▼                       ▼
┌─────────────────┐     ┌─────────────────┐
│     Agency      │◄───►│      App        │
│  (Vault/Pool)   │     │  (ERC-721 NFT)  │
│                 │     │                 │
│ - Holds funds   │     │ - Position NFTs │
│ - Oracle pricing│     │ - On-chain SVG  │
│ - Wrap/Unwrap   │     │ - Mint/Burn     │
└────────┬────────┘     └─────────────────┘
         │
         ▼
┌─────────────────┐
│  Price Oracle   │
│                 │
│ - Chainlink     │
│ - Uniswap TWAP  │
└─────────────────┘
```

### Core Contracts

| Contract | Description |
|----------|-------------|
| `Agency.sol` | The vault/pool that holds funds and provides oracle-based pricing for wrap/unwrap operations |
| `App.sol` | ERC-721 contract that mints position NFTs with on-chain SVG metadata |
| `Factory.sol` | Deploys bounded Agency/App pairs |
| `ChainlinkOracle.sol` | Price oracle adapter for Chainlink feeds |
| `UniswapV3Oracle.sol` | Price oracle using Uniswap V3 TWAP |
| `UniswapRouter.sol` | Uniswap-compatible router for DEX aggregator integration |
| `UAMMMath.sol` | Library implementing the UAMM piece-wise slippage formulas |

## UAMM Slippage Model

The UAMM uses a piece-wise slippage function that only applies when withdrawing funds:

```
USX(dτIn, Γ) =
  ├─ 1                                    if TB < R_τOut (pool above target)
  ├─ ξ (transitionary formula)            if R_τOut < TB ≤ R_τOut + ρ·dτIn
  └─ R_τOut / (X_τOut + ρ·dτIn)          if TB ≥ R_τOut (pool below target)
```

Where:
- `TB` = Target Balance (total invested)
- `R_τOut` = Current pool balance
- `ρ` = Fair exchange rate from oracle
- `X_τOut` = Virtual constant for smooth curve behavior

This ensures:
- **No slippage on deposits** (wrap operations)
- **Progressive slippage on withdrawals** when pool falls below target
- **Mathematical guarantee** that output < pool balance (cannot deplete)

## Installation

```bash
# Clone the repository
git clone https://github.com/vaulto/price-oracle-amm.git
cd price-oracle-amm

# Install dependencies
forge install

# Build
forge build

# Run tests
forge test
```

## Usage

### Creating a Pool

```solidity
import {Factory, IERC7527Factory} from "./core/Factory.sol";

// Deploy factory
Factory factory = new Factory(feeRecipient, 30, owner); // 0.3% fee

// Create a pool
IERC7527Factory.PoolParams memory params = IERC7527Factory.PoolParams({
    baseCurrency: address(0),           // ETH
    priceOracle: address(chainlinkOracle),
    targetBalance: 100 ether,
    protocolFee: 30,                    // 0.3%
    name: "UAMM ETH Position",
    symbol: "uETH"
});

(address agency, address app) = factory.createPool(params);
```

### Wrapping (Depositing)

```solidity
import {Agency} from "./core/Agency.sol";

Agency agency = Agency(payable(agencyAddress));

// Get quote
uint256 positionAmount = 10 ether;
bytes memory data = abi.encode(positionAmount);
(uint256 premium, uint256 fee) = agency.getWrapOracle(data);

// Wrap ETH into a position NFT
bytes memory wrapData = abi.encode(positionAmount, "");
uint256 tokenId = agency.wrap{value: premium}(recipient, wrapData);
```

### Unwrapping (Withdrawing)

```solidity
// Get quote for unwrap
bytes memory unwrapData = abi.encode(tokenId);
(uint256 premium, uint256 fee) = agency.getUnwrapOracle(unwrapData);

// Unwrap position NFT back to ETH
agency.unwrap(recipient, tokenId, "");
```

## Deployment

### Testnet (Sepolia)

```bash
export PRIVATE_KEY=your_private_key
export SEPOLIA_RPC=your_rpc_url

forge script script/Deploy.s.sol:DeployTestnet \
    --rpc-url $SEPOLIA_RPC \
    --broadcast \
    --verify
```

### Mainnet

```bash
export PRIVATE_KEY=your_private_key
export MAINNET_RPC=your_rpc_url

forge script script/Deploy.s.sol:Deploy \
    --rpc-url $MAINNET_RPC \
    --broadcast \
    --verify
```

## Testing

```bash
# Run all tests
forge test

# Run with verbosity
forge test -vvv

# Run specific test
forge test --match-test test_wrap

# Run with gas report
forge test --gas-report

# Run fuzz tests with more runs
forge test --fuzz-runs 1000
```

### Test Coverage

| Test Suite | Tests | Status |
|------------|-------|--------|
| UAMMMathTest | 6 | Pass |
| ChainlinkOracleTest | 4 | Pass |
| FactoryTest | 4 | Pass |
| AgencyTest | 4 | Pass |
| AppTest | 6 | Pass |
| IntegrationTest | 3 | Pass |
| **Total** | **27** | **All Passing** |

## Uniswap Interoperability

The `UniswapRouter` contract implements standard Uniswap interfaces for seamless integration with DEX aggregators:

```solidity
interface IUniswapInterop {
    function swapExactTokensForTokens(...) external returns (uint256[] memory);
    function swapTokensForExactTokens(...) external returns (uint256[] memory);
    function swapExactETHForTokens(...) external payable returns (uint256[] memory);
    function swapExactTokensForETH(...) external returns (uint256[] memory);
    function getAmountsOut(...) external view returns (uint256[] memory);
    function getAmountsIn(...) external view returns (uint256[] memory);
}
```

## Security Considerations

- **Reentrancy Protection**: All state-changing functions use `ReentrancyGuard`
- **Oracle Staleness**: Prices are validated against maximum age (1 hour default)
- **Output Boundedness**: Mathematical guarantee prevents pool depletion
- **Access Control**: Mint/burn restricted to bounded Agency contract
- **Fee Limits**: Protocol fees capped at 10%

## Standards

- [ERC-7527](https://eips.ethereum.org/EIPS/eip-7527) - Token Bound Function Oracle AMM
- [ERC-721](https://eips.ethereum.org/EIPS/eip-721) - Non-Fungible Token Standard
- [ERC-20](https://eips.ethereum.org/EIPS/eip-20) - Fungible Token Standard

## License

MIT

## Contributing

Contributions are welcome! Please open an issue or submit a pull request.

## Acknowledgments

- UBET AMM mathematical model
- ERC-7527 specification authors
- OpenZeppelin for secure contract primitives
- Chainlink for reliable price feeds
