# Olympix Submission: embco smart contracts

## 1. Summary

- **Project:** embco (payables agent for ERPNext, paying suppliers in USDC on Arc)
- **Date:** 2026-12-07
- **Review level:** max (Critical, High, Medium, Low), plus Slither static analysis and Foundry unit tests. Two review rounds: one before the fixes, one after.
- **Solidity compiler version:** 0.8.37 (pinned in `contracts/foundry.toml`; every source file now declares `pragma solidity 0.8.37;`)
- **Scope:** the 8 production contracts in `contracts/src/`. Tests, mocks, deploy scripts and `lib/` dependencies were excluded.
- **Note:** this is a best-effort review against an internal rule set. It does not replace the Olympix audit.

### Reviewed files

| File | SHA-256 before the review | SHA-256 after the fixes |
|---|---|---|
| `contracts/src/DecisionVerifier.sol` | `dd216d83c56ca02c59033e8b5be8c93a198dca4d6dc0273508071943d65979fe` | `91bbc95f62b2bd9e26441c91ff7f572758d09a8ca74c4326b8fd9e4526b20cf1` |
| `contracts/src/JournalAnchor.sol` | `dc9a3a81f0d06d8d7f89c1558c528cb6492f7cdb6b319a3a4f943ce2a590f98a` | `0107b197f8ff15734b5f7ddbf3b990770c9938e4ef8677e02961b4a49eae7029` |
| `contracts/src/ShopEarn.sol` | `6d57e8cb5d492ccd0d275fb9727fc38ed918ab792162778121b041f1c8691358` | `a06480cd9abd76fff13adf896cf22ebb2df2c9cc4ae949ef0f33ab17306326c2` |
| `contracts/src/ShopEarnFactory.sol` | `469b4c68c6771f89d14a73a1b0bedfd63c683c06acdcaf5bae76f6eef8979ffb` | `a7f2a73e6d41e36a2fd2abdf162af04997182e6d4e26916ad4d92e13effc9bb9` |
| `contracts/src/ShopFunding.sol` | `2a44414bab5243b9d7e3dfc3933d3eb5099488f0cccddb07dc06a238476c5e97` | `ec2dea71046411d54b32b170f1ef0e124bf8120d3ac43a89edb7a8495bae0405` |
| `contracts/src/ShopFundingFactory.sol` | `b56208f312fccd54c68da0e50023c3882846392afb7b277ddc13231df71235e2` | `501b5aedb44e7e8004a330c46c9d446cbcf32babb4da8f1d61641f333fa0fef6` |
| `contracts/src/ShopPayables.sol` | `e95214c78f0fb5e055377726292f3ce71d64df4d46e41b5d4a3a21b618bf0daf` | `2b55b1a68e950e196918540ea5f951cdcfae8c3e1d80e06bcdf2bb54c583be17` |
| `contracts/src/ShopPayablesFactory.sol` | `b2a26f704cf0449b6ac01ec47f7a8cbb1062554f44f575bbb9a025969d2acb46` | `73e2ac98f9c2cdbbc6e32f92de42cf484e21fac711a71b47fbb627ce23511d44` |

`JournalAnchor.sol` and `ShopPayables.sol` changed only in the pragma line.

### Behavior changes made by the fixes

1. `ShopEarn.park` now reverts with `VaultDidNotSpendAll(vault)` when the vault leaves any of the approved USDC unspent (F-01). Fully conforming ERC-4626 vaults are unaffected.
2. `ShopFunding.fund` now reverts with `GatewayDidNotSpendAll()` when Gateway `depositFor` leaves any of the approved USDC unspent (F-08). A conforming Gateway is unaffected.
3. `ShopPayablesFactory`, `ShopEarnFactory`, `ShopFundingFactory` and `DecisionVerifier` constructors now revert with `InvalidAddress()` on a zero-address dependency (F-05). Deploy scripts already pass real addresses.
4. `DecisionVerifier` now treats a manifest containing a raw control byte (below 0x20) inside a value as "not a decision manifest" (F-07). Canonical manifests never contain one.
5. The compiler pragma is pinned from `^0.8.24` to `0.8.37` (F-10). All eight files now compile to different bytecode, so previously deployed addresses do not match this source. The changes need a redeploy.

Test files changed: new `contracts/test/OlympixReview.t.sol`, and one line in `contracts/test/DecisionVerifier.t.sol` (the `Reader` harness now passes non-zero dummy addresses, because F-05 rejects zero). No other files were created or changed, apart from this document.

## 2. Findings

Line numbers refer to the files as reviewed, before the fixes. Severity for Slither rows is Slither's own impact rating.

| ID | Severity | Source | Title | File and line | Status | Fix or reason |
|---|---|---|---|---|---|---|
| F-01 | High | Review | Vault approval can stay partly unspent after `park`, stranding USDC in ShopEarn with a live allowance | `ShopEarn.sol` L82-85 | Fixed | `park` reverts `VaultDidNotSpendAll` if any allowance remains after the deposit, so nothing is stranded and no approval stays live. |
| F-02 | High | Review | Agent can anchor `size = type(uint64).max` and permanently block all later anchors for that shop, even after the owner replaces the agent | `JournalAnchor.sol` L31-36 | Open | Any fix (growth bound, consistency proof, owner-authorized epoch rollover) changes intended behavior. Needs your decision. |
| F-03 | Medium | Review | Anchors only require a larger size; an unrelated root is accepted, so "journal can only grow" is not enforced onchain | `JournalAnchor.sol` L34-36 | Open | Enforcing it needs an RFC 9162 consistency proof, which changes the interface and design. Needs your decision. |
| F-04 | Medium | Review | No slippage bounds on `park`, `unpark`, `unparkAll`; a manipulated vault rate is accepted | `ShopEarn.sol` L70-85, L90-97, L102-110 | Open | Adding `minShares` / `maxShares` / `minAssets` parameters changes the function signatures. Needs your decision. |
| F-05 | Medium | Review | Immutable dependencies accept zero addresses in the three factories and DecisionVerifier | `DecisionVerifier.sol` L59-61; `ShopEarnFactory.sol` L23-24; `ShopFundingFactory.sol` L24-26; `ShopPayablesFactory.sol` L21-22 | Fixed | Constructors revert `InvalidAddress()` on zero addresses. A code-existence check was not added. |
| F-06 | Low | Review | `DecisionVerifier._fromFactory` scans the owner's whole shop list, so verification gas grows with the number of shops | `DecisionVerifier.sol` L107-114 | Open | A constant-time check needs a new factory mapping, and the already deployed factory cannot be changed. Needs your decision. |
| F-07 | Low | Review | Manifest reader accepts raw control bytes inside values, so a non-canonical manifest can verify | `DecisionVerifier.sol` L204-219 | Fixed | `_until` rejects any unescaped byte below 0x20. |
| F-08 | Low | Review | Same stale-approval pattern as F-01 in `ShopFunding.fund`: Gateway allowance can stay live if `depositFor` spends less | `ShopFunding.sol` L78-80 | Fixed | `fund` reverts `GatewayDidNotSpendAll` if any allowance remains. Found during triage, not reported by the first-round reviewers. |
| F-09 | Low | Review | Weekly cap uses fixed weeks, so an agent can spend up to 2x the cap within seconds across a week boundary | `ShopPayables.sol` L102-103, `ShopEarn.sol` L140-141, `ShopFunding.sol` L102-103 | Accepted risk | Fixed windows are the documented design; the per-payment cap and the owner's pause still apply. A rolling window would change behavior. |
| F-10 | Informational | Review | Floating pragma `^0.8.24` while the project builds with 0.8.37 | all 8 files, L2 | Fixed | Pragma pinned to `0.8.37`. |
| F-11 | High | Slither | `arbitrary-send-erc20`: `transferFrom` from `owner()` in `ShopPayables.pay` | `ShopPayables.sol` L71 | False positive | Source is the contract's fixed owner, who has approved this contract; only the owner or the agent (limits, approved payees) can call. Covered by regression tests. |
| F-12 | High | Slither | `arbitrary-send-erc20` in `ShopFunding.fund` | `ShopFunding.sol` L78 | False positive | Same reason as F-11; funds only go to the owner's Gateway balance. |
| F-13 | High | Slither | `arbitrary-send-erc20` in `ShopEarn.park` | `ShopEarn.sol` L81 | False positive | Same reason as F-11; shares go to the owner. |
| F-14 | High | Slither | `reentrancy-balance` in `ShopEarn.unparkAll` | `ShopEarn.sol` L102-108 | False positive | The function is `nonReentrant`; the returned `assets` is not a stale balance. Tests confirm re-entry reverts. |
| F-15 | High | Slither | `uninitialized-state` for `JournalAnchor._anchors` | `JournalAnchor.sol` L24 | False positive | A mapping needs no initialization; it is filled by `push`. |
| F-16 | Medium | Slither | `incorrect-equality` (`shares == 0`, `assets == 0`) in `unparkAll` | `ShopEarn.sol` L107, L109 | False positive | These are zero-amount guards, not balance equality checks. |
| F-17 | Medium | Slither | `uninitialized-local`: `digits` in `DecisionVerifier._str` | `DecisionVerifier.sol` L298 | Fixed | Explicitly initialized to 0. No behavior change. |
| F-18 | Informational | Slither | `missing-inheritance`: `ShopPayablesFactory` does not inherit `IShopFactory` | `ShopPayablesFactory.sol` L11 | Accepted risk | Inheriting would couple the factory to the verifier's file with no security benefit. |
| F-19 | Informational | Slither | `too-many-digits` in both factories' `predict` | `ShopEarnFactory.sol` L38-46; `ShopFundingFactory.sol` L40-49 | False positive | Triggered by `creationCode`, not by a numeric literal. |

Round 2 (after the fixes): both reviewers reported no new or regressed findings. Slither re-run: 10 results, all F-11 to F-16, F-18 and F-19 (no new ones); F-17 no longer appears.

## 3. Tests

**Command run** (from `contracts/`):

```
forge test --no-match-path '*Fork*'
```

Focused run of the new file: `forge test --match-path test/OlympixReview.t.sol`.

**Result:** 140 passed, 0 failed, 0 skipped (12 suites). Before this review the same command ran 72 tests; all of them still pass.

**Fork tests were not verified.** With the stock `forge` here, `ArcForkTest` and `EarnForkTest` fail and `GatewayForkTest` is skipped. `ArcForkTest` fails inside Arc's blocklist precompile (`isBlocklisted`, `StackUnderflow`), which stock `forge` does not provide; the repository says to run these with `arc-forge --network arc`, which is not installed in this environment. `EarnForkTest` fails with a bare `Revert` and was not diagnosed. I did not compare against the original source, so I cannot say the failure is unrelated to the fixes.

**Test files**

| File | Tests | Notes |
|---|---|---|
| `contracts/test/OlympixReview.t.sol` (new) | 68 passed, 0 failed | Six suites: Earn, Funding, Payables, Constructor, Anchor, Verifier. 14 are fuzz tests (1000 runs each). |
| `contracts/test/DecisionVerifier.t.sol` | existing tests pass | One-line harness change for F-05. |
| `ShopPayables.t.sol`, `ShopPayablesInvariant.t.sol`, `ShopEarn.t.sol`, `ShopFunding.t.sol`, `JournalAnchor.t.sol` | existing tests pass | Unchanged. |

**Finding coverage** (all in `OlympixReview.t.sol`)

| Finding | Tests |
|---|---|
| F-01 | `test_F01_partialSpendVaultReverts_whenAgentParks`, `..._whenOwnerParks`, `test_F01_vaultThatSpendsNothingReverts`, `testFuzz_F01_anyPartialSpendReverts`, `test_F01_conformingVaultStillParks_leavesNoAllowanceOrBalance`, `testFuzz_F01_conformingVaultAlwaysLeavesZero` |
| F-02 (open, behavior pinned) | `test_F02_agentCanExhaustSizeSpace_openFinding`, `testFuzz_F02_afterExhaustionNoSizeCanBeAnchored_openFinding` |
| F-03 (open, behavior pinned) | `test_F03_unrelatedRootWithLargerSizeAccepted_openFinding`, `testFuzz_F03_anyRootWithLargerSizeAccepted_openFinding` |
| F-04 (open, behavior pinned) | `test_F04_parkWithoutSlippageBound_openFinding`, `test_F04_unparkAllWithoutSlippageBound_openFinding`, `test_F04_unparkWithoutSlippageBound_openFinding` |
| F-05 | `test_F05_payablesFactoryRejectsZeroUsdc`, `test_F05_earnFactoryRejectsZeroUsdc`, `test_F05_fundingFactoryRejectsZeroUsdcOrZeroGateway`, `test_F05_decisionVerifierRejectsZeroAnchorOrZeroFactory`, `test_F05_shopsRejectZeroUsdcAndFundingRejectsZeroGateway` |
| F-06 (open, behavior pinned) | `test_F06_fromFactoryScansTheWholeShopList_openFinding` (300 shops: 392,414 gas for the first, 438,480 for the last, 261,414 for a lone shop) |
| F-07 | `test_F07_validManifestsStillParse`, `test_F07_controlByteInAnyPlainValueIsRefused`, `test_F07_spaceIsNotAControlByteAndIsStillAllowed`, `test_F07_newlineInEachNamedFieldIsRefused`, `testFuzz_F07_controlByteInsertedAnywhereInAValueIsRefused`, `testFuzz_F07_controlByteAtAnyPositionOfARealManifestIsRefused`, `test_F07_newlineAtEveryPositionOfARealManifestIsRefused`, `test_F07_anchoredManifestWithControlByteIsNotReadByVerify` |
| F-08 | `test_F08_partialGatewayReverts_whenAgentFunds`, `..._whenOwnerFunds`, `test_F08_gatewayThatTakesNothingReverts`, `testFuzz_F08_anyPartialSpendReverts`, `test_F08_conformingGatewayWorks_allowanceAndBalanceAreZero`, `testFuzz_F08_conformingGatewayAlwaysLeavesZero` |
| F-09 (accepted risk, behavior pinned) | `test_F09_weeklyCapWindowBoundary_acceptedRisk` (ShopPayables), `..._acceptedRisk_park` (ShopEarn), `..._acceptedRisk_fund` (ShopFunding) |
| F-10 | Covered by compiling and running the whole suite under the pinned pragma. |
| F-11 | `test_F11_strangerCannotPay_evenToAnApprovedPayee`, `testFuzz_F11_anyOtherCallerCannotPay`, `testFuzz_F11_agentCannotPayAnUnapprovedPayee`, `test_F11_agentCannotPayItselfOrBeMadeAPayee`, `test_F11_agentCannotPayWithoutTheOwnersUsdcApproval`, `test_F11_agentIsHeldToLimitsAndPause`, `testFuzz_F11_usdcOnlyMovesFromTheOwnerToTheApprovedPayee`, `test_F11_theOwnerHasToSignLargePaymentsThemselves` |
| F-12 | `test_F12_strangerCannotFund`, `testFuzz_F12_anyOtherCallerCannotFund`, `test_F12_agentCannotFundWithoutTheOwnersUsdcApproval`, `test_F12_agentIsHeldToLimitsAndPause`, `test_F12_theOnlyDestinationIsTheOwnersGatewayBalance` |
| F-13 | `test_F13_strangerCannotPark`, `testFuzz_F13_anyOtherCallerCannotParkOrUnpark`, `test_F13_agentCannotParkIntoUnapprovedVault`, `test_F13_agentIsHeldToLimitsAndPause`, `test_F13_agentCannotParkWithoutTheOwnersUsdcApproval`, `test_F13_sharesAndUsdcOnlyEverGoToTheOwnerAndVault`, `test_F13_ownerCannotBeRobbedByAWrongAssetVault` |
| F-14 | `test_F14_unparkAllCannotBeReentered_byUnparkAll`, `..._byUnpark`, `..._byPark`, `test_F14_unparkCannotBeReentered_byEveryEntry`, `test_F14_parkCannotBeReentered_byEveryEntry`, `test_F14_controlWithoutCallbackSucceeds`, `test_F14_controlVaultAsAgentIsAuthorisedWithoutCallback` |
| F-15 | Exercised by every anchor test in `JournalAnchor.t.sol` and `OlympixAnchorTest`. |
| F-16 | Exercised by the `unparkAll` tests (F-04, F-14). |
| F-17 | `test_F17_answerRendersSevenRecords`, `test_F17_answerRendersDigitsForOneAndTensAndHundreds`, `test_F17_answerRendersALargeCount`, `testFuzz_F17_answerRendersAnyCount`, `test_F17_zeroRecordsIsNotAManifest` |
| F-18, F-19 | No behavior to test (informational / false positive). |

## 4. Open items

**Open (not fixed)**

| ID | Risk in plain language | What you need to decide |
|---|---|---|
| F-02 | A compromised or buggy agent can submit one fake "huge" journal size, after which that shop can never anchor again. Replacing the agent does not help. Past anchors stay valid, but the audit trail stops growing for that shop. | Whether to add a per-anchor growth limit, a consistency proof, or an owner-triggered reset. Each changes `JournalAnchor` behavior and needs a redeploy and a matching change in the agent's anchoring code. |
| F-03 | The contract comment says the journal "can only grow", but the contract only checks that the number increases. A compromised agent could anchor a rewritten history with a larger size, and `DecisionVerifier` would accept proofs under either root. | Either enforce an RFC 9162 consistency proof onchain (design change), or keep the current check and reword the documentation to say that anchors are independent snapshots. |
| F-04 | With an owner-approved vault whose exchange rate can be manipulated, a park or unpark could execute at a bad rate, and the contract would accept it. The owner chooses which vaults to approve. | Whether to add minimum-shares / maximum-shares / minimum-assets parameters. That changes the function signatures, the agent's tool calls and the dashboard. |
| F-06 | For an owner with a very large number of shops, verifying a decision costs more gas and could eventually fail. At 300 shops it still works (about 438k gas). | Whether to accept this, or add a lookup mapping to a new factory version and a new verifier. The deployed factory cannot be changed. |

**Accepted risk (decision recorded, please confirm)**

| ID | Risk in plain language | Decision |
|---|---|---|
| F-09 | The weekly cap resets on fixed week boundaries, so an agent can spend the full cap just before a boundary and the full cap again just after it, up to 2x the cap in a short span. The per-payment cap, approved payees and the pause still apply. | Confirm this fixed-window design is intended, or ask for a rolling window (a behavior change). |
| F-18 | `ShopPayablesFactory` does not formally declare that it implements the verifier's `IShopFactory` interface. It works the same. | Confirm that you accept this. |

**Other things to do before submitting**

- **Fork tests not run.** The Arc and Morpho fork tests and the Circle Gateway fork test did not run here. The fixes for F-01 and F-08 add new reverts on the real vault and the real Gateway paths. Run `arc-forge test --network arc` with `ARC_TESTNET_RPC_URL` set before submitting.
- **Redeploy.** The pinned pragma and the fixes change the bytecode, so existing deployments no longer match this source.
- **Review limits.** The review is source-based. The reviewers could not confirm Circle Gateway's deployed `depositFor` behavior.

## 5. Audit Provenance

**Round 1 (before the fixes)**

| Subagent | Dispatched | Files audited | Corpus rules cited |
|---|---|---|---|
| solidity-auditor | yes | 13 | approve-then-call-must-reset-residual-allowance, documentation-vs-implementation-beyond-parameters, insufficient-constructor-parameter-validation, unbounded-gas-consumption-in-arraylist-operations, incomplete-data-format-validation-in-parser-functions |

| Subagent | Dispatched | Files audited | Corpus rules cited |
|---|---|---|---|
| functional-auditor | yes | 21 | — |

**Round 2 (after the fixes)**

| Subagent | Dispatched | Files audited | Corpus rules cited |
|---|---|---|---|
| solidity-auditor | yes | 13 | none |

| Subagent | Dispatched | Files audited | Corpus rules cited |
|---|---|---|---|
| functional-auditor | yes | 16 | — |
