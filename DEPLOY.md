# Deploying

`script/Deploy.s.sol` deploys the **`StakingRewardsFactory`**. Individual
staking pools are *not* deployed by this script — you create them afterwards by
calling `createPool` on the deployed factory (see below).

> **Testnet first.** Deploy and exercise the full flow on a testnet (e.g.
> Sepolia) before any mainnet deployment. This code is **unaudited** (see
> [README](./README.md#status)).

## 1. Configure

The script reads everything from environment variables. Copy them into a local
`.env` (already gitignored) or export them in your shell:

| Variable        | Meaning                                                        |
| --------------- | ------------------------------------------------------------- |
| `PRIVATE_KEY`   | Deployer key, `0x`-prefixed hex. Use a **dedicated** key.     |
| `OWNER`         | Factory administrator (can set the fee and fee recipient).    |
| `FEE_RECIPIENT` | Address that receives pool-creation fees. Must be non-zero.   |
| `FEE_CAP`       | Immutable upper bound on the creation fee, in wei.            |
| `CREATION_FEE`  | Initial creation fee, in wei. Must be `<= FEE_CAP`.           |

These map directly onto the factory constructor
`StakingRewardsFactory(owner_, feeRecipient_, feeCap_, creationFee_)`.

Example `.env`:

```sh
PRIVATE_KEY=0xabc...          # dedicated deployer key, never a personal wallet
OWNER=0xYourAdminMultisig
FEE_RECIPIENT=0xYourTreasury
FEE_CAP=1000000000000000000   # 1 ether cap
CREATION_FEE=10000000000000000 # 0.01 ether initial fee (set 0 for free pools)
```

> **Use a dedicated deployer key** funded with just enough gas — not a personal
> or treasury wallet. Prefer a hardware wallet or `cast wallet` keystore over a
> raw `PRIVATE_KEY` for anything beyond a testnet.

## 2. Dry run (no broadcast)

```sh
source .env
forge script script/Deploy.s.sol:Deploy --rpc-url "$RPC_URL"
```

This simulates against the target network and prints the address the factory
*would* get, without sending a transaction.

## 3. Deploy (broadcast)

```sh
source .env
forge script script/Deploy.s.sol:Deploy \
  --rpc-url "$RPC_URL" \
  --broadcast \
  --verify --etherscan-api-key "$ETHERSCAN_API_KEY"
```

The script broadcasts from `PRIVATE_KEY` and logs the deployed factory address:

```
StakingRewardsFactory deployed at: 0x...
```

`--verify` is optional; drop it (and the API key) if you verify separately or
the network is unsupported.

## 4. Verify what you deployed

After deployment, independently confirm on the block explorer:

- the factory address the script logged matches the explorer,
- constructor args (`owner`, `feeRecipient`, `feeCap`, `creationFee`) are what
  you intended,
- `owner()` is your admin address and `feeRecipient()` your treasury.

Do not trust the log alone — read the values back from the deployed contract.

## 5. Create pools

Pools are created **through the deployed factory**, one call per pool:

```solidity
// createPool(stakingToken, rewardToken, rewardsDuration, poolOwner) payable
// msg.value must equal factory.creationFee().
address pool = factory.createPool{value: factory.creationFee()}(
    stakingToken,
    rewardToken,
    7 days,
    poolOwner
);
```

or with `cast`:

```sh
cast send "$FACTORY" \
  "createPool(address,address,uint256,address)(address)" \
  "$STAKING_TOKEN" "$REWARD_TOKEN" 604800 "$POOL_OWNER" \
  --value "$CREATION_FEE" \
  --rpc-url "$RPC_URL" --private-key "$PRIVATE_KEY"
```

`stakingToken` and `rewardToken` must differ. The `poolOwner` becomes the pool's
reward distributor (it calls `notifyRewardAmount` / `notifyRewardAmountFrom`,
`pause`, etc.). Fund and start each pool as described in the
[README](./README.md#usage).
