# GETS simulation v11 (9 Nov 2026): what changed against v10

README.md describes v10 and is unchanged. This file lists what v11 changes. New files: `GETS_simulation_v11.ipynb` (+ `_run.ipynb`),
`templates/online_appendix_template_v11.html`, `output_v11/`, `contracts_v11/`.

* **Battery.** The pack is still GREET's 888 lb (402.8 kg). Its inside is a simulation assumption built on GREET `Battery_Sum` H179:H198: the cell materials
  (rows 179-192, 70.6%) are in 8 modules of 35.5 kg, and the steel, stainless steel, thermal system and electronics (rows 193-198) are the 118.5 kg enclosure.
  v10 had 8 x 61.2 kg modules, which exceeded the pack and gave an enclosure of -86.8 kg. Module-shipment ranges follow the module mass. Table 2 does not change.
* **Battery capacity (77.41 kWh).** It is GREET's capacity (`Car` D108), a specification, not a mass. Device `EVC/BA-01` is now the pack end-of-line tester
  (kWh per pack); evidence category "Specification tested by one party; no check and no emission factor".
* **Check wording.** "All 29 inputs read back from the chain equal the values the generator was given" holds by construction; it tests the processing and
  tracing, not the accuracy of the inputs.
* **Events.** Table OA8 and the timeline show the activity date and the day the record reached the chain. Record 5001 (the 8 Nov upload, sent 13 Nov) belongs to
  the 8 Nov event, not to the August gateway outage (records 3720 and 3721).
* **Controls.** The motor-footprint multiplier is computed (x54, 53.9 kg per motor), not typed.
* **Scope.** Section 12b-2 splits the manufacturing column (673.17 kg CO2e) by the GHG Protocol: Scope 1 313.02 (plant natural gas combustion 307.99, paint-shop solvent
  carbon 5.02), Scope 2 231.17 (generation of the plant's electricity), Scope 3 128.98 (paint made by a supplier 33.37, Category 1; upstream fuels and
  transmission losses 95.61, Category 3). GREET cells: electricity `GREET1_Import_Export` B (feedstock) and C (fuel) 324:328 with the loss factor `Electric` D101
  (4.86%); natural gas upstream B230:B234 against the `Vehi_ADR` heating column. Scope 3 is 29,848.0 of 30,392.2 kg (98.2%); use stage 66.7% of Scope 3;
  omitted by use-only reporting 33.3% (9,953.3 kg per vehicle). Table 3's Scope 1 and 2 is 544.19.
* **Unchanged:** Table 2 (all cells), 5,934 transactions, 5,736 records, 4 rejected uploads, 22 auditor flags, 65 devices, the contract, and the Sepolia deployment.
  664 transactions have new hashes (module weighing, capacity tester, one EPD record, the LCA parameter record).
* **Tests.** `contracts_v11/` has the fixtures rebuilt from this run; `forge test`: 143 tests passed, including the replay of all 5,933 transactions.
