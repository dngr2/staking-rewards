// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {StakingRewards} from "../src/StakingRewards.sol";
import {MockERC20} from "./mocks/MockERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

contract StakingRewardsTest is Test {
    StakingRewards internal sr;
    MockERC20 internal staking;
    MockERC20 internal reward;

    address internal owner = makeAddr("owner");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");

    uint256 internal constant T0 = 1_000_000; // absolute base timestamp
    uint256 internal constant DURATION = 7 days;
    uint256 internal constant REWARD = 700 ether; // 100 ether/day, clean rate

    function setUp() public {
        vm.warp(T0);
        staking = new MockERC20("Stake", "STK", 18);
        reward = new MockERC20("Reward", "RWD", 18);
        sr = new StakingRewards(owner, address(staking), address(reward), DURATION);

        staking.mint(alice, 1_000 ether);
        staking.mint(bob, 1_000 ether);
        vm.prank(alice);
        staking.approve(address(sr), type(uint256).max);
        vm.prank(bob);
        staking.approve(address(sr), type(uint256).max);
    }

    // ----------------------------- helpers ------------------------------- //

    function _fundAndNotify(uint256 amount) internal {
        reward.mint(address(sr), amount);
        vm.prank(owner);
        sr.notifyRewardAmount(amount);
    }

    function _stake(address who, uint256 amount) internal {
        vm.prank(who);
        sr.stake(amount);
    }

    // ------------------------- accrual: single --------------------------- //

    function test_singleStaker_earnsFullRewardOverDuration() public {
        _stake(alice, 100 ether);
        _fundAndNotify(REWARD);

        vm.warp(T0 + DURATION);

        uint256 earned = sr.earned(alice);
        // The rate is truncated (reward/duration), so the payout is at most the
        // funded amount and within a rounding dust of it.
        assertLe(earned, REWARD, "earned exceeds funded");
        assertApproxEqAbs(earned, REWARD, 1e6, "earned not ~full reward");

        vm.prank(alice);
        sr.getReward();
        assertEq(reward.balanceOf(alice), earned, "getReward mismatch");
        assertEq(sr.earned(alice), 0, "reward not zeroed");
    }

    function test_earned_monotonicWithinPeriod() public {
        _stake(alice, 100 ether);
        _fundAndNotify(REWARD);

        uint256 prev;
        for (uint256 i = 1; i <= 7; i++) {
            vm.warp(T0 + i * 1 days);
            uint256 e = sr.earned(alice);
            assertGe(e, prev, "earned decreased");
            prev = e;
        }
    }

    function test_earned_cappedAtPeriodFinish() public {
        _stake(alice, 100 ether);
        _fundAndNotify(REWARD);

        vm.warp(T0 + DURATION);
        uint256 atFinish = sr.earned(alice);
        vm.warp(T0 + DURATION + 30 days);
        assertEq(sr.earned(alice), atFinish, "accrued past finish");
    }

    // -------------------------- accrual: two ----------------------------- //

    function test_twoStakers_splitProRataByStakeTime() public {
        // Equal stake, equal time -> equal rewards.
        _stake(alice, 100 ether);
        _stake(bob, 300 ether);
        _fundAndNotify(REWARD);

        vm.warp(T0 + DURATION);

        uint256 ea = sr.earned(alice);
        uint256 eb = sr.earned(bob);
        // bob staked 3x -> earns ~3x.
        assertApproxEqRel(eb, ea * 3, 1e12, "not 3:1 split");
        assertLe(ea + eb, REWARD, "combined exceeds funded");
        assertApproxEqAbs(ea + eb, REWARD, 1e6, "combined not ~full");
    }

    function test_stakeMidPeriod_checkpointsCorrectly() public {
        // Alice stakes for the whole period; Bob joins at the half.
        _stake(alice, 100 ether);
        _fundAndNotify(REWARD);

        vm.warp(T0 + DURATION / 2);
        _stake(bob, 100 ether);

        vm.warp(T0 + DURATION);

        uint256 ea = sr.earned(alice);
        uint256 eb = sr.earned(bob);

        // First half: alice alone gets ~REWARD/2.
        // Second half: alice & bob split ~REWARD/2 evenly => REWARD/4 each.
        // alice ~ 3/4 REWARD, bob ~ 1/4 REWARD.
        assertApproxEqRel(ea, (REWARD * 3) / 4, 1e12, "alice != 3/4");
        assertApproxEqRel(eb, REWARD / 4, 1e12, "bob != 1/4");
        assertLe(ea + eb, REWARD, "combined exceeds funded");
    }

    function test_withdrawMidPeriod_noLostOrExtraRewards() public {
        _stake(alice, 100 ether);
        _stake(bob, 100 ether);
        _fundAndNotify(REWARD);

        vm.warp(T0 + DURATION / 2);
        // Alice exits at the half; she should keep her first-half accrual.
        uint256 aliceAtHalf = sr.earned(alice);
        vm.prank(alice);
        sr.withdraw(100 ether);

        // Bob now alone for the second half.
        vm.warp(T0 + DURATION);

        uint256 eaFinal = sr.earned(alice);
        uint256 ebFinal = sr.earned(bob);

        // Alice's reward frozen at withdrawal-time accrual.
        assertEq(eaFinal, aliceAtHalf, "alice accrued after withdraw");
        assertApproxEqRel(eaFinal, REWARD / 4, 1e12, "alice != 1/4");
        // Bob: 1/4 (shared first half) + 1/2 (alone second half) = 3/4.
        assertApproxEqRel(ebFinal, (REWARD * 3) / 4, 1e12, "bob != 3/4");
        assertLe(eaFinal + ebFinal, REWARD, "combined exceeds funded");
    }

    // ------------------------- claim / exit ------------------------------ //

    function test_getReward_transfersAndZeroes() public {
        _stake(alice, 100 ether);
        _fundAndNotify(REWARD);
        vm.warp(T0 + DURATION);

        uint256 e = sr.earned(alice);
        assertGt(e, 0);
        vm.prank(alice);
        sr.getReward();
        assertEq(reward.balanceOf(alice), e);
        assertEq(sr.rewards(alice), 0);
        assertEq(sr.earned(alice), 0);
    }

    function test_exit_withdrawsAllAndClaims() public {
        _stake(alice, 100 ether);
        _fundAndNotify(REWARD);
        vm.warp(T0 + DURATION);

        uint256 e = sr.earned(alice);
        vm.prank(alice);
        sr.exit();

        assertEq(sr.balanceOf(alice), 0, "still staked");
        assertEq(staking.balanceOf(alice), 1_000 ether, "principal not returned");
        assertEq(reward.balanceOf(alice), e, "reward not paid");
        assertEq(sr.totalSupply(), 0, "supply not zero");
    }

    // ------------------------- notifyRewardAmount ------------------------ //

    function test_notify_freshPeriodSetsRate() public {
        _fundAndNotify(REWARD);
        assertEq(sr.rewardRate(), REWARD / DURATION, "rate wrong");
        assertEq(sr.periodFinish(), T0 + DURATION, "finish wrong");
    }

    function test_notify_midPeriodFoldsLeftover() public {
        _fundAndNotify(REWARD);
        uint256 rate1 = sr.rewardRate();

        // Halfway through, add another full REWARD.
        vm.warp(T0 + DURATION / 2);
        reward.mint(address(sr), REWARD);
        vm.prank(owner);
        sr.notifyRewardAmount(REWARD);

        uint256 remaining = DURATION / 2;
        uint256 leftover = remaining * rate1;
        uint256 expectedRate = (REWARD + leftover) / DURATION;
        assertEq(sr.rewardRate(), expectedRate, "leftover not folded");
        assertGt(sr.rewardRate(), rate1, "rate did not rise");
        assertEq(sr.periodFinish(), T0 + DURATION / 2 + DURATION, "finish not extended");
    }

    function test_notify_solvencyRevertsWhenUnderfunded() public {
        // Only fund half of what we notify -> require must revert.
        reward.mint(address(sr), REWARD / 2);
        vm.prank(owner);
        vm.expectRevert(StakingRewards.RewardTooHigh.selector);
        sr.notifyRewardAmount(REWARD);
    }

    function test_notify_revertsOnZeroRate() public {
        // reward < duration -> reward/duration == 0.
        reward.mint(address(sr), 100);
        vm.prank(owner);
        vm.expectRevert(StakingRewards.RewardRateZero.selector);
        sr.notifyRewardAmount(100);
    }

    function test_notify_onlyOwner() public {
        reward.mint(address(sr), REWARD);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        sr.notifyRewardAmount(REWARD);
    }

    function test_rewardsNeverExceedFunded() public {
        _stake(alice, 100 ether);
        _fundAndNotify(REWARD);
        vm.warp(T0 + DURATION + 10 days);

        // Even long after finish, total claimable is bounded by funding.
        assertLe(sr.earned(alice), REWARD, "earned exceeds funded");

        vm.prank(alice);
        sr.exit();
        assertLe(reward.balanceOf(alice), REWARD, "paid exceeds funded");
    }

    // ------------------------- setRewardsDuration ------------------------ //

    function test_setDuration_blockedDuringActivePeriod() public {
        _fundAndNotify(REWARD);
        vm.prank(owner);
        vm.expectRevert(StakingRewards.RewardPeriodActive.selector);
        sr.setRewardsDuration(14 days);
    }

    function test_setDuration_allowedAfterPeriod() public {
        _fundAndNotify(REWARD);
        vm.warp(T0 + DURATION);
        vm.prank(owner);
        sr.setRewardsDuration(14 days);
        assertEq(sr.rewardsDuration(), 14 days);
    }

    // ----------------------------- recover ------------------------------- //

    function test_recover_cannotTouchStakingToken() public {
        _stake(alice, 100 ether);
        vm.prank(owner);
        vm.expectRevert(StakingRewards.CannotRecoverStakingToken.selector);
        sr.recoverERC20(address(staking), owner, 1 ether);
    }

    function test_recover_cannotTouchAllocatedReward() public {
        _stake(alice, 100 ether);
        _fundAndNotify(REWARD);

        // The whole funded amount is reserved for the active period; only sub-wei
        // rounding dust is unallocated, so any material amount must revert.
        vm.prank(owner);
        vm.expectRevert(StakingRewards.InsufficientUnallocatedRewards.selector);
        sr.recoverERC20(address(reward), owner, 1 ether);
    }

    function test_recover_allowsUnallocatedRewardSurplus() public {
        _fundAndNotify(REWARD);
        // Send a surplus of reward tokens that is not part of any period.
        uint256 surplus = 5 ether;
        reward.mint(address(sr), surplus);

        // Unallocated == balance minus what is reserved for stakers.
        uint256 unallocated = reward.balanceOf(address(sr)) - sr.reservedRewards();
        assertGe(unallocated, surplus, "surplus not recoverable");

        vm.prank(owner);
        sr.recoverERC20(address(reward), owner, unallocated);
        assertEq(reward.balanceOf(owner), unallocated, "surplus not recovered");

        // Nothing unallocated remains: even one wei reverts.
        vm.prank(owner);
        vm.expectRevert(StakingRewards.InsufficientUnallocatedRewards.selector);
        sr.recoverERC20(address(reward), owner, 1);
    }

    function test_recover_strayToken() public {
        MockERC20 stray = new MockERC20("Stray", "STR", 18);
        stray.mint(address(sr), 50 ether);
        vm.prank(owner);
        sr.recoverERC20(address(stray), owner, 50 ether);
        assertEq(stray.balanceOf(owner), 50 ether);
    }

    // ------------------------- constructor guards ------------------------ //

    function test_constructor_rejectsSameToken() public {
        vm.expectRevert(StakingRewards.SameToken.selector);
        new StakingRewards(owner, address(staking), address(staking), DURATION);
    }

    function test_constructor_rejectsZeroAddress() public {
        vm.expectRevert(StakingRewards.ZeroAddress.selector);
        new StakingRewards(owner, address(0), address(reward), DURATION);
    }

    function test_stake_zeroReverts() public {
        vm.prank(alice);
        vm.expectRevert(StakingRewards.ZeroAmount.selector);
        sr.stake(0);
    }

    // ------------------------------ pause -------------------------------- //

    function test_pause_blocksStake() public {
        vm.prank(owner);
        sr.pause();
        vm.prank(alice);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        sr.stake(100 ether);
    }

    function test_pause_stillAllowsWithdrawGetRewardExit() public {
        // Stake and accrue before pausing.
        _stake(alice, 100 ether);
        _stake(bob, 100 ether);
        _fundAndNotify(REWARD);
        vm.warp(T0 + DURATION / 2);

        vm.prank(owner);
        sr.pause();

        // Withdraw works while paused.
        vm.prank(alice);
        sr.withdraw(50 ether);
        assertEq(sr.balanceOf(alice), 50 ether, "withdraw blocked by pause");

        // getReward works while paused.
        uint256 aBefore = reward.balanceOf(alice);
        vm.prank(alice);
        sr.getReward();
        assertGt(reward.balanceOf(alice) - aBefore, 0, "getReward blocked by pause");

        // exit (withdraw + getReward) works while paused.
        vm.prank(bob);
        sr.exit();
        assertEq(sr.balanceOf(bob), 0, "exit blocked by pause");
        assertEq(staking.balanceOf(bob), 1_000 ether, "bob principal not returned");
    }

    function test_pause_onlyOwner() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        sr.pause();
    }

    function test_unpause_restoresStake() public {
        vm.prank(owner);
        sr.pause();
        vm.prank(owner);
        sr.unpause();
        _stake(alice, 100 ether);
        assertEq(sr.balanceOf(alice), 100 ether, "stake not restored after unpause");
    }

    // ---------------------- notifyRewardAmountFrom ----------------------- //

    function test_notifyFrom_pullsAndSetsRate() public {
        // Owner holds the reward tokens and approves the pool; no pre-funding.
        reward.mint(owner, REWARD);
        vm.prank(owner);
        reward.approve(address(sr), REWARD);

        uint256 poolBefore = reward.balanceOf(address(sr));
        vm.prank(owner);
        sr.notifyRewardAmountFrom(REWARD);

        assertEq(reward.balanceOf(address(sr)) - poolBefore, REWARD, "tokens not pulled");
        assertEq(reward.balanceOf(owner), 0, "owner not debited");
        assertEq(sr.rewardRate(), REWARD / DURATION, "rate wrong");
        assertEq(sr.periodFinish(), T0 + DURATION, "finish wrong");
    }

    function test_notifyFrom_accruesLikePlainNotify() public {
        _stake(alice, 100 ether);
        reward.mint(owner, REWARD);
        vm.prank(owner);
        reward.approve(address(sr), REWARD);
        vm.prank(owner);
        sr.notifyRewardAmountFrom(REWARD);

        vm.warp(T0 + DURATION);
        uint256 e = sr.earned(alice);
        assertLe(e, REWARD, "earned exceeds funded");
        assertApproxEqAbs(e, REWARD, 1e6, "earned not ~full reward");
    }

    function test_notifyFrom_revertsWithoutApproval() public {
        reward.mint(owner, REWARD);
        // No approval given.
        vm.prank(owner);
        vm.expectRevert();
        sr.notifyRewardAmountFrom(REWARD);
    }

    function test_notifyFrom_onlyOwner() public {
        reward.mint(alice, REWARD);
        vm.prank(alice);
        reward.approve(address(sr), REWARD);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        sr.notifyRewardAmountFrom(REWARD);
    }

    function test_notifyFrom_atomicWhenUnderfunded() public {
        // The pulling variant can only ever back its own stream with tokens it
        // actually pulled, so an under-funded caller fails at the transfer and
        // the whole call reverts atomically: no rate, no period, no stray funds.
        reward.mint(owner, REWARD / 2);
        vm.prank(owner);
        reward.approve(address(sr), type(uint256).max);

        vm.prank(owner);
        vm.expectRevert(); // ERC20InsufficientBalance from the pull
        sr.notifyRewardAmountFrom(REWARD);

        assertEq(reward.balanceOf(address(sr)), 0, "tokens leaked on revert");
        assertEq(sr.rewardRate(), 0, "rate set on revert");
        assertEq(sr.periodFinish(), 0, "period set on revert");
    }

    // -------------------- recoverableRewardSurplus ----------------------- //

    function test_recoverableSurplus_matchesRecoverCap() public {
        _stake(alice, 100 ether);
        _fundAndNotify(REWARD);
        // Add a surplus beyond the active period.
        uint256 surplus = 5 ether;
        reward.mint(address(sr), surplus);

        vm.warp(T0 + DURATION / 2);

        uint256 recoverable = sr.recoverableRewardSurplus();
        // The whole recoverable amount can be swept; one wei more cannot.
        vm.prank(owner);
        sr.recoverERC20(address(reward), owner, recoverable);
        assertEq(reward.balanceOf(owner), recoverable, "surplus not swept");

        vm.prank(owner);
        vm.expectRevert(StakingRewards.InsufficientUnallocatedRewards.selector);
        sr.recoverERC20(address(reward), owner, 1);

        assertEq(sr.recoverableRewardSurplus(), 0, "surplus not drained to zero");
    }

    function test_recoverableSurplus_zeroWhenFullyReserved() public {
        _stake(alice, 100 ether);
        _fundAndNotify(REWARD);
        // Everything funded backs the active stream; only sub-wei dust is free.
        assertLt(sr.recoverableRewardSurplus(), 1e6, "unexpected surplus");
    }

    function test_recoverableSurplus_foldsLiveAccrual() public {
        // A cold read of the reserve must include rewards that have streamed
        // since the last checkpoint, so the surplus view never overstates what
        // recover would actually allow.
        _stake(alice, 100 ether);
        _fundAndNotify(REWARD);
        reward.mint(address(sr), 5 ether);

        // Move deep into the period without any checkpoint.
        vm.warp(T0 + DURATION);

        uint256 viewSurplus = sr.recoverableRewardSurplus();
        // recoverERC20 checkpoints first; the amount it permits must equal the
        // view (no more, no less than the surplus over everything owed).
        vm.prank(owner);
        sr.recoverERC20(address(reward), owner, viewSurplus);
        vm.prank(owner);
        vm.expectRevert(StakingRewards.InsufficientUnallocatedRewards.selector);
        sr.recoverERC20(address(reward), owner, 1);
    }
}
