// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/token/ERC721/IERC721.sol";

/**
 * @title IERC7527App
 * @notice Interface for the ERC-7527 App contract (NFT Position Manager)
 * @dev The App is an ERC-721 token contract that issues and destroys NFTs
 *      to represent a user's position. It is mutually bounded to the Agency contract.
 */
interface IERC7527App is IERC721 {
    /**
     * @notice Emitted when a new position is minted
     * @param to Address receiving the NFT
     * @param tokenId The minted token ID
     * @param amount The amount of base currency represented
     */
    event PositionMinted(
        address indexed to,
        uint256 indexed tokenId,
        uint256 amount
    );

    /**
     * @notice Emitted when a position is burned
     * @param tokenId The burned token ID
     * @param amount The amount of base currency that was represented
     */
    event PositionBurned(
        uint256 indexed tokenId,
        uint256 amount
    );

    /**
     * @notice Mint a new position NFT (only callable by Agency)
     * @param to Address to receive the NFT
     * @param data Additional parameters (can include tokenId specification)
     * @return tokenId The minted token ID
     */
    function mint(address to, bytes calldata data) external returns (uint256 tokenId);

    /**
     * @notice Burn a position NFT (only callable by Agency)
     * @param tokenId The token ID to burn
     * @param data Additional parameters
     */
    function burn(uint256 tokenId, bytes calldata data) external;

    /**
     * @notice Get the bounded Agency contract address
     * @return The Agency contract address
     */
    function getAgency() external view returns (address);

    /**
     * @notice Get position data for a token
     * @param tokenId The token ID to query
     * @return amount The base currency amount this position represents
     * @return mintPrice The price at which this position was minted
     * @return mintTimestamp When this position was created
     */
    function getPosition(uint256 tokenId) external view returns (
        uint256 amount,
        uint256 mintPrice,
        uint256 mintTimestamp
    );

}
