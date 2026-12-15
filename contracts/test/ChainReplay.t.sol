// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test, Vm} from "forge-std/Test.sol";
import {GETSLedger} from "gets/GETSLedger.sol";

/// @notice Replays the notebook's whole run against the contract compiled here.
///         test/fixtures/chain_replay.json (written by make_fixtures.py from output/GETS_ledger_data.json) holds
///         every transaction after the deployment: block time, sender and calldata, with the outcome the
///         notebook observed. The contract is deployed at the notebook's address on the notebook's chain id,
///         so the device signatures in the calldata are checked exactly as they were on Anvil.
contract ChainReplayTest is Test {
    string internal fx;
    GETSLedger internal ledger;
    bytes32 internal constant REJECTED_TOPIC = keccak256("SubmissionRejected(address,address,address,bytes32,string)");

    function setUp() public {
        fx = vm.readFile("test/fixtures/chain_replay.json");
        address where = vm.parseJsonAddress(fx, ".contract");
        address deployer = vm.parseJsonAddress(fx, ".deployer");
        vm.chainId(vm.parseJsonUint(fx, ".chainId"));
        deployCodeTo("GETSLedger.sol:GETSLedger", where);
        vm.store(where, bytes32(uint256(0)), bytes32(uint256(uint160(deployer))));   // slot 0: admin
        ledger = GETSLedger(where);
        assertEq(ledger.admin(), deployer);
    }

    function test_Replay_EveryNotebookTransactionGivesTheSameOutcome() public {
        uint256[] memory t = vm.parseJsonUintArray(fx, ".t");
        address[] memory frm = vm.parseJsonAddressArray(fx, ".frm");
        bytes[] memory data = vm.parseJsonBytesArray(fx, ".data");
        uint256[] memory expectId = vm.parseJsonUintArray(fx, ".expectId");
        string[] memory expectReason = vm.parseJsonStringArray(fx, ".expectReason");
        address[] memory expectSigner = vm.parseJsonAddressArray(fx, ".expectSigner");
        uint256 accepted;
        uint256 rejected;
        for (uint256 i = 0; i < data.length; i++) {
            vm.warp(t[i]);
            vm.recordLogs();
            vm.prank(frm[i]);
            (bool ok, bytes memory ret) = address(ledger).call(data[i]);
            assertTrue(ok, string.concat("transaction ", vm.toString(i), " reverted"));
            if (bytes4(data[i]) != GETSLedger.submit.selector) continue;
            uint256 id = abi.decode(ret, (uint256));
            assertEq(id, expectId[i], string.concat("record id of transaction ", vm.toString(i)));
            Vm.Log[] memory logs = vm.getRecordedLogs();
            if (bytes(expectReason[i]).length == 0) {
                accepted++;
                continue;
            }
            rejected++;
            bool found;
            for (uint256 k = 0; k < logs.length; k++) {
                if (logs[k].topics[0] != REJECTED_TOPIC) continue;
                (address signer,, string memory reason) = abi.decode(logs[k].data, (address, bytes32, string));
                assertEq(reason, expectReason[i]);
                assertEq(signer, expectSigner[i]);
                found = true;
            }
            assertTrue(found, "rejection event");
        }
        assertEq(accepted, vm.parseJsonUint(fx, ".expectAccepted"));
        assertEq(rejected, vm.parseJsonUint(fx, ".expectRejected"));

        uint256[] memory st = vm.parseJsonUintArray(fx, ".recStatus");
        uint256[] memory canon = vm.parseJsonUintArray(fx, ".recCanon");
        uint256[] memory raw = vm.parseJsonUintArray(fx, ".recRaw");
        bytes32[] memory root = vm.parseJsonBytes32Array(fx, ".recRoot");
        uint256[] memory n = vm.parseJsonUintArray(fx, ".recN");
        uint256[] memory res = vm.parseJsonUintArray(fx, ".recResolved");
        assertEq(ledger.recordCount(), st.length);
        for (uint256 i = 0; i < st.length; i++) {
            GETSLedger.Record memory r = ledger.getRecord(i + 1);
            assertEq(r.status, st[i], string.concat("status of record ", vm.toString(i + 1)));
            assertEq(r.canonMilli, canon[i]);
            assertEq(r.rawMicro, raw[i]);
            assertEq(r.merkleRoot, root[i]);
            assertEq(r.nReadings, n[i]);
            assertEq(ledger.resolvedValue(i + 1), res[i]);
        }

        // scheduled periods flagged missing (1) and resolved (2)
        address[] memory missDev = vm.parseJsonAddressArray(fx, ".missDev");
        uint256[] memory missPe = vm.parseJsonUintArray(fx, ".missPe");
        uint256[] memory missState = vm.parseJsonUintArray(fx, ".missState");
        assertGt(missDev.length, 0, "the run flags missing periods");
        for (uint256 i = 0; i < missDev.length; i++) {
            assertEq(uint256(ledger.missing(missDev[i], uint64(missPe[i]))), missState[i], "missing-period state");
        }

        // every reading of the sample records verifies on the replayed chain
        string memory mv = vm.readFile("test/fixtures/merkle_vectors.json");
        for (uint256 c = 0; c < 8; c++) {
            string memory p = string.concat(".cases[", vm.toString(c), "]");
            uint256 rid = vm.parseJsonUint(mv, string.concat(p, ".recordId"));
            if (rid == 0) continue;
            string[] memory lines = vm.parseJsonStringArray(mv, string.concat(p, ".leaves"));
            for (uint256 i = 0; i < lines.length; i++) {
                bytes32[] memory proof = vm.parseJsonBytes32Array(mv, string.concat(p, ".proofs[", vm.toString(i), "]"));
                assertTrue(ledger.verifyReading(rid, bytes(lines[i]), proof));
            }
        }
    }
}
