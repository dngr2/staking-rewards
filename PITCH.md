# Pitch

**A Synthetix staking pool whose safety properties are enforced in code, not
just documented.**

Point stakers at an LP (or any ERC20) and pay them in your reward token,
streamed smoothly over a fixed window. The accrual math is the battle-tested
Synthetix accumulator — O(1) per action, no per-staker loops, no reward drift.
What sets this apart is what the contract *refuses* to do:

- **It can never distribute more than you funded.** `notifyRewardAmount` rejects
  any rate the pool cannot cover from its actual balance. A stateful invariant
  proves `sum(earned) + paid <= funded` across random action sequences.
- **It can never trap a staker.** Pausing blocks new deposits only —
  `withdraw`, `getReward` and `exit` are never pausable, so users can always
  leave with principal and rewards.
- **It can never over-credit or short-change accrual.** Every path checkpoints
  rewards *before* touching a balance, so stake, top-up, and mid-period exit all
  settle to the exact pro-rata share of stake × time.
- **It closes the fund-then-notify race.** `notifyRewardAmountFrom` pulls the
  reward tokens and notifies atomically, so a stream can only be backed by
  tokens actually moved — not by balance that was transiently present.
- **It can never sweep principal.** `recoverERC20` reverts on the staking token
  and caps reward recovery at the unallocated surplus; a matching view returns
  that exact cap.

Deploy isolated pools on demand through a factory that takes a bounded flat
creation fee routed to your treasury.

47 passing tests including three stateful invariants. Clean-room, MIT,
Foundry-built. Unaudited — get an independent review before production use.
