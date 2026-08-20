// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Address} from "@openzeppelin/contracts/utils/Address.sol";
import {StakingRewards} from "./StakingRewards.sol";

/// @title StakingRewardsFactory
/// @notice Deploys and indexes StakingRewards pools, charging a bounded flat
///         creation fee that is forwarded to the fee recipient.
contract StakingRewardsFactory is Ownable {
    using Address for address payable;

    // --------------------------------------------------------------------- //
    //                                Errors                                 //
    // --------------------------------------------------------------------- //

    error ZeroAddress();
    error FeeAboveCap();
    error IncorrectFee();

    // --------------------------------------------------------------------- //
    //                                Events                                 //
    // --------------------------------------------------------------------- //

    event PoolCreated(
        address indexed pool,
        address indexed stakingToken,
        address indexed rewardToken,
        address owner,
        uint256 rewardsDuration
    );
    event CreationFeeUpdated(uint256 newFee);
    event FeeRecipientUpdated(address indexed newRecipient);

    // --------------------------------------------------------------------- //
    //                                Storage                                //
    // --------------------------------------------------------------------- //

    /// @notice Hard upper bound on the creation fee, fixed at deployment.
    uint256 public immutable feeCap;

    /// @notice Flat fee charged per pool creation, in wei.
    uint256 public creationFee;
    /// @notice Address that receives creation fees.
    address public feeRecipient;

    /// @notice All pools ever created, in order.
    address[] public allPools;
    /// @notice Whether an address is a pool deployed by this factory.
    mapping(address => bool) public isPool;

    // --------------------------------------------------------------------- //
    //                              Constructor                              //
    // --------------------------------------------------------------------- //

    /// @param owner_ Factory administrator.
    /// @param feeRecipient_ Address that receives creation fees.
    /// @param feeCap_ Immutable upper bound on the creation fee.
    /// @param creationFee_ Initial creation fee (must be <= cap).
    constructor(address owner_, address feeRecipient_, uint256 feeCap_, uint256 creationFee_) Ownable(owner_) {
        if (feeRecipient_ == address(0)) revert ZeroAddress();
        if (creationFee_ > feeCap_) revert FeeAboveCap();
        feeRecipient = feeRecipient_;
        feeCap = feeCap_;
        creationFee = creationFee_;
    }

    // --------------------------------------------------------------------- //
    //                                Views                                  //
    // --------------------------------------------------------------------- //

    /// @notice Number of pools created.
    function poolsLength() external view returns (uint256) {
        return allPools.length;
    }

    // --------------------------------------------------------------------- //
    //                            Pool creation                              //
    // --------------------------------------------------------------------- //

    /// @notice Deploy a new StakingRewards pool.
    /// @param stakingToken Token stakers deposit.
    /// @param rewardToken Token stakers earn.
    /// @param rewardsDuration Length of a reward period, in seconds.
    /// @param owner Owner of the new pool (reward distributor / admin).
    /// @return pool Address of the deployed pool.
    function createPool(address stakingToken, address rewardToken, uint256 rewardsDuration, address owner)
        external
        payable
        returns (address pool)
    {
        if (msg.value != creationFee) revert IncorrectFee();

        pool = address(new StakingRewards(owner, stakingToken, rewardToken, rewardsDuration));
        allPools.push(pool);
        isPool[pool] = true;

        if (msg.value != 0) {
            payable(feeRecipient).sendValue(msg.value);
        }

        emit PoolCreated(pool, stakingToken, rewardToken, owner, rewardsDuration);
    }

    // --------------------------------------------------------------------- //
    //                            Administration                             //
    // --------------------------------------------------------------------- //

    /// @notice Update the flat creation fee (bounded by `feeCap`).
    function setCreationFee(uint256 newFee) external onlyOwner {
        if (newFee > feeCap) revert FeeAboveCap();
        creationFee = newFee;
        emit CreationFeeUpdated(newFee);
    }

    /// @notice Update the fee recipient.
    function setFeeRecipient(address newRecipient) external onlyOwner {
        if (newRecipient == address(0)) revert ZeroAddress();
        feeRecipient = newRecipient;
        emit FeeRecipientUpdated(newRecipient);
    }
}
