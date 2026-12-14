// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {GETSFixture} from "./GETSFixture.sol";

/// @notice The contract and the notebook use the same leaf, node and commitment rules.
///         test/fixtures/merkle_vectors.json is written by make_fixtures.py with the notebook's own functions
///         (section 4) from real records in output/explorer_data.json (n = 3, 4, 5, 12, 25, 96) and from the
///         first one or two readings of a pallet shipment (n = 1, 2).
contract NotebookVectorsTest is GETSFixture {
    string internal vectors;

    function setUp() public override {
        super.setUp();
        vectors = vm.readFile("test/fixtures/merkle_vectors.json");
    }

    function _case(uint256 idx, uint256 n) internal {
        string memory p = string.concat(".cases[", vm.toString(idx), "]");
        assertEq(vm.parseJsonUint(vectors, string.concat(p, ".n")), n, "fixture order");
        string[] memory lines = vm.parseJsonStringArray(vectors, string.concat(p, ".leaves"));
        bytes32 expected = vm.parseJsonBytes32(vectors, string.concat(p, ".commitment"));
        assertEq(lines.length, n);

        bytes32[] memory leaves = new bytes32[](n);
        for (uint256 i = 0; i < n; i++) leaves[i] = leafHash(bytes(lines[i]));
        assertEq(commitment(leaves), expected, "Solidity commitment == notebook commitment");

        Upload memory u = _up("EVC/LC-01", address(0), bytes32(n), 2_000_000_000);
        u.nReadings = uint32(n);
        u.merkleRoot = expected;
        uint256 id = _send("EVC/LC-01", u);
        Upload memory w = _copy(u);
        w.refId = bytes32(n + 1000);
        w.nReadings = uint32(n + 1);
        uint256 wrongN = _send("EVC/LC-01", w);

        for (uint256 i = 0; i < n; i++) {
            bytes32[] memory proof = n == 1
                ? new bytes32[](0)
                : vm.parseJsonBytes32Array(vectors, string.concat(p, ".proofs[", vm.toString(i), "]"));
            bytes32[] memory mine = proofFor(leaves, i);
            assertEq(proof.length, mine.length, "proof length");
            for (uint256 k = 0; k < proof.length; k++) assertEq(proof[k], mine[k], "proof element");
            assertTrue(ledger.verifyReading(id, bytes(lines[i]), proof), string.concat("notebook proof for reading ", vm.toString(i)));
            assertFalse(ledger.verifyReading(wrongN, bytes(lines[i]), proof), "same commitment with a wrong n");
        }
    }

    function test_NotebookVectors_n1() public { _case(0, 1); }
    function test_NotebookVectors_n2() public { _case(1, 2); }
    function test_NotebookVectors_n3_MillWeighbridge() public { _case(2, 3); }
    function test_NotebookVectors_n4_PackLine() public { _case(3, 4); }
    function test_NotebookVectors_n5_PackLine() public { _case(4, 5); }
    function test_NotebookVectors_n12_PalletShipment() public { _case(5, 12); }
    function test_NotebookVectors_n25_SubMeterRegisters() public { _case(6, 25); }
    function test_NotebookVectors_n96_RevenueMeterIntervals() public { _case(7, 96); }
}
