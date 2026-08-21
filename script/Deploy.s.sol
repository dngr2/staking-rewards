// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Script, console2} from "forge-std/Script.sol";
import {StakingRewardsFactory} from "../src/StakingRewardsFactory.sol";

/// @notice Deploys the StakingRewardsFactory. Individual pools are created
///         afterwards by calling `createPool` on the deployed factory.
/// @dev    Configured entirely from environment variables so the same script
///         works against any network. Run against a testnet first.
///
/// Env vars (all required):
///   PRIVATE_KEY   - deployer key, hex with 0x prefix (use a dedicated key)
///   OWNER         - factory administrator (can set fee / fee recipient)
///   FEE_RECIPIENT - address that receives pool-creation fees
///   FEE_CAP       - immutable upper bound on the creation fee, in wei
///   CREATION_FEE  - initial creation fee, in wei (must be <= FEE_CAP)
contract Deploy is Script {
    function run() external returns (StakingRewardsFactory factory) {
        uint256 deployerKey = vm.envUint("PRIVATE_KEY");
        address owner = vm.envAddress("OWNER");
        address feeRecipient = vm.envAddress("FEE_RECIPIENT");
        uint256 feeCap = vm.envUint("FEE_CAP");
        uint256 creationFee = vm.envUint("CREATION_FEE");

        require(owner != address(0), "OWNER is zero");
        require(feeRecipient != address(0), "FEE_RECIPIENT is zero");
        require(creationFee <= feeCap, "CREATION_FEE > FEE_CAP");

        vm.startBroadcast(deployerKey);
        factory = new StakingRewardsFactory(owner, feeRecipient, feeCap, creationFee);
        vm.stopBroadcast();

        console2.log("StakingRewardsFactory deployed at:", address(factory));
        console2.log("  owner:        ", owner);
        console2.log("  feeRecipient: ", feeRecipient);
        console2.log("  feeCap:       ", feeCap);
        console2.log("  creationFee:  ", creationFee);
    }
}
