// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {StdInvariant} from "forge-std/StdInvariant.sol";
import {StakingRewards} from "../src/StakingRewards.sol";
import {MockERC20} from "./mocks/MockERC20.sol";

/// @notice Drives the pool through random stake/withdraw/claim/notify/warp
///         sequences while tracking the total reward tokens ever funded.
contract Handler is Test {
    StakingRewards public sr;
    MockERC20 public staking;
    MockERC20 public reward;

    address[] public actors;
    uint256 public totalFunded; // ghost: reward tokens ever placed in the pool
    uint256 public constant DURATION = 7 days;

    constructor(StakingRewards _sr, MockERC20 _staking, MockERC20 _reward) {
        sr = _sr;
        staking = _staking;
        reward = _reward;

        for (uint256 i = 0; i < 3; i++) {
            address a = address(uint160(0xA11CE + i));
            actors.push(a);
            staking.mint(a, 1_000_000 ether);
            vm.prank(a);
            staking.approve(address(sr), type(uint256).max);
        }
    }

    function _actor(uint256 seed) internal view returns (address) {
        return actors[seed % actors.length];
    }

    function stake(uint256 actorSeed, uint256 amount) external {
        address a = _actor(actorSeed);
        uint256 bal = staking.balanceOf(a);
        if (bal == 0) return;
        amount = bound(amount, 1, bal);
        vm.prank(a);
        sr.stake(amount);
    }

    function withdraw(uint256 actorSeed, uint256 amount) external {
        address a = _actor(actorSeed);
        uint256 bal = sr.balanceOf(a);
        if (bal == 0) return;
        amount = bound(amount, 1, bal);
        vm.prank(a);
        sr.withdraw(amount);
    }

    function getReward(uint256 actorSeed) external {
        vm.prank(_actor(actorSeed));
        sr.getReward();
    }

    function notify(uint256 amount) external {
        // Fund the pool, then notify. Bound the amount so the rate never rounds
        // to zero and the solvency check comfortably holds.
        amount = bound(amount, DURATION, 1_000_000 ether);
        reward.mint(address(sr), amount);
        totalFunded += amount;
        // Owner of the pool is this handler.
        try sr.notifyRewardAmount(amount) {}
            catch {
            // If it reverts, the tokens still sit in the pool; keep the ghost
            // consistent by treating them as funded (they raise the balance).
        }
    }

    function notifyFrom(uint256 amount) external {
        // Exercise the pulling variant: mint to the handler, approve, notify.
        // Tokens land in the pool only if the call succeeds, so the ghost is
        // bumped inside the try (atomic funding).
        amount = bound(amount, DURATION, 1_000_000 ether);
        reward.mint(address(this), amount);
        reward.approve(address(sr), amount);
        try sr.notifyRewardAmountFrom(amount) {
            totalFunded += amount;
        } catch {
            // Reverted: no tokens moved (transferFrom + notify are atomic), so
            // the ghost stays unchanged and the balance is unaffected.
        }
    }

    function warp(uint256 dt) external {
        dt = bound(dt, 1, 10 days);
        vm.warp(block.timestamp + dt);
    }

    // --- accounting helpers for the invariants --- //

    function sumEarned() external view returns (uint256 total) {
        for (uint256 i = 0; i < actors.length; i++) {
            total += sr.earned(actors[i]);
        }
    }

    function sumBalances() external view returns (uint256 total) {
        for (uint256 i = 0; i < actors.length; i++) {
            total += sr.balanceOf(actors[i]);
        }
    }
}

contract StakingRewardsInvariantTest is StdInvariant, Test {
    StakingRewards internal sr;
    MockERC20 internal staking;
    MockERC20 internal reward;
    Handler internal handler;

    uint256 internal constant T0 = 1_000_000;

    function setUp() public {
        vm.warp(T0);
        staking = new MockERC20("Stake", "STK", 18);
        reward = new MockERC20("Reward", "RWD", 18);
        // Handler is the pool owner so it can notify.
        sr = new StakingRewards(address(this), address(staking), address(reward), 7 days);
        handler = new Handler(sr, staking, reward);
        // Transfer ownership to the handler.
        sr.transferOwnership(address(handler));

        targetContract(address(handler));

        bytes4[] memory selectors = new bytes4[](6);
        selectors[0] = handler.stake.selector;
        selectors[1] = handler.withdraw.selector;
        selectors[2] = handler.getReward.selector;
        selectors[3] = handler.notify.selector;
        selectors[4] = handler.warp.selector;
        selectors[5] = handler.notifyFrom.selector;
        targetSelector(FuzzSelector({addr: address(handler), selectors: selectors}));
    }

    /// @notice Key solvency property: the protocol never owes or has paid out
    ///         more reward than was ever funded.
    function invariant_neverDistributeMoreThanFunded() public view {
        uint256 owedPlusPaid = handler.sumEarned() + sr.rewardsPaid();
        assertLe(owedPlusPaid, handler.totalFunded(), "distributed more than funded");
    }

    /// @notice Outstanding claimable rewards are always backed by real balance.
    function invariant_earnedBackedByBalance() public view {
        assertLe(handler.sumEarned(), reward.balanceOf(address(sr)), "earned exceeds balance");
    }

    /// @notice Internal supply accounting matches the sum of staker balances.
    function invariant_totalSupplyEqualsSumBalances() public view {
        assertEq(sr.totalSupply(), handler.sumBalances(), "supply != sum balances");
    }
}
