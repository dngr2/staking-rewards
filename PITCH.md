# Pitch

**Launch a liquidity-mining program in one transaction.**

Point stakers at an LP (or any ERC20) and pay them in your reward token,
streamed smoothly over a fixed window. The math is the battle-tested Synthetix
accumulator — O(1) per action, no per-staker loops, no reward drift.

- **Solvency-checked by construction.** `notifyRewardAmount` refuses any rate the
  pool cannot cover from its actual balance. The contract can never promise or
  pay more reward than was funded.
- **Correct accrual under any timing.** Rewards are checkpointed before every
  balance change, so staking, topping up, or exiting mid-period all settle to
  the exact pro-rata share of stake x time.
- **Extend without disruption.** Top up a live program and the leftover folds
  into a new rate — no reset, no lost rewards.
- **Factory-deployed.** Spin up isolated pools on demand; the factory takes a
  bounded flat creation fee routed to your treasury.

Clean-room, MIT, Foundry-tested down to a stateful solvency invariant.
