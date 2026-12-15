# GETS simulation

Code, smart contract and data behind the online appendix of the GETS (Greenhouse gas Emissions Tracking System) demonstration: a simulated year (2023) of a 16-company electric-vehicle value chain whose registered devices report to a permissioned ledger, and the life-cycle assessment built from the accepted records.

## Contents

| Path | What it is |
|---|---|
| `GETS_simulation.ipynb` | The simulation: generates the year's device readings, runs them through a local Anvil chain, reads the accepted records back, computes the GREET-based life-cycle emissions and writes `output/`. |
| `GETS_sepolia_deploy.ipynb` | Deploys the same contract to the Sepolia test network and sends the 37 showcase transactions. |
| `contracts/` | `GETSLedger.sol` and its Foundry test suite (143 tests, including a replay of all 5,933 transactions). |
| `output/GETS_online_appendix.html` | The interactive online appendix. Open it in a browser; it works offline. |
| `output/GETS_ledger_data.json` | Full export of the local chain: every record, transaction, decoded input and event. |
| `output/GREET_factors.csv` | Every emission factor used, with the GREET 2025 cells it comes from. |
| `output/GETS_exhibits.xlsx` | The tables of the appendix as a workbook. |
| `output/sepolia/` | The Sepolia deployment record and the compiler standard-input JSON used to verify the source on Etherscan. |
| `templates/` | HTML template and hashing script for the interactive appendix. |

## Running it

1. `pip install -r requirements.txt` (tested with Python 3.13) and install Foundry (`curl -L https://foundry.paradigm.xyz | bash && foundryup`).
2. Download the GREET 2025 Rev1 models from Argonne National Laboratory (R&D GREET1 and GREET2) and place them in the project folder as `R&D_GREET1_2025_Rev1_defaultUSmix.xlsm` and `R&D_GREET2_2025_Rev1_EV300_NMC811_20261109.xlsm`. GREET1 is used with the default U.S. mix. The GREET2 workbook is Argonne's 300-mile electric vehicle with the cathode changed to NMC811, then recalculated and saved in Excel (target year 2025, AR6 GWP100). The workbooks are not redistributed here; `output/GREET_factors.csv` lists every factor and the cells it comes from.
3. Run `GETS_simulation.ipynb` from top to bottom. The last section (figure screenshots) is optional and needs Google Chrome.
4. For the contract tests: `cd contracts && forge install foundry-rs/forge-std@v1.17.0 --no-git && forge test`.
5. `GETS_sepolia_deploy.ipynb` reads `RPC_URL` and `ETHERSCAN_API_KEY` from the environment (or `~/.gets_sepolia.env`). No keys are stored in this repository; the device keys in the data are the simulation's own.

## Deployed contract

`0xE22d9cB1d1262C50f7157c95DCBBA939D272e55A` on Sepolia, source verified on Etherscan.

## License

Code and data: MIT (see `LICENSE`). The GREET models and their data belong to Argonne National Laboratory.
