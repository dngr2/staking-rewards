// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {StakingRewardsFactory} from "../src/StakingRewardsFactory.sol";
import {StakingRewards} from "../src/StakingRewards.sol";
import {MockERC20} from "./mocks/MockERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

contract StakingRewardsFactoryTest is Test {
    StakingRewardsFactory internal factory;
    MockERC20 internal staking;
    MockERC20 internal reward;

    address internal admin = makeAddr("admin");
    address internal feeRecipient = makeAddr("feeRecipient");
    address internal poolOwner = makeAddr("poolOwner");
    address internal user = makeAddr("user");

    uint256 internal constant FEE_CAP = 1 ether;
    uint256 internal constant FEE = 0.01 ether;
    uint256 internal constant DURATION = 7 days;

    function setUp() public {
        staking = new MockERC20("Stake", "STK", 18);
        reward = new MockERC20("Reward", "RWD", 18);
        factory = new StakingRewardsFactory(admin, feeRecipient, FEE_CAP, FEE);
        vm.deal(user, 10 ether);
    }

    function test_createPool_deploysAndIndexes() public {
        vm.prank(user);
        address pool = factory.createPool{value: FEE}(address(staking), address(reward), DURATION, poolOwner);

        assertTrue(factory.isPool(pool), "not indexed");
        assertEq(factory.poolsLength(), 1, "length wrong");
        assertEq(factory.allPools(0), pool, "array wrong");

        StakingRewards sr = StakingRewards(pool);
        assertEq(address(sr.stakingToken()), address(staking));
        assertEq(address(sr.rewardsToken()), address(reward));
        assertEq(sr.rewardsDuration(), DURATION);
        assertEq(sr.owner(), poolOwner, "owner not set");
    }

    function test_createPool_forwardsFee() public {
        uint256 before = feeRecipient.balance;
        vm.prank(user);
        factory.createPool{value: FEE}(address(staking), address(reward), DURATION, poolOwner);
        assertEq(feeRecipient.balance - before, FEE, "fee not forwarded");
        assertEq(address(factory).balance, 0, "fee stuck in factory");
    }

    function test_createPool_wrongFeeReverts() public {
        vm.prank(user);
        vm.expectRevert(StakingRewardsFactory.IncorrectFee.selector);
        factory.createPool{value: FEE - 1}(address(staking), address(reward), DURATION, poolOwner);

        vm.prank(user);
        vm.expectRevert(StakingRewardsFactory.IncorrectFee.selector);
        factory.createPool{value: FEE + 1}(address(staking), address(reward), DURATION, poolOwner);
    }

    function test_createPool_zeroFeeWhenFree() public {
        vm.prank(admin);
        factory.setCreationFee(0);
        vm.prank(user);
        address pool = factory.createPool{value: 0}(address(staking), address(reward), DURATION, poolOwner);
        assertTrue(factory.isPool(pool));
    }

    function test_setCreationFee_boundedByCap() public {
        vm.prank(admin);
        factory.setCreationFee(FEE_CAP);
        assertEq(factory.creationFee(), FEE_CAP);

        vm.prank(admin);
        vm.expectRevert(StakingRewardsFactory.FeeAboveCap.selector);
        factory.setCreationFee(FEE_CAP + 1);
    }

    function test_setCreationFee_onlyOwner() public {
        vm.prank(user);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, user));
        factory.setCreationFee(0);
    }

    function test_setFeeRecipient() public {
        address nr = makeAddr("newRecipient");
        vm.prank(admin);
        factory.setFeeRecipient(nr);
        assertEq(factory.feeRecipient(), nr);

        vm.prank(admin);
        vm.expectRevert(StakingRewardsFactory.ZeroAddress.selector);
        factory.setFeeRecipient(address(0));
    }

    function test_constructor_feeAboveCapReverts() public {
        vm.expectRevert(StakingRewardsFactory.FeeAboveCap.selector);
        new StakingRewardsFactory(admin, feeRecipient, FEE_CAP, FEE_CAP + 1);
    }

    function test_deployedPool_isFunctional() public {
        vm.prank(user);
        address pool = factory.createPool{value: FEE}(address(staking), address(reward), DURATION, poolOwner);
        StakingRewards sr = StakingRewards(pool);

        staking.mint(user, 100 ether);
        vm.prank(user);
        staking.approve(pool, type(uint256).max);
        vm.prank(user);
        sr.stake(100 ether);

        reward.mint(pool, 700 ether);
        vm.prank(poolOwner);
        sr.notifyRewardAmount(700 ether);

        assertEq(sr.totalSupply(), 100 ether);
        assertGt(sr.rewardRate(), 0);
    }
}
