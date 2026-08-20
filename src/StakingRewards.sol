// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

/// @title StakingRewards
/// @notice Synthetix-style liquidity mining. Stake `stakingToken` to earn
///         `rewardsToken`, streamed linearly over `rewardsDuration`.
/// @dev    Rewards accrue through the canonical reward-per-token accumulator.
///         Every state-changing entry point checkpoints rewards BEFORE it
///         mutates any balance (the correctness-critical ordering), so a
///         staker's accrual is always computed against the balance it held
///         while the reward was streaming.
contract StakingRewards is ReentrancyGuard, Ownable {
    using SafeERC20 for IERC20;

    // --------------------------------------------------------------------- //
    //                                Errors                                 //
    // --------------------------------------------------------------------- //

    error ZeroAmount();
    error ZeroAddress();
    error SameToken();
    /// @notice Notified reward would leave the contract unable to pay it out.
    error RewardTooHigh();
    /// @notice Computed reward rate rounded down to zero.
    error RewardRateZero();
    /// @notice `setRewardsDuration` while a reward period is still running.
    error RewardPeriodActive();
    /// @notice Attempt to recover the staking token (stakers' principal).
    error CannotRecoverStakingToken();
    /// @notice Attempt to recover reward tokens still owed to stakers.
    error InsufficientUnallocatedRewards();

    // --------------------------------------------------------------------- //
    //                                Events                                 //
    // --------------------------------------------------------------------- //

    event Staked(address indexed account, uint256 amount);
    event Withdrawn(address indexed account, uint256 amount);
    event RewardPaid(address indexed account, uint256 reward);
    event RewardAdded(uint256 reward, uint256 periodFinish);
    event RewardsDurationUpdated(uint256 newDuration);
    event Recovered(address indexed token, address indexed to, uint256 amount);

    // --------------------------------------------------------------------- //
    //                                Storage                                //
    // --------------------------------------------------------------------- //

    /// @notice Token distributed as rewards.
    IERC20 public immutable rewardsToken;
    /// @notice Token staked to earn rewards.
    IERC20 public immutable stakingToken;

    /// @notice Timestamp at which the current reward period ends.
    uint256 public periodFinish;
    /// @notice Rewards emitted per second across the whole pool.
    uint256 public rewardRate;
    /// @notice Length of a reward period, in seconds.
    uint256 public rewardsDuration;
    /// @notice Last time the accumulator was updated.
    uint256 public lastUpdateTime;
    /// @notice Accumulated reward-per-token, scaled by 1e18.
    uint256 public rewardPerTokenStored;

    /// @notice Cumulative rewards that have vested to stakers (global),
    ///         i.e. moved out of the future stream into claimable balances.
    uint256 public accountedRewards;
    /// @notice Cumulative rewards paid out via `getReward`.
    uint256 public rewardsPaid;

    /// @notice `rewardPerTokenStored` last checkpointed for an account.
    mapping(address => uint256) public userRewardPerTokenPaid;
    /// @notice Rewards owed to an account, settled up to its last checkpoint.
    mapping(address => uint256) public rewards;

    uint256 private _totalSupply;
    mapping(address => uint256) private _balances;

    // --------------------------------------------------------------------- //
    //                              Constructor                              //
    // --------------------------------------------------------------------- //

    /// @param owner_ Address that may notify rewards and administer the pool.
    /// @param stakingToken_ Token users stake.
    /// @param rewardsToken_ Token users earn.
    /// @param rewardsDuration_ Length of a reward period, in seconds.
    constructor(address owner_, address stakingToken_, address rewardsToken_, uint256 rewardsDuration_)
        Ownable(owner_)
    {
        if (stakingToken_ == address(0) || rewardsToken_ == address(0)) revert ZeroAddress();
        // Conflating principal and rewards in one token would break the
        // balance-based solvency check; disallow it outright.
        if (stakingToken_ == rewardsToken_) revert SameToken();
        if (rewardsDuration_ == 0) revert ZeroAmount();

        stakingToken = IERC20(stakingToken_);
        rewardsToken = IERC20(rewardsToken_);
        rewardsDuration = rewardsDuration_;
    }

    // --------------------------------------------------------------------- //
    //                                Modifier                               //
    // --------------------------------------------------------------------- //

    /// @dev Checkpoints the global accumulator and, when `account` is set, the
    ///      account's owed rewards. MUST run before any balance change.
    modifier updateReward(address account) {
        uint256 rptBefore = rewardPerTokenStored;
        uint256 rpt = rewardPerToken();
        rewardPerTokenStored = rpt;

        // Global bookkeeping: whatever the accumulator advanced by, times the
        // supply it was streaming to, is what just vested to stakers.
        if (_totalSupply != 0) {
            accountedRewards += Math.mulDiv(rpt - rptBefore, _totalSupply, 1e18);
        }

        lastUpdateTime = lastTimeRewardApplicable();

        if (account != address(0)) {
            rewards[account] = earned(account);
            userRewardPerTokenPaid[account] = rpt;
        }
        _;
    }

    // --------------------------------------------------------------------- //
    //                                 Views                                 //
    // --------------------------------------------------------------------- //

    /// @notice Total amount of staking token held for stakers.
    function totalSupply() external view returns (uint256) {
        return _totalSupply;
    }

    /// @notice Staked balance of `account`.
    function balanceOf(address account) external view returns (uint256) {
        return _balances[account];
    }

    /// @notice Latest time for which rewards are applicable (capped at finish).
    function lastTimeRewardApplicable() public view returns (uint256) {
        return Math.min(block.timestamp, periodFinish);
    }

    /// @notice Current reward-per-token accumulator, scaled by 1e18.
    function rewardPerToken() public view returns (uint256) {
        if (_totalSupply == 0) {
            return rewardPerTokenStored;
        }
        uint256 elapsed = lastTimeRewardApplicable() - lastUpdateTime;
        return rewardPerTokenStored + Math.mulDiv(elapsed * rewardRate, 1e18, _totalSupply);
    }

    /// @notice Rewards earned by `account` but not yet claimed.
    function earned(address account) public view returns (uint256) {
        return
            Math.mulDiv(_balances[account], rewardPerToken() - userRewardPerTokenPaid[account], 1e18) + rewards[account];
    }

    /// @notice Total rewards emitted over a full reward period at the current rate.
    function getRewardForDuration() external view returns (uint256) {
        return rewardRate * rewardsDuration;
    }

    /// @notice Reward tokens that are committed to stakers and must not be
    ///         recovered: everything accrued-but-unclaimed plus the remaining
    ///         future stream of the active period.
    function reservedRewards() public view returns (uint256) {
        uint256 accruedUnclaimed = accountedRewards - rewardsPaid;
        uint256 future;
        if (block.timestamp < periodFinish) {
            future = rewardRate * (periodFinish - block.timestamp);
        }
        return accruedUnclaimed + future;
    }

    // --------------------------------------------------------------------- //
    //                            Staker actions                             //
    // --------------------------------------------------------------------- //

    /// @notice Stake `amount` of the staking token.
    function stake(uint256 amount) external nonReentrant updateReward(msg.sender) {
        if (amount == 0) revert ZeroAmount();
        _totalSupply += amount;
        _balances[msg.sender] += amount;
        stakingToken.safeTransferFrom(msg.sender, address(this), amount);
        emit Staked(msg.sender, amount);
    }

    /// @notice Withdraw `amount` of previously staked tokens.
    function withdraw(uint256 amount) public nonReentrant updateReward(msg.sender) {
        if (amount == 0) revert ZeroAmount();
        _totalSupply -= amount;
        _balances[msg.sender] -= amount;
        stakingToken.safeTransfer(msg.sender, amount);
        emit Withdrawn(msg.sender, amount);
    }

    /// @notice Claim all accrued rewards.
    function getReward() public nonReentrant updateReward(msg.sender) {
        uint256 reward = rewards[msg.sender];
        if (reward != 0) {
            rewards[msg.sender] = 0;
            rewardsPaid += reward;
            rewardsToken.safeTransfer(msg.sender, reward);
            emit RewardPaid(msg.sender, reward);
        }
    }

    /// @notice Withdraw the entire staked balance and claim rewards.
    function exit() external {
        withdraw(_balances[msg.sender]);
        getReward();
    }

    // --------------------------------------------------------------------- //
    //                            Administration                             //
    // --------------------------------------------------------------------- //

    /// @notice Start a new reward period, or extend the running one, with
    ///         `reward` tokens. The reward tokens MUST already sit in the
    ///         contract before this call.
    /// @dev    Folds any leftover of an active period into the new rate, then
    ///         enforces the classic solvency check: the contract must hold at
    ///         least `rewardRate * rewardsDuration` reward tokens.
    function notifyRewardAmount(uint256 reward) external onlyOwner updateReward(address(0)) {
        if (block.timestamp >= periodFinish) {
            rewardRate = reward / rewardsDuration;
        } else {
            uint256 remaining = periodFinish - block.timestamp;
            uint256 leftover = remaining * rewardRate;
            rewardRate = (reward + leftover) / rewardsDuration;
        }

        if (rewardRate == 0) revert RewardRateZero();

        // Solvency: never promise a stream the contract cannot cover. The
        // check uses the live balance, so leftover tokens already held count.
        uint256 balance = rewardsToken.balanceOf(address(this));
        if (rewardRate > balance / rewardsDuration) revert RewardTooHigh();

        lastUpdateTime = block.timestamp;
        periodFinish = block.timestamp + rewardsDuration;
        emit RewardAdded(reward, periodFinish);
    }

    /// @notice Set the reward period length. Only allowed while no period runs.
    function setRewardsDuration(uint256 newDuration) external onlyOwner {
        if (block.timestamp < periodFinish) revert RewardPeriodActive();
        if (newDuration == 0) revert ZeroAmount();
        rewardsDuration = newDuration;
        emit RewardsDurationUpdated(newDuration);
    }

    /// @notice Recover stray tokens sent to the contract.
    /// @dev    Never the staking token (principal), and never reward tokens
    ///         beyond the unallocated surplus.
    function recoverERC20(address token, address to, uint256 amount) external onlyOwner updateReward(address(0)) {
        if (to == address(0)) revert ZeroAddress();
        if (token == address(stakingToken)) revert CannotRecoverStakingToken();

        if (token == address(rewardsToken)) {
            uint256 balance = rewardsToken.balanceOf(address(this));
            uint256 reserved = reservedRewards();
            uint256 unallocated = balance > reserved ? balance - reserved : 0;
            if (amount > unallocated) revert InsufficientUnallocatedRewards();
        }

        IERC20(token).safeTransfer(to, amount);
        emit Recovered(token, to, amount);
    }
}
