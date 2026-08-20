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

## Deep dive (v2): hardening + pause, pull-funding, surplus view

A second pass reviewed every line for real issues (checkpoint-before-balance
ordering on all paths incl. `recoverERC20`, rate-truncation dust, the
leftover-fold math on mid-period extension, `1e18` precision for low-decimal
tokens, zero-supply gaps, recover escape, reentrancy, first-staker griefing).
**No genuine bug was found** — the solvency accounting is sound: `accountedRewards`
is a per-interval over-estimate of the sum of per-user accrual (global `mulDiv`
floor ≥ sum of per-user floors), so `reservedRewards` never under-covers what is
owed and `recoverERC20` stays conservative; the balance-based notify check counts
leftover correctly (computed from the remaining stream, not raw balance) so
mid-period extension cannot overpay.

Changes made:

- **`pause()` / `unpause()`** (owner) — emergency stop that blocks `stake` only.
  `withdraw`, `getReward` and `exit` are never pausable, so stakers can always
  retrieve principal and rewards.
- **`notifyRewardAmountFrom(reward)`** — funds and notifies in one call, pulling
  the reward tokens via `transferFrom`. Closes the fund-then-notify race where a
  plain `notifyRewardAmount` could pass its balance check against tokens that were
  only transiently present. Atomic: an under-funded caller reverts at the transfer
  with no state change.
- **`recoverableRewardSurplus()`** view — the exact reward-token amount the owner
  may sweep with `recoverERC20`, folding in accrual streamed since the last
  checkpoint so a cold read never overstates the free surplus.

Gas: `updateReward` now caches its storage reads (one SLOAD each) and reuses the
accrual delta for the global accounting, the stored accumulator and the account
settlement. Median `stake` 72,215 → 68,068; median `getReward` 66,776 → 60,336.

Tests: 35 → 47. New coverage for pause (blocks stake, allows exit, owner-gated,
unpause restores), the pulling notify (pull/accrue/only-owner/atomic-revert), and
the surplus view (matches the recover cap, folds live accrual, zero when fully
reserved). The invariant handler gained a `notifyFrom` action so `sum(earned) +
paid <= funded` covers the new funding path. Mutation-checked: breaking the
solvency require or the reward accumulator each fails a test.

## License

MIT
