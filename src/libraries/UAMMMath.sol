// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/**
 * @title UAMMMath
 * @notice Mathematical library implementing the UBET AMM (UAMM) slippage formulas
 * @dev Implements piece-wise slippage functions that:
 *      - Use external oracle prices as the baseline fair swap rate
 *      - Apply slippage only when pool balance falls below target balance
 *      - Guarantee output-boundedness (pool can never be depleted)
 *      - Eliminate arbitrage opportunities
 *
 * Key Formulas:
 * 1. Fair Swap Rate: ρ = f_τIn / f_τOut (oracle prices)
 * 2. Output: dτOut = ρ * USX(dτIn, Γ) * dτIn
 * 3. USX Piece-wise Slippage Function based on pool state relative to TB
 */
library UAMMMath {
    /// @dev Precision for fixed-point math (18 decimals)
    uint256 internal constant PRECISION = 1e18;

    /// @dev Maximum slippage rate (99.9% - ensures some output)
    uint256 internal constant MAX_SLIPPAGE = 999 * PRECISION / 1000;

    /// @dev Minimum output to prevent dust amounts
    uint256 internal constant MIN_OUTPUT = 1;

    /**
     * @notice Calculate the output amount using UAMM slippage formula
     * @param amountIn The input token amount
     * @param exchangeRate The fair exchange rate ρ = f_τIn / f_τOut (with PRECISION)
     * @param poolBalance Current pool balance of output token (R_τOut)
     * @param targetBalance Target balance (TB)
     * @return amountOut The calculated output amount after slippage
     *
     * @dev The USX piece-wise slippage function:
     *      Case 1: If TB < R_τOut (pool above target)
     *              USX = 1 (no slippage, fair price)
     *      Case 2: If R_τOut < TB <= R_τOut + ρ*dτIn (trade crosses target)
     *              USX = ξ (transitionary formula)
     *      Case 3: If TB >= R_τOut (pool below target for entire trade)
     *              USX = R_τOut / (X_τOut + ρ*dτIn)
     */
    function calculateOutput(
        uint256 amountIn,
        uint256 exchangeRate,
        uint256 poolBalance,
        uint256 targetBalance
    ) internal pure returns (uint256 amountOut) {
        if (amountIn == 0) return 0;
        if (poolBalance == 0) return 0;

        // Calculate the fair output without slippage: ρ * dτIn
        uint256 fairOutput = (exchangeRate * amountIn) / PRECISION;

        // Case 1: Pool is above target balance - no slippage
        if (targetBalance < poolBalance) {
            // Check if trade would bring pool below target
            if (fairOutput <= poolBalance - targetBalance) {
                // Entire trade at fair price
                amountOut = fairOutput;
            } else {
                // Trade crosses the target boundary - apply transitionary formula
                uint256 aboveTargetPortion = poolBalance - targetBalance;
                uint256 belowTargetInput = amountIn - (aboveTargetPortion * PRECISION / exchangeRate);

                // Above target portion gets fair price
                uint256 outputAbove = aboveTargetPortion;

                // Below target portion gets slipped price
                uint256 outputBelow = _calculateSlippedOutput(
                    belowTargetInput,
                    exchangeRate,
                    targetBalance, // Pool is now at target
                    targetBalance
                );

                amountOut = outputAbove + outputBelow;
            }
        }
        // Case 3: Pool is at or below target - apply full slippage
        else {
            amountOut = _calculateSlippedOutput(amountIn, exchangeRate, poolBalance, targetBalance);
        }

        // Ensure output boundedness: 0 <= dτOut < R_τOut
        if (amountOut >= poolBalance) {
            amountOut = poolBalance - MIN_OUTPUT;
        }
    }

    /**
     * @notice Calculate slipped output when pool is below target
     * @dev Uses the formula: dτOut = R_τOut * (ρ * dτIn) / (X_τOut + ρ * dτIn)
     *      where X_τOut is the virtual constant product term
     *      X_τOut = R_τOut * k, where k ensures smooth curve behavior
     */
    function _calculateSlippedOutput(
        uint256 amountIn,
        uint256 exchangeRate,
        uint256 poolBalance,
        uint256 targetBalance
    ) internal pure returns (uint256) {
        if (amountIn == 0 || poolBalance == 0) return 0;

        // Calculate virtual constant X_τOut based on how far below target we are
        // When pool is at target: X_τOut = targetBalance (standard AMM behavior)
        // As pool depletes: X_τOut increases (more slippage)
        uint256 depletionRatio = targetBalance > 0
            ? (targetBalance * PRECISION) / (poolBalance > 0 ? poolBalance : 1)
            : PRECISION;

        // X_τOut = poolBalance * depletionRatio (increases as pool depletes)
        uint256 virtualConstant = (poolBalance * depletionRatio) / PRECISION;
        if (virtualConstant == 0) virtualConstant = poolBalance;

        // Fair value of input in output terms
        uint256 fairInputValue = (exchangeRate * amountIn) / PRECISION;

        // Apply constant product style formula: out = R * fairIn / (X + fairIn)
        // This ensures output is always < poolBalance
        uint256 numerator = poolBalance * fairInputValue;
        uint256 denominator = virtualConstant + fairInputValue;

        if (denominator == 0) return 0;

        return numerator / denominator;
    }

    /**
     * @notice Calculate required input for a desired output amount
     * @param amountOut The desired output amount
     * @param exchangeRate The fair exchange rate ρ (with PRECISION)
     * @param poolBalance Current pool balance
     * @param targetBalance Target balance (TB)
     * @return amountIn The required input amount
     */
    function calculateInput(
        uint256 amountOut,
        uint256 exchangeRate,
        uint256 poolBalance,
        uint256 targetBalance
    ) internal pure returns (uint256 amountIn) {
        if (amountOut == 0) return 0;
        if (amountOut >= poolBalance) revert("Output exceeds pool");

        // Case 1: Pool above target
        if (targetBalance < poolBalance) {
            uint256 aboveTargetSpace = poolBalance - targetBalance;

            if (amountOut <= aboveTargetSpace) {
                // Entire trade at fair price
                amountIn = (amountOut * PRECISION) / exchangeRate;
            } else {
                // Crosses target - need to split calculation
                uint256 inputForAbove = (aboveTargetSpace * PRECISION) / exchangeRate;
                uint256 outputNeededBelow = amountOut - aboveTargetSpace;
                uint256 inputForBelow = _calculateSlippedInput(
                    outputNeededBelow,
                    exchangeRate,
                    targetBalance,
                    targetBalance
                );
                amountIn = inputForAbove + inputForBelow;
            }
        }
        // Pool at or below target
        else {
            amountIn = _calculateSlippedInput(amountOut, exchangeRate, poolBalance, targetBalance);
        }
    }

    /**
     * @notice Calculate input for slipped output (inverse of slippage formula)
     * @dev Derived from: out = R * fairIn / (X + fairIn)
     *      Solving for fairIn: fairIn = out * X / (R - out)
     *      Then: amountIn = fairIn / exchangeRate
     */
    function _calculateSlippedInput(
        uint256 amountOut,
        uint256 exchangeRate,
        uint256 poolBalance,
        uint256 targetBalance
    ) internal pure returns (uint256) {
        if (amountOut == 0) return 0;
        if (amountOut >= poolBalance) revert("Output exceeds pool");

        uint256 depletionRatio = targetBalance > 0
            ? (targetBalance * PRECISION) / (poolBalance > 0 ? poolBalance : 1)
            : PRECISION;

        uint256 virtualConstant = (poolBalance * depletionRatio) / PRECISION;
        if (virtualConstant == 0) virtualConstant = poolBalance;

        // fairIn = out * X / (R - out)
        uint256 numerator = amountOut * virtualConstant;
        uint256 denominator = poolBalance - amountOut;

        if (denominator == 0) revert("Division by zero");

        uint256 fairInputValue = numerator / denominator;

        // amountIn = fairInputValue / exchangeRate
        return (fairInputValue * PRECISION) / exchangeRate;
    }

    /**
     * @notice Calculate the effective slippage rate for a trade
     * @param amountIn The input amount
     * @param amountOut The output amount
     * @param exchangeRate The fair exchange rate
     * @return slippage The slippage as a percentage (PRECISION = 100%)
     */
    function calculateSlippage(
        uint256 amountIn,
        uint256 amountOut,
        uint256 exchangeRate
    ) internal pure returns (uint256 slippage) {
        uint256 fairOutput = (exchangeRate * amountIn) / PRECISION;
        if (fairOutput == 0) return 0;

        if (amountOut >= fairOutput) {
            slippage = 0; // No negative slippage
        } else {
            slippage = ((fairOutput - amountOut) * PRECISION) / fairOutput;
        }
    }

    /**
     * @notice Check if a trade maintains output boundedness
     * @param amountOut Proposed output amount
     * @param poolBalance Current pool balance
     * @return True if the trade is valid (output < pool balance)
     */
    function isOutputBounded(
        uint256 amountOut,
        uint256 poolBalance
    ) internal pure returns (bool) {
        return amountOut < poolBalance;
    }

    /**
     * @notice Calculate the price impact of a trade
     * @param amountIn Input amount
     * @param amountOut Output amount
     * @param poolBalance Pool balance before trade
     * @return impact Price impact as percentage (PRECISION = 100%)
     */
    function calculatePriceImpact(
        uint256 amountIn,
        uint256 amountOut,
        uint256 poolBalance
    ) internal pure returns (uint256 impact) {
        if (poolBalance == 0) return PRECISION;

        // Impact based on pool depletion
        impact = (amountOut * PRECISION) / poolBalance;
    }

    /**
     * @notice Apply protocol fee to an amount
     * @param amount The base amount
     * @param feeBps Fee in basis points (100 = 1%)
     * @return netAmount Amount after fee
     * @return fee The fee amount
     */
    function applyFee(
        uint256 amount,
        uint256 feeBps
    ) internal pure returns (uint256 netAmount, uint256 fee) {
        fee = (amount * feeBps) / 10000;
        netAmount = amount - fee;
    }
}
