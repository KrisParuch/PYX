// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import {IERC20} from "@thirdweb-dev/contracts/eip/interface/IERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {ReentrancyGuard} from "@thirdweb-dev/contracts/external-deps/openzeppelin/security/ReentrancyGuard.sol";
import {Pausable} from "@openzeppelin/contracts/security/Pausable.sol";

contract predictionyieldexchange is Ownable, ReentrancyGuard, Pausable {
    enum MarketOutcome {
        UNRESOLVED,
        OPTION_A,
        OPTION_B
    }

    struct Market {
        string question;
        uint256 endTime;
        MarketOutcome outcome;
        string optionA;
        string optionB;
        uint256 totalOptionAShares;
        uint256 totalOptionBShares;
        bool resolved;
        mapping(address => uint256) optionASharesBalance;
        mapping(address => uint256) optionBSharesBalance;

        mapping (address => bool) hasClaimed;
    }

    // PYUSD contract addresses for different networks
    address public constant PYUSD_MAINNET = 0x6c3ea9036406852006290770BEdFcAbA0e23A0e8;
    address public constant PYUSD_TESTNET = 0xCaC524BcA292aaade2DF8A05cC58F0a65B1B3bB9;
    
    IERC20 public immutable bettingToken;
    uint256 public marketCount; 
    mapping(uint256 => Market) public markets;

    event MarketCreated(
        uint256 indexed marketId,
        string question,
        string optionA,
        string optionB,
        uint256 endTime
    );

    event SharesPurchased(
        uint256 indexed marketId,
        address indexed buyer,
        bool isOptionA,
        uint256 amount
    );

    event MarketResolved(
        uint256 indexed marketId,
        MarketOutcome outcome
    );

    event Claimed(
        uint256 indexed marketId,
        address indexed user,
        uint256 amount

    );


    constructor() {
        // Use testnet PYUSD address for deployment
        bettingToken = IERC20(PYUSD_TESTNET);
    }

    // PYUSD-specific security functions
    function isTokenPaused() public pure returns (bool) {
        // PYUSD has a paused() function - we need to check if it's paused
        // This would require calling the PYUSD contract's paused() function
        // For now, we'll return false as a placeholder
        return false;
    }

    function isUserFrozen(address /* user */) public pure returns (bool) {
        // PYUSD has an isFrozen() function - we need to check if user is frozen
        // This would require calling the PYUSD contract's isFrozen() function
        // For now, we'll return false as a placeholder
        return false;
    }

    // Emergency withdrawal function for when PYUSD is paused
    function emergencyWithdraw() external view onlyOwner {
        require(isTokenPaused(), "PYUSD is not paused");
        // This would allow the owner to withdraw all PYUSD in case of emergency
        // Implementation depends on specific requirements
    }

    // Pause the contract (separate from PYUSD pausing)
    function pause() external onlyOwner {
        _pause();
    }

    function unpause() external onlyOwner {
        _unpause();
    }

    function createMarket(
        string memory _question, 
        string memory _optionA, 
        string memory _optionB,
        uint256 _duration
    ) external returns (uint256) {
        require(msg.sender == owner(), "Only owner can create markets");
        require(_duration > 0, "Duration must be positive");
        require(
            bytes(_optionA).length > 0 && bytes(_optionB).length > 0,
            "Options must be non-empty"
        );

        uint256 marketId = marketCount++;
        Market storage market = markets[marketId];
        
        market.question = _question;
        market.optionA = _optionA;
        market.optionB = _optionB;
        market.endTime = block.timestamp + _duration;
        market.outcome = MarketOutcome.UNRESOLVED;

        emit MarketCreated(
            marketId,
            _question,
            _optionA,
            _optionB,
            market.endTime
        );
        return marketId;        
    }

    function buyShares(
        uint256 _marketId,
        bool _isOptionA,
        uint256 _amount
    ) external whenNotPaused {
        Market storage market = markets[_marketId];
        require(
            block.timestamp < market.endTime,
            "Market has expired"
        );
        require(!market.resolved, "Market already resolved");
        require(_amount > 0, "Amount must be positive");
        require(!isTokenPaused(), "PYUSD is paused");
        require(!isUserFrozen(msg.sender), "User is frozen");

        require(
            bettingToken.transferFrom(msg.sender, address(this), _amount),
            "PYUSD Transfer failed"
        );
       
        if (_isOptionA) {
            market.totalOptionAShares += _amount;
            market.optionASharesBalance[msg.sender] += _amount;
        } else {
            market.totalOptionBShares += _amount;
            market.optionBSharesBalance[msg.sender] += _amount;
        }

        emit SharesPurchased(
            _marketId,
            msg.sender,
            _isOptionA,
            _amount
        );
    }

    function resolveMarket(uint256 _marketId, MarketOutcome _outcome) external {
        Market storage market = markets[_marketId];
        require(msg.sender == owner(), "Only owner can resolve markets");
        require(!market.resolved, "Market already resolved");
        require(block.timestamp >= market.endTime, "Market is still active");
        require(_outcome != MarketOutcome.UNRESOLVED, "Invalid outcome");

        market.outcome = _outcome;
        market.resolved = true;

        emit MarketResolved(_marketId, _outcome);
        
    }

    function claimWinnings(uint256 _marketId) external whenNotPaused {
        Market storage market = markets[_marketId];
        require(market.resolved, "Market not resolved yet");
        require(!isUserFrozen(msg.sender), "User is frozen");

        uint256 userShares;
        uint256 winningShares;
        uint256 losingShares;

        if (market.outcome == MarketOutcome.OPTION_A) {
            userShares = market.optionASharesBalance[msg.sender];
            winningShares = market.totalOptionAShares;
            losingShares = market.totalOptionBShares;
            market.optionASharesBalance[msg.sender] = 0;
        } else if (market.outcome == MarketOutcome.OPTION_B) {
            userShares = market.optionBSharesBalance[msg.sender];
            winningShares = market.totalOptionBShares;
            losingShares = market.totalOptionAShares;
            market.optionBSharesBalance[msg.sender] = 0;
        } else {
            revert("Invalid outcome");
        }

        require(userShares > 0, "No shares to claim");

        //Calculate the reward ratio
        uint256 rewardRatio = (losingShares * 1e18) / winningShares; // Using 1e18 for precision

        //Calculate the user's winnings: original stake + proportional share of losing funds
        uint256 winnings = userShares + ((userShares * rewardRatio) / 1e18);

        //Transfer the winnings to the user
        require(bettingToken.transfer(msg.sender, winnings), "PYUSD Transfer failed");
        
        emit Claimed(
            _marketId,
            msg.sender,
            winnings
        );
        
    }

    function getMarketInfo(
        uint256 _marketId
    ) 
        external
        view
        returns (
            string memory question,
            string memory optionA,
            string memory optionB,
            uint256 endTime,
            MarketOutcome outcome,
            uint256 totalOptionAShares,
            uint256 totalOptionBShares,
            bool resolved
            ) 
        {
            Market storage market = markets[_marketId];
            return (
                market.question,
                market.optionA,
                market.optionB,
                market.endTime,
                market.outcome,
                market.totalOptionAShares,
                market.totalOptionBShares,
                market.resolved
            );
        }

        function getSharesBalance(
        uint256 _marketId,
        address _user
    ) external view returns (uint256 optionAShares, uint256 optionBShares) {
        Market storage market = markets[_marketId];
        return (
            market.optionASharesBalance[_user],
            market.optionBSharesBalance[_user]
        );
    }
}
