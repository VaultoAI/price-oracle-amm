// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "../interfaces/IERC7527App.sol";
import "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import "@openzeppelin/contracts/token/ERC721/extensions/ERC721Enumerable.sol";
import "@openzeppelin/contracts/utils/Strings.sol";
import "@openzeppelin/contracts/utils/Base64.sol";

/**
 * @title App
 * @notice ERC-7527 App contract for managing NFT positions
 * @dev The App is an ERC-721 token contract that:
 *      - Issues and destroys NFTs representing liquidity positions
 *      - Is mutually bounded to an Agency contract
 *      - Only allows minting/burning through the bounded Agency
 */
contract App is IERC7527App, ERC721Enumerable {
    using Strings for uint256;

    /// @notice The bounded Agency contract
    address public agency;

    /// @notice Position data for each token
    struct Position {
        uint256 amount;        // Base currency amount
        uint256 mintPrice;     // Price at mint time
        uint256 mintTimestamp; // When minted
    }

    /// @notice Mapping of token ID to position data
    mapping(uint256 => Position) public positions;

    /// @notice Next token ID to mint
    uint256 private _nextTokenId;

    /// @notice Base URI for token metadata
    string public baseTokenURI;

    /// @notice Modifier to restrict access to the bounded Agency
    modifier onlyAgency() {
        require(msg.sender == agency, "App: caller is not the Agency");
        _;
    }

    /**
     * @notice Constructor
     * @param name_ NFT collection name
     * @param symbol_ NFT collection symbol
     */
    constructor(
        string memory name_,
        string memory symbol_
    ) ERC721(name_, symbol_) {
        _nextTokenId = 1;
    }

    /**
     * @notice Initialize the bounded Agency (can only be called once)
     * @param _agency The Agency contract address
     */
    function initialize(address _agency) external {
        require(agency == address(0), "Already initialized");
        require(_agency != address(0), "Invalid agency");
        agency = _agency;
    }

    /**
     * @inheritdoc IERC7527App
     */
    function mint(address to, bytes calldata data) external override onlyAgency returns (uint256 tokenId) {
        // Decode position data
        (uint256 amount, uint256 mintPrice, ) = abi.decode(data, (uint256, uint256, bytes));

        tokenId = _nextTokenId++;

        // Store position data
        positions[tokenId] = Position({
            amount: amount,
            mintPrice: mintPrice,
            mintTimestamp: block.timestamp
        });

        // Mint the NFT
        _safeMint(to, tokenId);

        emit PositionMinted(to, tokenId, amount);
    }

    /**
     * @inheritdoc IERC7527App
     */
    function burn(uint256 tokenId, bytes calldata /* data */) external override onlyAgency {
        require(_ownerOf(tokenId) != address(0), "Token does not exist");

        uint256 amount = positions[tokenId].amount;

        // Clear position data
        delete positions[tokenId];

        // Burn the NFT
        _burn(tokenId);

        emit PositionBurned(tokenId, amount);
    }

    /**
     * @inheritdoc IERC7527App
     */
    function getAgency() external view override returns (address) {
        return agency;
    }

    /**
     * @inheritdoc IERC7527App
     */
    function getPosition(uint256 tokenId) external view override returns (
        uint256 amount,
        uint256 mintPrice,
        uint256 mintTimestamp
    ) {
        Position memory pos = positions[tokenId];
        return (pos.amount, pos.mintPrice, pos.mintTimestamp);
    }

    /**
     * @notice Set the base token URI
     * @param uri New base URI
     */
    function setBaseURI(string calldata uri) external {
        require(msg.sender == agency, "Not authorized");
        baseTokenURI = uri;
    }

    /**
     * @notice Get token URI with on-chain SVG
     * @param tokenId The token ID
     * @return The token URI as a data URI
     */
    function tokenURI(uint256 tokenId) public view override returns (string memory) {
        require(_ownerOf(tokenId) != address(0), "Token does not exist");

        Position memory pos = positions[tokenId];

        // Generate SVG
        string memory svg = _generateSVG(tokenId, pos);

        // Generate metadata JSON
        string memory json = string(
            abi.encodePacked(
                '{"name": "UAMM Position #',
                tokenId.toString(),
                '", "description": "Price Oracle AMM liquidity position", "image": "data:image/svg+xml;base64,',
                Base64.encode(bytes(svg)),
                '", "attributes": [{"trait_type": "Amount", "value": "',
                _formatAmount(pos.amount),
                '"}, {"trait_type": "Mint Price", "value": "',
                _formatAmount(pos.mintPrice),
                '"}, {"trait_type": "Age", "value": "',
                ((block.timestamp - pos.mintTimestamp) / 1 days).toString(),
                ' days"}]}'
            )
        );

        return string(
            abi.encodePacked(
                "data:application/json;base64,",
                Base64.encode(bytes(json))
            )
        );
    }

    /**
     * @notice Generate SVG for a position
     */
    function _generateSVG(uint256 tokenId, Position memory pos) internal pure returns (string memory) {
        return string(
            abi.encodePacked(
                '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 400 400">',
                '<defs><linearGradient id="grad" x1="0%" y1="0%" x2="100%" y2="100%">',
                '<stop offset="0%" style="stop-color:#1a1a2e;stop-opacity:1" />',
                '<stop offset="100%" style="stop-color:#16213e;stop-opacity:1" />',
                '</linearGradient></defs>',
                '<rect width="400" height="400" fill="url(#grad)" rx="20"/>',
                '<text x="200" y="60" text-anchor="middle" fill="#00d4ff" font-size="24" font-family="monospace">UAMM Position</text>',
                '<text x="200" y="100" text-anchor="middle" fill="#ffffff" font-size="32" font-family="monospace">#',
                tokenId.toString(),
                '</text>',
                '<rect x="40" y="140" width="320" height="2" fill="#00d4ff" opacity="0.5"/>',
                '<text x="60" y="190" fill="#888888" font-size="14" font-family="monospace">Amount</text>',
                '<text x="340" y="190" text-anchor="end" fill="#ffffff" font-size="18" font-family="monospace">',
                _formatAmount(pos.amount),
                '</text>',
                '<text x="60" y="240" fill="#888888" font-size="14" font-family="monospace">Entry Price</text>',
                '<text x="340" y="240" text-anchor="end" fill="#ffffff" font-size="18" font-family="monospace">',
                _formatAmount(pos.mintPrice),
                '</text>',
                '<rect x="40" y="300" width="320" height="60" fill="#0f3460" rx="10"/>',
                '<text x="200" y="340" text-anchor="middle" fill="#00d4ff" font-size="16" font-family="monospace">Price Oracle AMM</text>',
                '</svg>'
            )
        );
    }

    /**
     * @notice Format amount for display (simplified)
     */
    function _formatAmount(uint256 amount) internal pure returns (string memory) {
        if (amount == 0) return "0";

        // Convert to string with 4 decimal places for readability
        uint256 whole = amount / 1e18;
        uint256 fraction = (amount % 1e18) / 1e14; // 4 decimal places

        if (fraction == 0) {
            return whole.toString();
        }

        return string(
            abi.encodePacked(
                whole.toString(),
                ".",
                _padLeft(fraction.toString(), 4)
            )
        );
    }

    /**
     * @notice Pad string with leading zeros
     */
    function _padLeft(string memory str, uint256 length) internal pure returns (string memory) {
        bytes memory strBytes = bytes(str);
        if (strBytes.length >= length) return str;

        bytes memory result = new bytes(length);
        uint256 padding = length - strBytes.length;

        for (uint256 i = 0; i < padding; i++) {
            result[i] = "0";
        }
        for (uint256 i = 0; i < strBytes.length; i++) {
            result[padding + i] = strBytes[i];
        }

        return string(result);
    }

    /**
     * @notice Check interface support
     */
    function supportsInterface(bytes4 interfaceId)
        public
        view
        override(ERC721Enumerable, IERC165)
        returns (bool)
    {
        return super.supportsInterface(interfaceId);
    }
}
