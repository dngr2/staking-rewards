# Staking Rewards

Synthetix-style liquidity mining in Solidity: a `StakingRewards` pool plus a
`StakingRewardsFactory`. A project stakes an ERC20 (e.g. an LP token) to earn a
reward ERC20, streamed linearly over a fixed duration.

## Contracts

- **`StakingRewards.sol`** — the canonical Synthetix reward accumulator.
  - `stake` / `withdraw` the staking token, `getReward` to claim, `exit` to do
    both at once.
  - `notifyRewardAmount(reward)` (owner / reward distributor) starts or extends
    a reward period of `rewardsDuration`.
  - `setRewardsDuration` (only while no period is active), `recoverERC20` for
    stray tokens.
- **`StakingRewardsFactory.sol`** — deploys and indexes pools, charging a
  bounded flat creation fee that is forwarded to the fee recipient.

## How accrual works

Rewards accrue through the reward-per-token accumulator:

```
rewardPerToken = rewardPerTokenStored + elapsed * rewardRate * 1e18 / totalSupply
earned(a)      = balanceOf(a) * (rewardPerToken - userPaid[a]) / 1e18 + rewards[a]
```

### Checkpoint before balance

Every state-changing entry point runs the `updateReward(account)` modifier
**before** it mutates any balance. The modifier advances the global accumulator
to now and settles the account's owed rewards against the balance it held while
the reward was streaming. Checkpointing after a balance change would credit new
stake with rewards it never earned (or strip a leaver of rewards it did) — the
ordering is the correctness-critical part of the pattern.

### Solvency-checked notify

`notifyRewardAmount` sets `rewardRate = reward / rewardsDuration` for a fresh
period, or folds the leftover of an active period into the new rate. It then
enforces the classic solvency check against the live reward balance:

```
require(rewardRate * rewardsDuration <= rewardsToken.balanceOf(this))
```

Because the pool never streams faster than `rewardRate` and never longer than
`rewardsDuration`, the most it can ever pay from a funding is
`rewardRate * rewardsDuration`, which the check caps at the tokens actually
held. The protocol therefore can never distribute more than was funded — no
infinite mint, no under-collateralised promise. The staking token and reward
token are required to differ so this balance check is never confused by staked
principal.

### Recover protection

`recoverERC20` can sweep stray tokens but never the staking token (stakers'
principal) and never reward tokens beyond the unallocated surplus — the reserve
covers everything accrued-but-unclaimed plus the remaining future stream.

## Factory fee

`createPool(stakingToken, rewardToken, rewardsDuration, owner)` charges a flat
`creationFee` (paid as `msg.value`, bounded by an immutable `feeCap`, owner
settable) and forwards it to `feeRecipient`.

## Test

```
forge test
```

Coverage: single/multi-staker pro-rata accrual, mid-period stake/withdraw
checkpointing, claim/exit, notify (fresh rate, leftover fold, solvency revert,
zero-rate guard), duration and recover guards, a factory suite, and a stateful
invariant asserting `sum(earned) + paid <= funded` and
`totalSupply == sum(balances)`.

## License

MIT
