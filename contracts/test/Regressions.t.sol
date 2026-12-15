// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {GETSFixture} from "./GETSFixture.sol";

/// @notice Properties that earlier versions of the contract did not meet, found in review and fixed.
///         Each test asserts the property, so it guards against a regression.
contract RegressionTest is GETSFixture {
    /// The same BOL number from two mills must not collide at the buyer's scale: the duplicate key includes
    /// the counterparty, so EVC/TS-01 can record both trucks and each match group settles on its own.
    function test_Regression_SameBolIdFromTwoMills_OneBuyerScaleRecordsBoth() public {
        uint256 a = _send("MILL-A/WB-01", EVC, "BOL-0001", 23_150_000);
        uint256 b = _send("MILL-B/WB-01", EVC, "BOL-0001", 21_000_000);
        _send("EVC/TS-01", MILL_A, "BOL-0001", 46_300e6);
        Upload memory second = _up("EVC/TS-01", MILL_B, "BOL-0001", 46_297e6);
        Dev memory ts = dev("EVC/TS-01");
        uint256 id = _call(EVC, second, _sign(ts.key, _digest(ledger, second)));
        assertGt(id, 0, "EVC's scale must be able to record Mill B's truck with the same BOL number");
        assertEq(status(a), ACCEPTED | MATCHED);
        assertEq(status(b), ACCEPTED | MATCHED);
    }

    /// Every rejection event carries the recovered signer, including UNAUTHORIZED_SENDER (the 7 Feb outsider
    /// upload in the demonstration).
    function test_Regression_UnauthorizedSenderEventCarriesRecoveredSigner() public {
        uint256 outsiderDeviceKey = uint256(keccak256("GETS-demo-device:outsider-device"));
        Upload memory u = _up("EVC/TS-01", MILL_A, "BOL-MA-2023-9999", 41_820e6);
        Rejection memory rj = _reject(OUTSIDER, u, _sign(outsiderDeviceKey, _digest(ledger, u)));
        assertEq(rj.reason, "UNAUTHORIZED_SENDER");
        assertEq(rj.signer, vm.addr(outsiderDeviceKey), "recovered signer");
    }

    /// The ratio test is exact: receipt x 1e4 is compared with supply x ratio, with no rounding first.
    /// TEST_RATIO: ratio 9,800, tolerance 100 bps; supply 1,001 -> expected 980.98.
    function test_Regression_RatioToleranceIsExact_InsideIsMatched() public {
        // receipt 990: |990 - 980.98| / 990 = 91.1 bps <= 100 -> MATCHED
        uint256 s = _send("R/SUP-01", EVC, "IN", 1_001 * 1000);
        _send("R/RCV-01", UTIL_U, "IN", 990 * 1000);
        assertEq(status(s) & (MATCHED | MISMATCH), MATCHED);
    }

    function test_Regression_RatioToleranceIsExact_OutsideIsMismatched() public {
        // receipt 971: |980.98 - 971| / 980.98 = 101.7 bps > 100 -> MISMATCH
        uint256 s = _send("R/SUP-01", EVC, "OUT", 1_001 * 1000);
        _send("R/RCV-01", UTIL_U, "OUT", 971 * 1000);
        assertEq(status(s) & (MATCHED | MISMATCH), MISMATCH);
    }

    /// A resolution must anchor evidence: resolve() rejects an empty evidence hash.
    function test_Regression_ResolveRequiresAnEvidenceHash() public {
        uint256 id = _send("DLR-D/RS-01", EVC, "LOAD-R", 11e6);    // range flag
        vm.prank(AUDITOR);
        vm.expectRevert(bytes("GETS: no evidence"));
        ledger.resolve(id, 10_000, bytes32(0), "no evidence");
    }
}
