# GETSLedger test suite

Foundry tests for `../GETSLedger.sol`, compiled as the notebook compiles it (solc 0.8.24, via_ir,
optimizer runs 200, EVM shanghai).

## Running

From the `contracts/` folder (first install forge-std: `forge install foundry-rs/forge-std --no-git`):

```bash
forge test                                     # everything (about 30 seconds)
forge test --no-match-contract ChainReplayTest # without the full-run replay (a few seconds)
```

Expected result: 143 tests passed, 0 failed.

## Files

| File | What it tests |
|---|---|
| `GETSFixture.sol` | Shared set-up: the notebook's companies, flow rules and devices (same keys and addresses), plus signing, Merkle and event helpers. |
| `GETSLedger.t.sol` | One contract per rule: every rejection reason and the order of the checks, range and timeliness, matching (ratio, exact tolerance, all arrival orders), counterparty binding, closing incomplete groups, resolutions, rule snapshots, the registry, deactivation, Merkle commitments, signatures and replay protection. |
| `Schedules.t.sol` | Upload schedules and missing periods (`setSchedule`, `closePeriod`, `resolveMissing`), and auditor flags (`auditFlag`). |
| `Regressions.t.sol` | Properties earlier versions of the contract did not meet, found in review. |
| `NotebookVectors.t.sol` | Commitments and proofs computed by the notebook's own Python functions equal the contract's. |
| `ChainReplay.t.sol` | Replays every transaction of the notebook's run and checks each outcome, the final state of every record and the missing-period flags. |
| `fixtures/make_fixtures.py` | Rebuilds the two JSON fixtures from `../output/GETS_ledger_data.json` (run `forge build` first; add `--force` to replace existing fixtures). |

Note for editing: with via_ir, `block.timestamp` and `block.chainid` may be cached across `vm.warp` and
`vm.chainId`, so the tests read `vm.getBlockTimestamp()` and `vm.getChainId()` instead.
