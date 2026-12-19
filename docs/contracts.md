# Smart contracts

The shop's limits live on chain, in a contract the agent cannot change. These are the contracts
in `contracts/` (Solidity 0.8.37, Arc Foundry).

## How the contracts fit together

<figure class="diagram" markdown>
![How the contracts fit together: factories deploy one ShopPayables, ShopEarn and ShopFunding per owner; solid arrows move USDC from the owner to a supplier, a vault or Gateway; dashed arrows only deploy or read; JournalAnchor and DecisionVerifier never touch USDC](assets/diagrams/contracts-overview.svg#only-light "How the contracts fit together")
![How the contracts fit together: factories deploy one ShopPayables, ShopEarn and ShopFunding per owner; solid arrows move USDC from the owner to a supplier, a vault or Gateway; dashed arrows only deploy or read; JournalAnchor and DecisionVerifier never touch USDC](assets/diagrams/contracts-overview-dark.svg#only-dark "How the contracts fit together")
</figure>

Solid arrows move USDC. Dashed arrows only deploy a contract or read data.

No contract keeps a balance. Each one that moves USDC sends it on in the same call:

| Contract | Moves USDC | Where it ends |
|---|---|---|
| `ShopPayables` | `pay`: `transferFrom(owner, payee, amount)` | The supplier's wallet |
| `ShopEarn` | `park`: takes it from the owner and deposits it in the vault | Vault shares in the owner's wallet |
| `ShopEarn` | `unpark`, `unparkAll`: the vault pays out | The owner's wallet |
| `ShopFunding` | `fund`: takes it from the owner and calls Gateway's `depositFor` | The owner's Gateway balance |
| Factories, `JournalAnchor`, `DecisionVerifier` | Never | |

Each of them takes USDC only through the allowance the owner gave it. Revoking that allowance
stops every `pay`, `park` and `fund` at once.

## Deployed on Arc Testnet

The server installed with `deploy/install.sh` automatically discovers `ShopPayables` and
`ShopEarn` contracts on Arc, and `ShopFunding` on Base Sepolia and Ethereum Sepolia. It submits
their sources to [Sourcify](https://repo.sourcify.dev) and requires an exact creation and runtime
match. A contract counts as verified once Sourcify confirms that match. The worker then asks each
chain's Blockscout explorer once to import it; an explorer error never keeps a contract pending.
No extra signature, fee or action is required from the owner.

Verification happens in the background after 12 blocks. The first run also scans older
creations of the configured factories in bounded ranges; catching up can take several rounds.
The worker uses the original verified factory compilation, not today's source files, and
keeps its compilation, discovery cursor and pending jobs across restarts. Errors are retried
with backoff. Verification delays do not stop the dashboard or the agent.

Old event ranges can use the explorer's paginated index when public nodes have pruned history;
the last 1,000 blocks use the node to avoid advancing past events not indexed yet. If neither
source can serve a range, its cursor stays pending. Provider range limits are reduced rather
than skipping blocks.

The explorers asked to import are Arc's explorer, Base Sepolia Blockscout and Ethereum Sepolia
Blockscout. Sourcify may also forward results to other explorers; an explorer, Etherscan or
Basescan listing is not guaranteed by this worker. Third-party vaults, USDC and contracts from previous
factories are outside its discovery scope. See [server operations](server.md#contract-verification)
for status and troubleshooting.

| Contract | Address |
|---|---|
| `ShopPayablesFactory` | [`0x408437370fb854A9A8efA8c52da4279f4e020f44`](https://explorer.testnet.arc.io/address/0x408437370fb854A9A8efA8c52da4279f4e020f44) (source verified on [Sourcify](https://repo.sourcify.dev/5042002/0x408437370fb854A9A8efA8c52da4279f4e020f44)) |
| `ShopEarnFactory` | [`0x8E3cFae72284541F7Bf04fDfC84E16E375DdCf0F`](https://explorer.testnet.arc.io/address/0x8E3cFae72284541F7Bf04fDfC84E16E375DdCf0F) (source verified on [Sourcify](https://repo.sourcify.dev/5042002/0x8E3cFae72284541F7Bf04fDfC84E16E375DdCf0F)) |
| `JournalAnchor` | [`0xCB74D820295AD75307064Ea201cCCc6097F7E4f6`](https://explorer.testnet.arc.io/address/0xCB74D820295AD75307064Ea201cCCc6097F7E4f6) (source verified on [Sourcify](https://repo.sourcify.dev/5042002/0xCB74D820295AD75307064Ea201cCCc6097F7E4f6)) |
| `DecisionVerifier` | [`0x07d3a022DD564c82f8F2D46C089D680Db009f212`](https://explorer.testnet.arc.io/address/0x07d3a022DD564c82f8F2D46C089D680Db009f212?tab=read_contract) (source verified on [Sourcify](https://repo.sourcify.dev/5042002/0x07d3a022DD564c82f8F2D46C089D680Db009f212)) |
| Morpho USDC Vault (ERC-4626, not embco's) | [`0x8f2d33b5d4b9b5f02df635ae308f7b4c9da8d2dc`](https://explorer.testnet.arc.io/address/0x8f2d33b5d4b9b5f02df635ae308f7b4c9da8d2dc) |
| EarnKit USDC Vault (ERC-4626, not embco's; deposits closed) | [`0xaabbef1d3971c710276ed41ec791bbe14cdb8e88`](https://explorer.testnet.arc.io/address/0xaabbef1d3971c710276ed41ec791bbe14cdb8e88) |
| USDC (ERC-20 interface) | `0x3600000000000000000000000000000000000000` |
| Pilot shop's agent wallet (Circle EOA, from before shops got their own gasless agent) | [`0x2309ed4a43e3b1ab4222f6938538a6c88bd27dd8`](https://explorer.testnet.arc.io/address/0x2309ed4a43e3b1ab4222f6938538a6c88bd27dd8) |

## Deployed on Arc Mainnet

An earlier version of these contracts, deployed on 2026-11-03 from the sources at commit
[`92a7689`](https://github.com/JaDi03/embco/tree/92a7689/contracts/src). The contracts changed
after that, and the current version runs only on Arc Testnet. All four are verified on Sourcify
with an exact creation and runtime match on chain 5042.

| Contract | Address |
|---|---|
| `ShopPayablesFactory` | [`0x1304d82964c44E2a8cca4D5bc27E30C83A123a50`](https://explorer.arc.io/address/0x1304d82964c44E2a8cca4D5bc27E30C83A123a50) ([Sourcify](https://repo.sourcify.dev/5042/0x1304d82964c44E2a8cca4D5bc27E30C83A123a50)) |
| `ShopEarnFactory` | [`0xcCD7ADB91bD5F2F3f5d944BB9333E65A1E5Eee46`](https://explorer.arc.io/address/0xcCD7ADB91bD5F2F3f5d944BB9333E65A1E5Eee46) ([Sourcify](https://repo.sourcify.dev/5042/0xcCD7ADB91bD5F2F3f5d944BB9333E65A1E5Eee46)) |
| `JournalAnchor` | [`0x4d8efEc867e9F46c05E8359e81dEC6C7D13c95A8`](https://explorer.arc.io/address/0x4d8efEc867e9F46c05E8359e81dEC6C7D13c95A8) ([Sourcify](https://repo.sourcify.dev/5042/0x4d8efEc867e9F46c05E8359e81dEC6C7D13c95A8)) |
| `DecisionVerifier` | [`0x69e31Af302Ee222204AA78099D39a2956F5C95d6`](https://explorer.arc.io/address/0x69e31Af302Ee222204AA78099D39a2956F5C95d6?tab=read_contract) ([Sourcify](https://repo.sourcify.dev/5042/0x69e31Af302Ee222204AA78099D39a2956F5C95d6)) |
| USDC (ERC-20 interface) | `0x3600000000000000000000000000000000000000` |

## Who can do what

<figure class="diagram" markdown>
![Who can call what on the shop contract: only the owner sets limits, approves payees, changes the agent and unpauses; the agent pays within the limits; either can pause](assets/diagrams/who-can-do-what.svg#only-light "Who can do what")
![Who can call what on the shop contract: only the owner sets limits, approves payees, changes the agent and unpauses; the agent pays within the limits; either can pause](assets/diagrams/who-can-do-what-dark.svg#only-dark "Who can do what")
</figure>

The owner can also call `pay`, and the limits do not apply to the owner. Every other caller is
refused with `NotAuthorized`.

## How a payment is accepted

<figure class="diagram" markdown>
![How the contract accepts a payment: it checks the inputs, that the invoice was not paid, and who is calling; for the agent it also checks the pause, the approved payee, the per-payment limit and the weekly cap; then it marks the invoice paid and moves USDC from the owner](assets/diagrams/how-a-payment-is-accepted.svg#only-light "How a payment is accepted")
![How the contract accepts a payment: it checks the inputs, that the invoice was not paid, and who is calling; for the agent it also checks the pause, the approved payee, the per-payment limit and the weekly cap; then it marks the invoice paid and moves USDC from the owner](assets/diagrams/how-a-payment-is-accepted-dark.svg#only-dark "How a payment is accepted")
</figure>

Each `invoiceRef` is a unique reference for the invoice (the contract documents a hash of its ERP
name as one example), so it can be paid once and matched to its invoice. The agent pays each
reference once, and only if nobody paid it before. The owner also pays each reference once, and can
still pay one the agent already used, unless it repeats the agent's exact supplier and amount. The transfer uses `transferFrom`: the money stays in the owner's wallet until the call
succeeds, and revoking the USDC allowance stops every payment.

## Limits

- `maxPerPayment` is greater than zero and no more than `weeklyCap`.
- The weekly window starts when the shop is created and runs in seven-day blocks.
- The blocks are fixed, not rolling: the agent can use a full `weeklyCap` at the end of one block
  and another at the start of the next, so up to twice `weeklyCap` can leave within a few minutes.
  Choose `weeklyCap` with that in mind.
- Only the owner changes limits. Every change emits `LimitsChanged`.

## Events

| Event | Emitted when |
|---|---|
| `Paid` | An invoice is paid, with its reference, payee, amount and caller |
| `LimitsChanged` | The owner changes the per-payment or weekly limit |
| `AgentChanged` | The owner sets the agent's address |
| `PayeeSet` | The owner approves or removes a supplier wallet |
| `Paused` / `Unpaused` | The agent or owner pauses; only the owner resumes |

The dashboard reads these events from the chain to show suppliers and payments.

## ShopEarn: idle USDC in vaults

Each owner creates one ShopEarn from `ShopEarnFactory`, approves the vaults the agent may use and
sets a per-park limit and a weekly cap.

| Who | Can do | Cannot do |
|---|---|---|
| Agent | `park`: move the owner's USDC into an approved vault, within the per-park limit and the weekly cap; `unpark` / `unparkAll`: bring it back from an approved vault to the owner's wallet at any time; pause | Use a vault the owner did not approve, change a limit, send USDC or shares anywhere but the owner |
| Owner | Everything the agent can, with no limit and with any USDC vault; approve vaults, set the limits and the agent; resume | Transfer ownership |

Neither USDC nor vault shares stay in ShopEarn: `park` deposits with the owner as the receiver, so
the shares go to the owner's wallet, and `unpark` redeems them back to the owner. Taking money back
does not use the weekly cap, so the agent can always recall funds from an approved vault to pay a
bill. Every call names the worst price it accepts: `park(vault, assets, minShares)`,
`unpark(vault, assets, maxShares)` and `unparkAll(vault, minAssets)`. If the vault gives fewer
shares, burns more, or pays the owner less USDC than that, the call reverts with `Slippage`. The
agent sets each bound 0.5% from what the vault quotes just before the call. Every move emits
`Parked`, with the USDC deposited, or `Unparked`, with the USDC the owner really received; the
dashboard reads them for its Earn card.

## JournalAnchor: the journal, checkable by anyone

After money moves, and at least once a day, the agent writes the Merkle root (RFC 9162) of its
journal and how many entries it covers.

| Who | Can do | Cannot do |
|---|---|---|
| The agent the shop contract names | `anchor(shop, root, size, consistency)`, with a size larger than its own last anchor by at most `MAX_GROWTH` (10,000) entries, and the RFC 9162 consistency proof from that anchor | Change or remove an anchor, anchor a smaller journal, anchor a journal that does not start with the one it already anchored |
| Anyone | Read `latest`, `count`, `anchorAt` and `anchoredBy` for any shop | Anchor for a shop that does not name them as its agent |

The contract has no owner. Each agent's anchors form one chain: every anchor after the first
proves on Arc that its journal starts with the entries of the one before, so within a chain
anchored entries can never be rewritten, only followed by new ones. When the owner names a new
agent, its first anchor starts a new chain with no proof, of at most `MAX_GROWTH` entries.
`anchoredBy` and the `Anchored` event show on Arc which agent wrote each anchor and so where a chain
starts. While `MAX_GROWTH` or more entries wait, the agent anchors the next `MAX_GROWTH` at every
check; the rest follows the usual schedule. If Arc refuses the journal because it no longer starts
with the agent's earlier anchors, the owner sees it in the activity feed once a day; naming a new
agent starts a new chain. `embco verify` recomputes the
root from a copy of the journal and compares it with every anchor: a changed, removed or reordered
entry gives a different root.

## DecisionVerifier: one decision, checked by Arc

| Who | Can do | Cannot do |
|---|---|---|
| Anyone | `verify(proof)`: a decision's `MANIFEST` entry, its audit path and its anchor, as one value | Change anything: it has no owner, no state and no write function |

`verify` hashes the entry as the journal does, follows the RFC 9162 audit path and compares the
root with the anchor the shop's agent wrote in `JournalAnchor`. Only if it matches does it read the
decision out of the entry and return it, with the shop's `owner()`. The entry is read at fixed
places, never as general JSON, and free text arrives as hex, so a record of any other shape is
refused. See [Audit the agent](audit.md#4-prove-one-decision).

## ShopFunding: the owner's USDC on other chains

| Chain | `ShopFundingFactory` |
|---|---|
| Base Sepolia | [`0x69e31Af302Ee222204AA78099D39a2956F5C95d6`](https://sepolia.basescan.org/address/0x69e31Af302Ee222204AA78099D39a2956F5C95d6) |
| Ethereum Sepolia | [`0x69e31Af302Ee222204AA78099D39a2956F5C95d6`](https://sepolia.etherscan.io/address/0x69e31Af302Ee222204AA78099D39a2956F5C95d6) |

Both factories are verified on Sourcify for each chain
([Base Sepolia](https://repo.sourcify.dev/84532/0x69e31Af302Ee222204AA78099D39a2956F5C95d6),
[Ethereum Sepolia](https://repo.sourcify.dev/11155111/0x69e31Af302Ee222204AA78099D39a2956F5C95d6)).

`ShopFunding` is the same idea on a source chain of the owner's Unified Balance (Circle
Gateway). Each owner creates one from `ShopFundingFactory` on that chain and approves it, the way
they approve the shop contract on Arc.

| Who | Can do | Cannot do |
|---|---|---|
| Agent | `fund(amount)`: take that much of the owner's USDC and deposit it into the owner's own Gateway balance, within a per-move and a weekly cap; pause | Send it anywhere else, change a limit, resume after a pause |
| Owner | Everything the agent can, with no limit; set the limits and the agent; resume | Transfer ownership |

The money never stays in the contract: `fund` takes it from the owner's wallet and calls
Gateway's `depositFor(usdc, owner, amount)` in the same transaction, so the deposit always belongs
to the owner. From there the agent, which the owner authorizes as a delegate in Gateway, brings it
to the owner's wallet on Arc. Unit and fuzz tests, plus a fork test against Base Sepolia's real
GatewayWallet and USDC.

## How the contracts are tested

`contracts/test/` has unit tests, fuzz tests (1,000 runs each) and an invariant suite for
`ShopPayables` (256 runs of 200 random calls by the owner, the agent and a stranger). They check
what each caller may do, the per-payment and weekly limits, that each invoice is paid once, and
contracts that call back in the middle of a move: a token, a vault or a Gateway that tries to
re-enter is refused. They also check vaults that take or pay less than asked, the RFC 9162 proofs
on trees of many sizes, and manifests that are cut short, malformed or altered. Fork tests run the
contracts against Arc Testnet's real USDC and Morpho vault, and Base Sepolia's real Gateway.

Mutation testing checks the tests themselves. It changes the contract code one small edit at a
time (a `>=` turned into `>`, a condition negated, a `-` turned into `+`) and runs the whole suite
against each changed copy. A mutant is killed when at least one test fails. These are the results
for the code on `main` on 2026-12-18:

| Contract | Mutants | Killed | Survived | Did not compile | Score |
|---|---|---|---|---|---|
| `ShopPayables` | 182 | 161 | 10 | 11 | 94% |
| `ShopPayablesFactory` | 7 | 5 | 1 | 1 | 83% |
| `ShopEarn` | 238 | 220 | 15 | 3 | 94% |
| `ShopEarnFactory` | 6 | 4 | 1 | 1 | 80% |
| `ShopFunding` | 136 | 124 | 7 | 5 | 95% |
| `ShopFundingFactory` | 14 | 9 | 2 | 3 | 82% |
| `JournalAnchor` | 300 | 273 | 17 | 10 | 94% |
| `DecisionVerifier` | 701 | 611 | 67 | 23 | 90% |
| **All** | **1,584** | **1,407** | **120** | **57** | **92%** |

The score is killed / (killed + survived); mutants that do not compile are left out. Each of the
120 survivors was read by hand, and none changes what the contract does. Most are one of these:

- A comparison that cannot differ on an unsigned number: `amount == 0` turned into `amount <= 0`.
- A loop counter written another way: `k++` into `++k`, or `k < n` into `k != n` when `k` grows by
  one.
- Arithmetic on bits that never overlap: `48 + digit` into `48 | digit`, for a digit from 0 to 9.
- `a || b` into `a != b` when `a` and `b` are never true together.
- A length check moved by one byte, where the next check refuses the same text anyway.
- `spent >= weeklyCap` into `spent > weeklyCap` before `weeklyCap - spent`: both give 0 at the cap.

To run it from the repository (it needs Foundry's own `forge` 1.9.0, installed with `foundryup`;
`arc-forge` has no `--mutate`):

```bash
cd contracts
forge test --mutate src/*.sol --no-match-path '*Fork*' --mutation-jobs 4 --mutation-timeout 900
```

Mutation testing shows that the tests notice small changes to the code. It does not prove that the
contracts are free of bugs, and it does not replace an external audit.
