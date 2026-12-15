// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

// GETSLedger test suite (Foundry). Settings follow the notebook's compile: solc 0.8.24, via_ir, optimizer
// runs 200, EVM shanghai; the Foundry build gives the same runtime bytecode as the notebook's (metadata aside).
//
//   forge test                                      # everything
//   forge test --no-match-contract ChainReplayTest  # without the full-run replay (faster)
//
// Files:
//   GETSFixture.sol        companies, rules and devices as in the notebook; signing, Merkle and event helpers
//   GETSLedger.t.sol       one contract per rule: rejections and their order, range and lag, matching,
//                          counterparty binding, completeness (match groups and upload schedules), auditor
//                          flags, resolutions, rule snapshot, registry, deactivation, commitments, signatures
//   Regressions.t.sol      properties earlier versions of the contract did not meet (found in review)
//   NotebookVectors.t.sol  commitments and proofs computed by the notebook's own Python functions
//   ChainReplay.t.sol      the notebook's whole run replayed, outcome by outcome
//   fixtures/make_fixtures.py  rebuilds the two JSON fixtures from output/explorer_data.json
//
// Note for editing: with via_ir, block.timestamp and block.chainid may be cached across vm.warp / vm.chainId,
// so the tests read vm.getBlockTimestamp() and vm.getChainId() instead.

import {Vm} from "forge-std/Test.sol";
import {GETSLedger} from "gets/GETSLedger.sol";
import {GETSFixture} from "./GETSFixture.sol";

// =====================================================================================================
// Rule 1: source verification, and every rejection reason
// =====================================================================================================
contract SourceVerificationTest is GETSFixture {
    function test_Accept_ValidUploadStoresRecordAndEmits() public {
        Upload memory u = _up("EVC/LC-01", address(0), "DAY-2023-09-11", 2_491_900_000);
        Dev memory d = dev("EVC/LC-01");
        bytes memory sig = _sign(d.key, _digest(ledger, u));
        vm.expectEmit(true, true, true, true, address(ledger));
        emit GETSLedger.RecordAccepted(1, u.device, BATTERY_PACK, u.refId, address(0), 2_491_900_000, u.merkleRoot);
        uint256 id = _call(EVC, u, sig);
        assertEq(id, 1);
        GETSLedger.Record memory r = ledger.getRecord(id);
        assertEq(r.device, u.device);
        assertEq(r.counterparty, address(0));
        assertEq(r.flow, BATTERY_PACK);
        assertEq(uint8(r.side), CONSUMPTION);
        assertEq(r.refId, u.refId);
        assertEq(r.periodEnd, u.periodEnd);
        assertEq(r.submittedAt, uint64(vm.getBlockTimestamp()));
        assertEq(r.rawMicro, u.rawMicro);
        assertEq(r.canonMilli, 2_491_900_000);    // 2,491.9 kg = 2,491,900 g, x 1e3
        assertEq(r.nReadings, 1);
        assertEq(r.merkleRoot, u.merkleRoot);
        assertEq(r.status, ACCEPTED);
        assertTrue(ledger.submitted(subKey(u)));
    }

    function test_Reject_UnauthorizedSender_UnregisteredAccount() public {
        Upload memory u = _up("EVC/TS-01", MILL_A, "BOL-MA-2023-9999", 41_820e6);
        bytes memory sig = _sign(dev("EVC/TS-01").key, _digest(ledger, u));
        assertEq(_rejectReason(OUTSIDER, u, sig), "UNAUTHORIZED_SENDER");
    }

    function test_Reject_UnauthorizedSender_Auditor() public {
        Upload memory u = _up("EVC/TS-01", MILL_A, "BOL-1", 41_820e6);
        bytes memory sig = _sign(dev("EVC/TS-01").key, _digest(ledger, u));
        assertEq(_rejectReason(AUDITOR, u, sig), "UNAUTHORIZED_SENDER");
    }

    function test_Reject_UnauthorizedSender_Admin() public {
        Upload memory u = _up("EVC/TS-01", MILL_A, "BOL-1", 41_820e6);
        bytes memory sig = _sign(dev("EVC/TS-01").key, _digest(ledger, u));
        assertEq(_rejectReason(ADMIN, u, sig), "UNAUTHORIZED_SENDER");
    }

    function test_Reject_UnauthorizedSender_DeactivatedCompany() public {
        ledger.deactivateCompany(EVC);
        Upload memory u = _up("EVC/TS-01", MILL_A, "BOL-1", 41_820e6);
        bytes memory sig = _sign(dev("EVC/TS-01").key, _digest(ledger, u));
        assertEq(_rejectReason(EVC, u, sig), "UNAUTHORIZED_SENDER");
    }

    function test_Reject_UnregisteredDevice_RecordsRecoveredSigner() public {
        // the replacement paint-shop meter before the operator registers it (12 Sep in the demo)
        Dev memory d = dev("EVC/SM-02B");
        Upload memory u = _up("EVC/SM-02B", UTIL_U, "DAY-2023-09-12", 19_573_590_000);
        Rejection memory rj = _reject(EVC, u, _sign(d.key, _digest(ledger, u)));
        assertEq(rj.reason, "UNREGISTERED_DEVICE");
        assertEq(rj.signer, d.addr, "the event carries the recovered signer");
    }

    function test_Reject_UnregisteredDevice_Deactivated() public {
        ledger.deactivateDevice(dev("EVC/SM-02").addr);
        Upload memory u = _up("EVC/SM-02", UTIL_U, "DAY-2023-09-12", 19_573_590_000);
        assertEq(_rejectReason(EVC, u, _sign(dev("EVC/SM-02").key, _digest(ledger, u))), "UNREGISTERED_DEVICE");
    }

    function test_Reject_InvalidSignature_ValueAlteredAfterSigning_ThenGenuineResendAccepted() public {
        // 17 Oct in the demo: the gateway lowers the value by 3% after the load cell signed it
        Dev memory d = dev("EVC/LC-01");
        Upload memory genuine = _up("EVC/LC-01", address(0), "DAY-2023-10-17", 3_115_000_000);
        bytes memory sig = _sign(d.key, _digest(ledger, genuine));
        Upload memory altered = _copy(genuine);
        altered.rawMicro = 3_021_550_000;
        Rejection memory rj = _reject(EVC, altered, sig);
        assertEq(rj.reason, "INVALID_SIGNATURE");
        assertTrue(rj.signer != d.addr && rj.signer != address(0), "recovered signer is some other address");
        assertEq(rj.signer, ecrecover(ethSigned(_digest(ledger, altered)), uint8(sig[64]), bytes32(_slice(sig, 0)), bytes32(_slice(sig, 32))));
        // the rejection did not consume the day: the genuine upload still goes through
        uint256 id = _call(EVC, genuine, sig);
        assertEq(id, 1);
        assertEq(ledger.getRecord(id).rawMicro, 3_115_000_000);
    }

    function test_Reject_InvalidSignature_EveryFieldIsSigned() public {
        Dev memory d = dev("UTIL/RM-01");
        Upload memory u = _up("UTIL/RM-01", EVC, "DAY-2023-09-11", 100_000_000);
        bytes memory sig = _sign(d.key, _digest(ledger, u));
        for (uint256 f = 0; f < 6; f++) {
            Upload memory x = _up("UTIL/RM-01", EVC, "DAY-2023-09-11", 100_000_000);
            if (f == 0) x.counterparty = DEALER_D;
            if (f == 1) x.refId = "DAY-2023-09-10";
            if (f == 2) x.periodEnd -= 1;
            if (f == 3) x.rawMicro += 1;
            if (f == 4) x.nReadings = 96;
            if (f == 5) x.merkleRoot = keccak256("other");
            assertEq(_rejectReason(UTIL_U, x, sig), "INVALID_SIGNATURE");
        }
        assertGt(_call(UTIL_U, u, sig), 0);
    }

    function test_Reject_InvalidSignature_KeyOfAnotherRegisteredDevice() public {
        Upload memory u = _up("EVC/SM-01", UTIL_U, "DAY-2023-09-11", 25_000e6);
        Rejection memory rj = _reject(EVC, u, _sign(dev("EVC/SM-03").key, _digest(ledger, u)));
        assertEq(rj.reason, "INVALID_SIGNATURE");
        assertEq(rj.signer, dev("EVC/SM-03").addr);
    }

    function test_Reject_InvalidSignature_MalformedSignatures() public {
        Upload memory u = _up("EVC/SM-01", UTIL_U, "DAY-2023-09-11", 25_000e6);
        bytes memory good = _sign(dev("EVC/SM-01").key, _digest(ledger, u));
        bytes[] memory bad = new bytes[](6);
        bad[0] = "";
        bad[1] = _slice2(good, 0, 64);                           // 64 bytes (compact form not accepted)
        bad[2] = abi.encodePacked(good, bytes1(0x00));           // 66 bytes
        bad[3] = new bytes(65);                                  // all zero
        bad[4] = _withV(good, 29);                               // v outside {27, 28}
        bad[5] = _withV(good, 2);                                // v = 2 -> 29 after the +27 shift
        for (uint256 i = 0; i < bad.length; i++) {
            Rejection memory rj = _reject(EVC, u, bad[i]);
            assertEq(rj.reason, "INVALID_SIGNATURE");
            assertEq(rj.signer, address(0));
        }
    }

    function test_Accept_SignatureWithVZeroOrOne() public {
        // v in {0, 1} is the same signature as v in {27, 28}; the contract normalizes it
        Upload memory u = _up("EVC/SM-01", UTIL_U, "DAY-2023-09-11", 25_000e6);
        bytes memory sig = _sign(dev("EVC/SM-01").key, _digest(ledger, u));
        assertGt(_call(EVC, u, _withV(sig, uint8(sig[64]) - 27)), 0);
    }

    function test_Reject_NotDeviceOwner() public {
        // Mill B forwards a reading genuinely signed by Mill A's weighbridge
        Upload memory u = _up("MILL-A/WB-01", EVC, "BOL-MA-2023-0001", 23_150_000);
        Rejection memory rj = _reject(MILL_B, u, _sign(dev("MILL-A/WB-01").key, _digest(ledger, u)));
        assertEq(rj.reason, "NOT_DEVICE_OWNER");
        assertEq(rj.signer, dev("MILL-A/WB-01").addr);
    }

    function test_Reject_FuturePeriod_Boundary() public {
        Dev memory d = dev("EVC/LC-01");
        Upload memory u = _up("EVC/LC-01", address(0), "DAY-A", 2_000_000_000);
        u.periodEnd = uint64(vm.getBlockTimestamp()) + CLOCK_SKEW + 1;
        assertEq(_rejectReason(EVC, u, _sign(d.key, _digest(ledger, u))), "FUTURE_PERIOD");
        u.periodEnd = uint64(vm.getBlockTimestamp()) + CLOCK_SKEW;     // exactly one hour ahead: allowed
        assertGt(_call(EVC, u, _sign(d.key, _digest(ledger, u))), 0);
    }

    function test_Reject_Duplicate_SameDeviceSameRef() public {
        Dev memory d = dev("EVC/LC-01");
        _send("EVC/LC-01", address(0), "DAY-2023-08-22", 2_491_900_000);
        // the gateway resends the same day (25 Aug in the demo), even with a different value or period
        Upload memory again = _up("EVC/LC-01", address(0), "DAY-2023-08-22", 2_491_900_000);
        assertEq(_rejectReason(EVC, again, _sign(d.key, _digest(ledger, again))), "DUPLICATE");
        again.rawMicro = 1;
        again.periodEnd -= 1 days;
        assertEq(_rejectReason(EVC, again, _sign(d.key, _digest(ledger, again))), "DUPLICATE");
        assertEq(ledger.recordCount(), 1);
    }

    function test_Accept_SameRefFromDifferentDevicesIsNotDuplicate() public {
        _send("EVC/SM-01", UTIL_U, "DAY-2023-09-11", 25_000e6);
        _send("EVC/SM-03", UTIL_U, "DAY-2023-09-11", 20_000e6);
        _send("EVC/LC-01", address(0), "DAY-2023-09-11", 2_000_000_000);
        assertEq(ledger.recordCount(), 3);
    }

    function test_Reject_BadCounterparty_InternalFlowNamesACompany() public {
        Upload memory u = _up("EVC/LC-01", CELL_C, "DAY-1", 2_000_000_000);
        assertEq(_rejectReason(EVC, u, _sign(dev("EVC/LC-01").key, _digest(ledger, u))), "BAD_COUNTERPARTY");
    }

    function test_Reject_BadCounterparty_SupplyOrReceiptWithoutCounterparty() public {
        Upload memory s = _up("MILL-A/WB-01", address(0), "BOL-1", 23_150_000);
        assertEq(_rejectReason(MILL_A, s, _sign(dev("MILL-A/WB-01").key, _digest(ledger, s))), "BAD_COUNTERPARTY");
        Upload memory r = _up("EVC/TS-01", address(0), "BOL-1", 41_820e6);
        assertEq(_rejectReason(EVC, r, _sign(dev("EVC/TS-01").key, _digest(ledger, r))), "BAD_COUNTERPARTY");
    }

    function test_Reject_BadCounterparty_SelfAuditorOrUnregistered() public {
        address[3] memory cps = [MILL_A, AUDITOR, OUTSIDER];
        for (uint256 i = 0; i < cps.length; i++) {
            Upload memory u = _up("MILL-A/WB-01", cps[i], "BOL-1", 23_150_000);
            assertEq(_rejectReason(MILL_A, u, _sign(dev("MILL-A/WB-01").key, _digest(ledger, u))), "BAD_COUNTERPARTY");
        }
    }

    function test_Reject_MatchSettled_AfterMatch() public {
        _send("MILL-A/WB-01", EVC, "BOL-MA-1", 23_150_000);
        _send("EVC/TS-01", MILL_A, "BOL-MA-1", 46_300e6);   // 46,300 lb = 23.15 short tons
        // a second weighbridge of the same mill tries to add to the settled shipment
        Upload memory u = _up("MILL-A/WB-02", EVC, "BOL-MA-1", 23_150_000);
        assertEq(_rejectReason(MILL_A, u, _sign(dev("MILL-A/WB-02").key, _digest(ledger, u))), "MATCH_SETTLED");
        Upload memory r = _up("EVC/TS-02", MILL_A, "BOL-MA-1", 46_300e6);
        assertEq(_rejectReason(EVC, r, _sign(dev("EVC/TS-02").key, _digest(ledger, r))), "MATCH_SETTLED");
        (GETSLedger.MatchState memory m, uint256[] memory ids) = matchState(key(STEEL, MILL_A, EVC, "BOL-MA-1"));
        assertEq(ids.length, 2, "settled totals are not changed by the rejected uploads");
        assertEq(m.supplyCount, 1);
        assertEq(m.receiptCount, 1);
    }

    function _withV(bytes memory sig, uint8 v) internal pure returns (bytes memory out) {
        out = _slice2(sig, 0, 65);
        out[64] = bytes1(v);
    }

    function _slice(bytes memory b, uint256 from) internal pure returns (bytes32 w) {
        assembly { w := mload(add(add(b, 32), from)) }
    }

    function _slice2(bytes memory b, uint256 from, uint256 len) internal pure returns (bytes memory out) {
        out = new bytes(len);
        for (uint256 i = 0; i < len; i++) out[i] = b[from + i];
    }
}

// =====================================================================================================
// The order of the checks: each test triggers two failures and expects the earlier reason
// =====================================================================================================
contract CheckOrderTest is GETSFixture {
    function test_Order_UnauthorizedSender_before_UnregisteredDevice() public {
        Upload memory u = _up("EVC/SM-02B", UTIL_U, "DAY-1", 1e6);    // SM-02B not registered
        assertEq(_rejectReason(OUTSIDER, u, hex"00"), "UNAUTHORIZED_SENDER");
    }

    function test_Order_UnregisteredDevice_before_InvalidSignature() public {
        Upload memory u = _up("EVC/SM-02B", UTIL_U, "DAY-1", 1e6);
        assertEq(_rejectReason(EVC, u, _sign(dev("EVC/SM-01").key, _digest(ledger, u))), "UNREGISTERED_DEVICE");
    }

    function test_Order_InvalidSignature_before_NotDeviceOwner() public {
        Upload memory u = _up("MILL-A/WB-01", EVC, "BOL-1", 23_150_000);
        assertEq(_rejectReason(MILL_B, u, _sign(dev("MILL-B/WB-01").key, _digest(ledger, u))), "INVALID_SIGNATURE");
    }

    function test_Order_NotDeviceOwner_before_FuturePeriod() public {
        Upload memory u = _up("MILL-A/WB-01", EVC, "BOL-1", 23_150_000);
        u.periodEnd = uint64(vm.getBlockTimestamp() + 2 days);
        assertEq(_rejectReason(MILL_B, u, _sign(dev("MILL-A/WB-01").key, _digest(ledger, u))), "NOT_DEVICE_OWNER");
    }

    function test_Order_FuturePeriod_before_Duplicate() public {
        _send("EVC/LC-01", address(0), "DAY-1", 2_000_000_000);
        Upload memory u = _up("EVC/LC-01", address(0), "DAY-1", 2_000_000_000);
        u.periodEnd = uint64(vm.getBlockTimestamp() + 2 days);
        assertEq(_rejectReason(EVC, u, _sign(dev("EVC/LC-01").key, _digest(ledger, u))), "FUTURE_PERIOD");
    }

    function test_Order_ResendNamingAnotherCounterpartyIsNotADuplicate() public {
        // The duplicate key includes the counterparty, so a resend of an internal-flow day that names a company
        // is a different slot: it reaches the counterparty check and is rejected there.
        _send("EVC/LC-01", address(0), "DAY-1", 2_000_000_000);
        Upload memory u = _up("EVC/LC-01", CELL_C, "DAY-1", 2_000_000_000);
        assertFalse(ledger.submitted(subKey(u)));
        assertEq(_rejectReason(EVC, u, _sign(dev("EVC/LC-01").key, _digest(ledger, u))), "BAD_COUNTERPARTY");
    }

    function test_Order_Duplicate_before_MatchSettled() public {
        _send("MILL-A/WB-01", EVC, "BOL-MA-1", 23_150_000);
        _send("EVC/TS-01", MILL_A, "BOL-MA-1", 46_300e6);
        Upload memory u = _up("MILL-A/WB-01", EVC, "BOL-MA-1", 23_150_000);
        assertEq(_rejectReason(MILL_A, u, _sign(dev("MILL-A/WB-01").key, _digest(ledger, u))), "DUPLICATE");
    }

    function test_Order_BadCounterparty_before_MatchSettled() public {
        // BAD_COUNTERPARTY is decided before a match key exists, so no settled group can be consulted:
        // a second Mill A weighbridge naming itself as buyer of a settled BOL gets BAD_COUNTERPARTY.
        _send("MILL-A/WB-01", EVC, "BOL-MA-1", 23_150_000);
        _send("EVC/TS-01", MILL_A, "BOL-MA-1", 46_300e6);
        Upload memory u = _up("MILL-A/WB-02", MILL_A, "BOL-MA-1", 23_150_000);
        assertEq(_rejectReason(MILL_A, u, _sign(dev("MILL-A/WB-02").key, _digest(ledger, u))), "BAD_COUNTERPARTY");
    }

    function test_Order_FullLadder() public {
        // One upload that fails several checks at once; each step repairs the failing condition and the next
        // reason appears, through to acceptance.
        _send("MILL-A/WB-01", EVC, "BOL-MA-7", 23_150_000);
        _send("EVC/TS-01", MILL_A, "BOL-MA-7", 46_300e6);          // group (STEEL, MILL_A, EVC, BOL-MA-7) settled
        _send("MILL-A/WB-02", EVC, "BOL-MA-6", 23_150_000);        // WB-02 has used BOL-MA-6
        Upload memory u = _up("MILL-A/WB-02", EVC, "BOL-MA-6", 23_150_000);
        u.periodEnd = uint64(vm.getBlockTimestamp() + 2 days);
        Dev memory wb2 = dev("MILL-A/WB-02");
        Dev memory other = dev("MILL-B/WB-01");

        assertEq(_rejectReason(OUTSIDER, u, _sign(other.key, _digest(ledger, u))), "UNAUTHORIZED_SENDER");
        Upload memory unreg = _copy(u);
        unreg.device = dev("EVC/SM-02B").addr;
        assertEq(_rejectReason(MILL_B, unreg, _sign(other.key, _digest(ledger, unreg))), "UNREGISTERED_DEVICE");
        assertEq(_rejectReason(MILL_B, u, _sign(other.key, _digest(ledger, u))), "INVALID_SIGNATURE");
        assertEq(_rejectReason(MILL_B, u, _sign(wb2.key, _digest(ledger, u))), "NOT_DEVICE_OWNER");
        assertEq(_rejectReason(MILL_A, u, _sign(wb2.key, _digest(ledger, u))), "FUTURE_PERIOD");
        u.periodEnd = uint64(vm.getBlockTimestamp() - 60);
        assertEq(_rejectReason(MILL_A, u, _sign(wb2.key, _digest(ledger, u))), "DUPLICATE");
        u.refId = "BOL-MA-7";
        u.counterparty = MILL_A;
        assertEq(_rejectReason(MILL_A, u, _sign(wb2.key, _digest(ledger, u))), "BAD_COUNTERPARTY");
        u.counterparty = EVC;
        assertEq(_rejectReason(MILL_A, u, _sign(wb2.key, _digest(ledger, u))), "MATCH_SETTLED");
        u.refId = "BOL-MA-8";
        assertGt(_call(MILL_A, u, _sign(wb2.key, _digest(ledger, u))), 0);
    }
}

// =====================================================================================================
// Rules 2 and 3: range and timeliness warnings
// =====================================================================================================
contract RangeAndTimelinessTest is GETSFixture {
    function test_Range_BoundsAreInclusive() public {
        // DLR-D/RS-01: 1 to 10 vehicles per car-carrier load (1,000 to 10,000 milli-vehicles)
        uint256 a = _send("DLR-D/RS-01", EVC, "LOAD-1", 1e6);
        uint256 b = _send("DLR-D/RS-01", EVC, "LOAD-2", 10e6);
        assertEq(status(a) & FLAG_RANGE, 0);
        assertEq(status(b) & FLAG_RANGE, 0);
    }

    function test_Range_OutsideBoundsIsStoredWithWarning() public {
        Dev memory d = dev("DLR-D/RS-01");
        Upload memory u = _up("DLR-D/RS-01", EVC, "LOAD-3", 11e6);
        vm.expectEmit(true, true, false, true, address(ledger));
        emit GETSLedger.RangeWarning(1, d.addr, 11_000, 1_000, 10_000);
        uint256 id = _call(DEALER_D, u, _sign(d.key, _digest(ledger, u)));
        assertEq(status(id), ACCEPTED | FLAG_RANGE);
        uint256 low = _send("DLR-D/RS-01", EVC, "LOAD-4", 999_999);    // 0.999999 vehicles -> 999 milli
        assertEq(status(low), ACCEPTED | FLAG_RANGE);
    }

    function test_Range_PaintShopCtErrorIsFlagged() public {
        // 15 Mar in the demo: a 10x CT ratio error makes the paint-shop meter read 154,090.89 kWh
        uint256 id = _send("EVC/SM-02", UTIL_U, "DAY-2023-03-15", 154_090_890_000);
        assertEq(ledger.getRecord(id).canonMilli, 154_090_890_000);
        assertTrue(status(id) & FLAG_RANGE != 0);
    }

    function test_Normalization_MatchesNotebookIntegerArithmetic() public {
        // to_canon_milli(raw_micro, unit) = raw_micro * FACTOR_E5[unit] // 10**8
        uint256 st = _send("MILL-A/WB-01", EVC, "BOL-1", 23_150_000);         // 23.15 short tons
        uint256 lb = _send("EVC/TS-01", MILL_A, "BOL-1", 46_300_000_000);     // 46,300 lb
        uint256 t = _send("MILL-B/WB-01", EVC, "BOL-2", 21_000_000);          // 21.00 tonnes
        uint256 kwh = _send("EVC/SM-01", UTIL_U, "DAY-1", 24_123_456_789);   // 24,123.456789 kWh
        assertEq(ledger.getRecord(st).canonMilli, uint256(23_150_000) * F_SHORT_TON / 1e8);
        assertEq(ledger.getRecord(st).canonMilli, 21_001_326_731);
        assertEq(ledger.getRecord(lb).canonMilli, uint256(46_300_000_000) * F_LB / 1e8);
        assertEq(ledger.getRecord(lb).canonMilli, 21_001_326_731);
        assertEq(ledger.getRecord(t).canonMilli, 21_000_000_000);
        assertEq(ledger.getRecord(kwh).canonMilli, 24_123_456_789);
    }

    function test_Late_BoundaryIsInclusive() public {
        Dev memory d = dev("EVC/GT-01");          // maxLag 24 h
        Upload memory u = _up("EVC/GT-01", DEALER_D, "LOAD-1", 5e6);
        u.periodEnd = uint64(vm.getBlockTimestamp() - 24 * H);           // exactly at the allowed lag
        uint256 onTime = _call(EVC, u, _sign(d.key, _digest(ledger, u)));
        assertEq(status(onTime) & FLAG_LATE, 0);

        Upload memory v = _up("EVC/GT-01", DEALER_D, "LOAD-2", 5e6);
        v.periodEnd = uint64(vm.getBlockTimestamp() - 24 * H - 1);
        vm.expectEmit(true, true, false, true, address(ledger));
        emit GETSLedger.LateWarning(2, d.addr, v.periodEnd, uint64(vm.getBlockTimestamp()));
        uint256 late = _call(EVC, v, _sign(d.key, _digest(ledger, v)));
        assertEq(status(late), ACCEPTED | FLAG_LATE);
    }

    function test_Late_GatewayOutageUploadsAreFlaggedAndStillMatch() public {
        // a late record still enters its match group
        uint256 s = _send("EVC/GT-01", DEALER_D, "LOAD-1", 5e6);
        vm.warp(vm.getBlockTimestamp() + 3 days);
        Upload memory r = _up("DLR-D/RS-01", EVC, "LOAD-1", 5e6);
        r.periodEnd = uint64(T0 - 60);
        uint256 rid = _call(DEALER_D, r, _sign(dev("DLR-D/RS-01").key, _digest(ledger, r)));
        assertEq(status(rid), ACCEPTED | FLAG_LATE | MATCHED);
        assertEq(status(s), ACCEPTED | MATCHED);
    }

    function test_Range_And_Late_Combine() public {
        Upload memory u = _up("DLR-D/RS-01", EVC, "LOAD-9", 12e6);
        u.periodEnd = uint64(vm.getBlockTimestamp() - 2 days);
        uint256 id = _call(DEALER_D, u, _sign(dev("DLR-D/RS-01").key, _digest(ledger, u)));
        assertEq(status(id), ACCEPTED | FLAG_RANGE | FLAG_LATE);
    }
}

// =====================================================================================================
// Rule 4: cross-party matching
// =====================================================================================================
contract MatchingTest is GETSFixture {
    // ---- 1:1 tolerance (TEST_FLOW: 50 bps, ratio 10,000, canonMilli = rawMicro / 1000)
    function _pair(bytes32 ref, uint256 supplyMilli, uint256 receiptMilli) internal returns (uint256 s, uint256 r) {
        s = _send("T/SUP-01", EVC, ref, supplyMilli * 1000);
        r = _send("T/RCV-01", MILL_A, ref, receiptMilli * 1000);
    }

    function test_Match_WithinToleranceFlagsBothRecords() public {
        bytes32 k = key(TEST_FLOW, MILL_A, EVC, "REF-1");
        uint256 s = _send("T/SUP-01", EVC, "REF-1", 1_000_000 * 1000);
        assertEq(status(s), ACCEPTED, "no verdict until both sides are in");
        vm.expectEmit(true, true, false, true, address(ledger));
        emit GETSLedger.Matched(k, TEST_FLOW, "REF-1", 1_000_000, 1_002_000, 20);
        uint256 r = _send("T/RCV-01", MILL_A, "REF-1", 1_002_000 * 1000);
        assertEq(status(s), ACCEPTED | MATCHED);
        assertEq(status(r), ACCEPTED | MATCHED);
        (GETSLedger.MatchState memory m, uint256[] memory ids) = matchState(k);
        assertTrue(m.opened && m.settled);
        assertEq(m.supplyMilli, 1_000_000);
        assertEq(m.receiptMilli, 1_002_000);
        assertEq(ids.length, 2);
    }

    function test_Match_ToleranceBoundaryIsExact_ReceiptHigh() public {
        // hi = receipt = 200,000; diff = 1,000 -> 1,000 x 10,000 == 50 x 200,000
        (uint256 s, uint256 r) = _pair("A", 199_000, 200_000);
        assertEq(status(s) & (MATCHED | MISMATCH), MATCHED);
        assertEq(status(r) & (MATCHED | MISMATCH), MATCHED);
        (s, r) = _pair("B", 198_999, 200_000);
        assertEq(status(s) & (MATCHED | MISMATCH), MISMATCH);
        assertEq(status(r) & (MATCHED | MISMATCH), MISMATCH);
    }

    function test_Match_ToleranceBoundaryIsExact_SupplyHigh() public {
        (uint256 s,) = _pair("A", 200_000, 199_000);
        assertEq(status(s) & (MATCHED | MISMATCH), MATCHED);
        (s,) = _pair("B", 200_000, 198_999);
        assertEq(status(s) & (MATCHED | MISMATCH), MISMATCH);
    }

    function test_Match_ToleranceNotRoundedDown() public {
        // round 1 finding F8: 50.99 bps used to pass a 50 bps tolerance after truncation
        // diff = 5,099, hi = 1,000,000 -> 50.99 bps
        (uint256 s,) = _pair("A", 994_901, 1_000_000);
        assertEq(status(s) & (MATCHED | MISMATCH), MISMATCH);
        _send("T/SUP-01", EVC, "B", 994_901 * 1000);
        vm.expectEmit(true, true, false, true, address(ledger));
        emit GETSLedger.Mismatch(key(TEST_FLOW, MILL_A, EVC, "B"), TEST_FLOW, "B", 994_901, 1_000_000, 51);
        _send("T/RCV-01", MILL_A, "B", 1_000_000 * 1000);
    }

    function test_Match_ZeroToleranceVehicleCounts() public {
        uint256 a = _send("EVC/GT-01", DEALER_D, "LOAD-1", 5e6);
        _send("DLR-D/RS-01", EVC, "LOAD-1", 5e6);
        assertEq(status(a), ACCEPTED | MATCHED);
        uint256 b = _send("EVC/GT-01", DEALER_D, "LOAD-2", 5e6);
        _send("DLR-D/RS-01", EVC, "LOAD-2", 4e6);
        assertEq(status(b), ACCEPTED | MISMATCH);
    }

    function test_Match_BothZeroIsMatched() public {
        (uint256 s,) = _pair("Z", 0, 0);
        assertEq(status(s) & (MATCHED | MISMATCH), MATCHED);
    }

    function testFuzz_Match_FlagAgreesWithExactRule(uint64 supplyMilli, uint64 receiptMilli) public {
        (uint256 s, uint256 r) = _pair("F", supplyMilli, receiptMilli);
        uint256 hi = supplyMilli > receiptMilli ? supplyMilli : receiptMilli;
        uint256 diff = supplyMilli > receiptMilli ? supplyMilli - receiptMilli : receiptMilli - supplyMilli;
        uint16 expected = diff * 10_000 <= 50 * hi ? MATCHED : MISMATCH;
        assertEq(status(s) & (MATCHED | MISMATCH), expected);
        assertEq(status(r) & (MATCHED | MISMATCH), expected);
    }

    function testFuzz_Match_DisplayedBpsConsistentWithFlag(uint64 supplyMilli, uint64 receiptMilli) public {
        vm.recordLogs();
        _pair("F", supplyMilli, receiptMilli);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        bytes32 matchedTopic = keccak256("Matched(bytes32,bytes32,bytes32,uint256,uint256,uint256)");
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].emitter != address(ledger) || logs[i].topics.length < 2) continue;
            bool isMatched = logs[i].topics[0] == matchedTopic;
            bool isMismatch = logs[i].topics[0] == keccak256("Mismatch(bytes32,bytes32,bytes32,uint256,uint256,uint256)");
            if (!isMatched && !isMismatch) continue;
            (,,, uint256 diffBps) = abi.decode(logs[i].data, (bytes32, uint256, uint256, uint256));
            if (isMatched) assertLe(diffBps, 50);
            else assertGt(diffBps, 50);
        }
    }

    // ---- ratio matching: electricity, 1 revenue meter vs 4 sub-meters, ratio 9,800, tolerance 100 bps
    string[5] internal ELEC = ["UTIL/RM-01", "EVC/SM-01", "EVC/SM-02", "EVC/SM-03", "EVC/SM-04"];

    function _elecUpload(uint256 who, bytes32 ref, uint256 supplyMwhMicro, uint256[4] memory subKwhMicro) internal returns (uint256) {
        if (who == 0) return _send(ELEC[0], EVC, ref, supplyMwhMicro);
        return _send(ELEC[who], UTIL_U, ref, subKwhMicro[who - 1]);
    }

    function test_Match_Electricity_AllArrivalOrders() public {
        // 100 MWh at the revenue meter; 25,000 + 30,000 + 20,000 + 23,000 = 98,000 kWh on the sub-meters
        uint256[4] memory sub = [uint256(25_000e6), 30_000e6, 20_000e6, 23_000e6];
        bytes32 ref = "DAY-2023-09-11";
        bytes32 k = key(ELECTRICITY, UTIL_U, EVC, ref);
        uint256 orders;
        for (uint256 p = 0; p < 120; p++) {
            uint256 snap = vm.snapshotState();
            uint256[5] memory order = _permutation(p);
            uint256[5] memory ids;
            for (uint256 j = 0; j < 5; j++) {
                ids[j] = _elecUpload(order[j], ref, 100e6, sub);
                (GETSLedger.MatchState memory m,) = matchState(k);
                assertEq(m.settled, j == 4, "the group settles only when all five records are in");
                if (j < 4) {
                    for (uint256 q = 0; q <= j; q++) assertEq(status(ids[q]), ACCEPTED);
                }
            }
            for (uint256 q = 0; q < 5; q++) assertEq(status(ids[q]), ACCEPTED | MATCHED);
            (GETSLedger.MatchState memory fin, uint256[] memory gids) = matchState(k);
            assertEq(fin.supplyMilli, 100_000_000_000);
            assertEq(fin.receiptMilli, 98_000_000_000);
            assertEq(fin.supplyCount, 1);
            assertEq(fin.receiptCount, 4);
            assertEq(gids.length, 5);
            orders++;
            vm.revertToState(snap);
        }
        assertEq(orders, 120);
    }

    function test_Match_Electricity_RatioBoundaryLow() public {
        // expected = 100 MWh x 0.98 = 98,000 kWh; lowest receipt inside 1% of the larger side = 97,020 kWh exactly
        assertEq(_elecDay("D1", 97_020_000_000) & (MATCHED | MISMATCH), MATCHED);
        assertEq(_elecDay("D2", 97_019_999_999) & (MATCHED | MISMATCH), MISMATCH);
    }

    function test_Match_Electricity_RatioBoundaryHigh() public {
        // receipt R is the larger side: (R - 98,000 kWh) x 10,000 <= 100 x R  ->  R <= 98,989.898989 kWh
        assertEq(_elecDay("D1", 98_989_898_989) & (MATCHED | MISMATCH), MATCHED);
        assertEq(_elecDay("D2", 98_989_898_990) & (MATCHED | MISMATCH), MISMATCH);
    }

    function test_Match_Electricity_RatioAppliesToSupplyNotReceipt() public {
        // the sub-meters reading 100% of the revenue meter is a 2.04% difference from the expected 98%
        assertEq(_elecDay("D1", 100_000_000_000) & (MATCHED | MISMATCH), MISMATCH);
    }

    function test_Match_Electricity_MissingSubMeterLeavesGroupOpen() public {
        bytes32 ref = "DAY-2023-09-12";
        uint256 s = _send("UTIL/RM-01", EVC, ref, 100e6);
        _send("EVC/SM-01", UTIL_U, ref, 25_000e6);
        _send("EVC/SM-03", UTIL_U, ref, 20_000e6);
        _send("EVC/SM-04", UTIL_U, ref, 23_000e6);
        (GETSLedger.MatchState memory m,) = matchState(key(ELECTRICITY, UTIL_U, EVC, ref));
        assertFalse(m.settled);
        assertEq(status(s), ACCEPTED);
    }

    function test_Match_MismatchFlagsEveryRecordInTheGroup() public {
        bytes32 ref = "DAY-X";
        uint256[5] memory ids;
        ids[0] = _send("UTIL/RM-01", EVC, ref, 100e6);
        ids[1] = _send("EVC/SM-01", UTIL_U, ref, 25_000e6);
        ids[2] = _send("EVC/SM-02", UTIL_U, ref, 3_000e6);     // a CT error on one meter
        ids[3] = _send("EVC/SM-03", UTIL_U, ref, 20_000e6);
        ids[4] = _send("EVC/SM-04", UTIL_U, ref, 23_000e6);
        for (uint256 i = 0; i < 5; i++) assertEq(status(ids[i]) & (MATCHED | MISMATCH), MISMATCH);
    }

    function test_Match_RatioTruncationDoesNotArise_InNotebookUnits() public pure {
        // Supply is in MWh with factor 1e11, so supplyMilli is always a multiple of 1,000 and
        // supplyMilli x 9,800 / 10,000 is exact: the floor in the contract never bites in the demo.
        for (uint256 raw = 1; raw < 2000; raw += 7) {
            uint256 s = raw * F_MWH / 1e8;
            assertEq((s * 9_800) % 10_000, 0);
        }
    }

    function _elecDay(bytes32 ref, uint256 totalReceiptMilli) internal returns (uint16) {
        uint256 s = _send("UTIL/RM-01", EVC, ref, 100e6);
        uint256 q = totalReceiptMilli / 4;
        _send("EVC/SM-01", UTIL_U, ref, q);
        _send("EVC/SM-02", UTIL_U, ref, q);
        _send("EVC/SM-03", UTIL_U, ref, q);
        _send("EVC/SM-04", UTIL_U, ref, totalReceiptMilli - 3 * q);
        (GETSLedger.MatchState memory m,) = matchState(key(ELECTRICITY, UTIL_U, EVC, ref));
        assertEq(m.receiptMilli, totalReceiptMilli);
        return status(s);
    }

    function _permutation(uint256 p) internal pure returns (uint256[5] memory out) {
        uint256[5] memory pool = [uint256(0), 1, 2, 3, 4];
        uint256 left = 5;
        uint256 f = 24;
        for (uint256 i = 0; i < 5; i++) {
            uint256 idx = p / f;
            p %= f;
            out[i] = pool[idx];
            for (uint256 j = idx; j + 1 < left; j++) pool[j] = pool[j + 1];
            left--;
            if (left > 0) f /= left;
        }
    }
}

// =====================================================================================================
// Counterparty binding
// =====================================================================================================
contract CounterpartyTest is GETSFixture {
    function test_Counterparty_MatchKeyBindsSupplierAndBuyer() public view {
        assertEq(ledger.matchKey(STEEL, MILL_A, EVC, "BOL-1"), keccak256(abi.encodePacked(STEEL, MILL_A, EVC, bytes32("BOL-1"))));
        assertTrue(ledger.matchKey(STEEL, MILL_A, EVC, "BOL-1") != ledger.matchKey(STEEL, MILL_B, EVC, "BOL-1"));
        assertTrue(ledger.matchKey(STEEL, MILL_A, EVC, "BOL-1") != ledger.matchKey(STEEL, EVC, MILL_A, "BOL-1"));
        assertTrue(ledger.matchKey(STEEL, MILL_A, EVC, "BOL-1") != ledger.matchKey(BATTERY_MODULE, MILL_A, EVC, "BOL-1"));
    }

    function test_Counterparty_OneMillCannotSettleAnotherMillsBol() public {
        // Mill A copies EVC's receipt for Mill B's shipment and posts it under Mill B's BOL id
        uint256 b = _send("MILL-B/WB-01", EVC, "BOL-MB-0006", 21_190_000);     // Mill B, 21.19 t (0.9% high)
        uint256 a = _send("MILL-A/WB-01", EVC, "BOL-MB-0006", 23_131_000);     // Mill A's injected record
        uint256 r = _send("EVC/TS-01", MILL_B, "BOL-MB-0006", 46_290e6);       // EVC names Mill B as shipper
        // EVC's receipt is matched against Mill B's record only
        (GETSLedger.MatchState memory mb, uint256[] memory idsB) = matchState(key(STEEL, MILL_B, EVC, "BOL-MB-0006"));
        assertTrue(mb.settled);
        assertEq(idsB.length, 2);
        assertEq(idsB[0], b);
        assertEq(idsB[1], r);
        assertTrue(status(b) & (MATCHED | MISMATCH) != 0);
        // Mill A's record sits in its own group, which no EVC receipt can complete
        (GETSLedger.MatchState memory ma, uint256[] memory idsA) = matchState(key(STEEL, MILL_A, EVC, "BOL-MB-0006"));
        assertFalse(ma.settled);
        assertEq(idsA.length, 1);
        assertEq(idsA[0], a);
        assertEq(status(a), ACCEPTED);
    }

    function test_Counterparty_SameBolIdFromTwoMillsOpensTwoGroups() public {
        _send("MILL-A/WB-01", EVC, "BOL-0001", 23_150_000);
        _send("MILL-B/WB-01", EVC, "BOL-0001", 21_000_000);
        (GETSLedger.MatchState memory ma,) = matchState(key(STEEL, MILL_A, EVC, "BOL-0001"));
        (GETSLedger.MatchState memory mb,) = matchState(key(STEEL, MILL_B, EVC, "BOL-0001"));
        assertTrue(ma.opened && mb.opened);
        assertEq(ma.supplyMilli, 21_001_326_731);
        assertEq(mb.supplyMilli, 21_000_000_000);
    }

    function test_Counterparty_SameBolIdFromTwoMills_SettleSeparatelyWithTwoBuyerDevices() public {
        uint256 a = _send("MILL-A/WB-01", EVC, "BOL-0001", 23_150_000);
        uint256 b = _send("MILL-B/WB-01", EVC, "BOL-0001", 21_000_000);
        _send("EVC/TS-01", MILL_A, "BOL-0001", 46_300e6);
        _send("EVC/TS-02", MILL_B, "BOL-0001", 46_297e6);     // a second EVC scale weighs Mill B's truck
        assertEq(status(a), ACCEPTED | MATCHED);
        assertEq(status(b), ACCEPTED | MATCHED);
    }

    function test_Counterparty_ReceiptNamingTheWrongSupplierDoesNotMatch() public {
        uint256 s = _send("MILL-A/WB-01", EVC, "BOL-MA-1", 23_150_000);
        uint256 r = _send("EVC/TS-01", MILL_B, "BOL-MA-1", 46_300e6);
        assertEq(status(s), ACCEPTED);
        assertEq(status(r), ACCEPTED);
    }

    function test_Counterparty_SupplierCannotPostTheBuyerSide() public {
        // Mill A owns no receipt device, and naming itself as buyer is BAD_COUNTERPARTY
        Upload memory u = _up("MILL-A/WB-01", MILL_A, "BOL-MA-1", 23_150_000);
        assertEq(_rejectReason(MILL_A, u, _sign(dev("MILL-A/WB-01").key, _digest(ledger, u))), "BAD_COUNTERPARTY");
    }
}

// =====================================================================================================
// Rule 5: completeness (closeMatch) and the 12 Sep replacement-meter scenario
// =====================================================================================================
contract CompletenessTest is GETSFixture {
    function test_CloseMatch_TimingIsStrictlyAfterLag() public {
        uint256 s = _send("MILL-A/WB-01", EVC, "BOL-1", 23_150_000);
        uint64 pe = ledger.getRecord(s).periodEnd;
        vm.warp(uint256(pe) + 7 * DAY);
        vm.expectRevert(bytes("GETS: closing lag not over"));
        ledger.closeMatch(STEEL, MILL_A, EVC, "BOL-1");
        vm.warp(uint256(pe) + 7 * DAY + 1);
        ledger.closeMatch(STEEL, MILL_A, EVC, "BOL-1");
        assertEq(status(s), ACCEPTED | INCOMPLETE);
    }

    function test_CloseMatch_AnyoneMayCall() public {
        _send("MILL-A/WB-01", EVC, "BOL-1", 23_150_000);
        vm.warp(vm.getBlockTimestamp() + 8 days);
        vm.prank(OUTSIDER);
        ledger.closeMatch(STEEL, MILL_A, EVC, "BOL-1");
        (GETSLedger.MatchState memory m,) = matchState(key(STEEL, MILL_A, EVC, "BOL-1"));
        assertTrue(m.settled);
    }

    function test_CloseMatch_FlagsEveryRecordAndEmits() public {
        bytes32 ref = "DAY-2023-09-12";
        uint256[4] memory ids;
        ids[0] = _send("UTIL/RM-01", EVC, ref, 100e6);
        ids[1] = _send("EVC/SM-01", UTIL_U, ref, 25_000e6);
        ids[2] = _send("EVC/SM-03", UTIL_U, ref, 20_000e6);
        ids[3] = _send("EVC/SM-04", UTIL_U, ref, 23_000e6);
        vm.warp(vm.getBlockTimestamp() + 36 * H + 1);
        vm.expectEmit(true, true, false, true, address(ledger));
        emit GETSLedger.Incomplete(key(ELECTRICITY, UTIL_U, EVC, ref), ELECTRICITY, ref, 1, 3);
        ledger.closeMatch(ELECTRICITY, UTIL_U, EVC, ref);
        for (uint256 i = 0; i < 4; i++) assertEq(status(ids[i]), ACCEPTED | INCOMPLETE);
        assertEq(INCOMPLETE, 64);
    }

    function test_CloseMatch_LagRunsFromLatestPeriodEnd() public {
        bytes32 ref = "DAY-1";
        Upload memory s = _up("UTIL/RM-01", EVC, ref, 100e6);
        s.periodEnd = uint64(T0 - 10 * H);
        _call(UTIL_U, s, _sign(dev("UTIL/RM-01").key, _digest(ledger, s)));
        _send("EVC/SM-01", UTIL_U, ref, 25_000e6);              // periodEnd T0 - 60
        vm.warp(uint256(T0 - 10 * H) + 36 * H + 1);
        vm.expectRevert(bytes("GETS: closing lag not over"));
        ledger.closeMatch(ELECTRICITY, UTIL_U, EVC, ref);
        vm.warp(uint256(T0 - 60) + 36 * H + 1);
        ledger.closeMatch(ELECTRICITY, UTIL_U, EVC, ref);
    }

    function test_CloseMatch_RevertsOnUnopenedSettledOrClosedGroup() public {
        vm.expectRevert(bytes("GETS: group not open"));
        ledger.closeMatch(STEEL, MILL_A, EVC, "NONE");
        _send("MILL-A/WB-01", EVC, "BOL-1", 23_150_000);
        _send("EVC/TS-01", MILL_A, "BOL-1", 46_300e6);
        vm.warp(vm.getBlockTimestamp() + 30 days);
        vm.expectRevert(bytes("GETS: group not open"));
        ledger.closeMatch(STEEL, MILL_A, EVC, "BOL-1");
        _send("MILL-A/WB-01", EVC, "BOL-2", 23_150_000);
        vm.warp(vm.getBlockTimestamp() + 30 days);
        ledger.closeMatch(STEEL, MILL_A, EVC, "BOL-2");
        vm.expectRevert(bytes("GETS: group not open"));
        ledger.closeMatch(STEEL, MILL_A, EVC, "BOL-2");
    }

    function test_CloseMatch_KeyMustNameTheRightParties() public {
        _send("MILL-A/WB-01", EVC, "BOL-1", 23_150_000);
        vm.warp(vm.getBlockTimestamp() + 30 days);
        vm.expectRevert(bytes("GETS: group not open"));
        ledger.closeMatch(STEEL, EVC, MILL_A, "BOL-1");          // supplier and buyer swapped
        vm.expectRevert(bytes("GETS: group not open"));
        ledger.closeMatch(STEEL, MILL_B, EVC, "BOL-1");
    }

    function test_CloseMatch_LateArrivalAfterCloseIsMatchSettled() public {
        _send("MILL-A/WB-01", EVC, "BOL-1", 23_150_000);
        vm.warp(vm.getBlockTimestamp() + 8 days);
        ledger.closeMatch(STEEL, MILL_A, EVC, "BOL-1");
        Upload memory r = _up("EVC/TS-01", MILL_A, "BOL-1", 46_300e6);
        assertEq(_rejectReason(EVC, r, _sign(dev("EVC/TS-01").key, _digest(ledger, r))), "MATCH_SETTLED");
    }

    function test_Scenario_ReplacementMeterDayClosesIncompleteAndIsResolved() public {
        // 12 Sep: SM-02 is replaced by SM-02B, whose first upload arrives before it is registered.
        bytes32 ref = "DAY-2023-09-12";
        uint64 dayEnd = T0 + DAY;                                  // 13 Sep 00:00
        vm.warp(dayEnd + 2 * H);
        uint256[4] memory ids;
        ids[0] = _sendAt("UTIL/RM-01", EVC, ref, dayEnd, 100e6);
        vm.warp(dayEnd + 18 * 60);
        Dev memory b = dev("EVC/SM-02B");
        Upload memory early = _up("EVC/SM-02B", UTIL_U, ref, 19_573_590_000);
        early.periodEnd = dayEnd;
        Rejection memory rj = _reject(EVC, early, _sign(b.key, _digest(ledger, early)));
        assertEq(rj.reason, "UNREGISTERED_DEVICE");
        assertEq(rj.signer, b.addr);
        vm.warp(dayEnd + 20 * 60);
        ids[1] = _sendAt("EVC/SM-01", UTIL_U, ref, dayEnd, 25_000e6);
        ids[2] = _sendAt("EVC/SM-03", UTIL_U, ref, dayEnd, 20_000e6);
        ids[3] = _sendAt("EVC/SM-04", UTIL_U, ref, dayEnd, 23_000e6);

        // the daily sweep at 12:30 on 13 Sep is still inside the 36 h lag
        vm.warp(dayEnd + 12 * H + 30 * 60);
        vm.expectRevert(bytes("GETS: closing lag not over"));
        ledger.closeMatch(ELECTRICITY, UTIL_U, EVC, ref);

        // 13 Sep 15:00: the operator registers SM-02B and retires SM-02
        vm.warp(dayEnd + 15 * H);
        ledger.registerDevice(b.addr, EVC, ELECTRICITY, GETSLedger.Side.Receipt, "kWh", F_KWH, 0, 36_000_000_000, 36 * H,
            "EVC sub-meter, paint shop (replacement)");
        ledger.deactivateDevice(dev("EVC/SM-02").addr);

        // exactly 36 h after the period end the group cannot be closed yet; the 12:30 sweep on 14 Sep closes it
        vm.warp(dayEnd + 36 * H);
        vm.expectRevert(bytes("GETS: closing lag not over"));
        ledger.closeMatch(ELECTRICITY, UTIL_U, EVC, ref);
        vm.warp(dayEnd + DAY + 12 * H + 30 * 60);
        ledger.closeMatch(ELECTRICITY, UTIL_U, EVC, ref);
        for (uint256 i = 0; i < 4; i++) assertEq(status(ids[i]), ACCEPTED | INCOMPLETE);

        // the paint shop's day can no longer join the closed group
        Upload memory resend = _copy(early);
        assertEq(_rejectReason(EVC, resend, _sign(b.key, _digest(ledger, resend))), "MATCH_SETTLED");

        // the auditor resolves all four records, anchoring the evidence by its commitment
        bytes32[] memory ev = new bytes32[](2);
        ev[0] = leafHash("EVC-MAINT|2023-09-12T09:10Z|work order WO-23-0912-03|paint shop sub-meter EVC/SM-02 replaced by EVC/SM-02B");
        ev[1] = leafHash("AUDIT|2023-09-15T10:00Z|revenue meter and three sub-meters confirmed; day closed incomplete");
        bytes32 evidenceHash = commitment(ev);
        vm.startPrank(AUDITOR);
        for (uint256 i = 0; i < 4; i++) {
            uint256 orig = ledger.getRecord(ids[i]).canonMilli;
            vm.expectEmit(true, true, false, true, address(ledger));
            emit GETSLedger.Resolved(ids[i], AUDITOR, orig, orig, evidenceHash, "confirmed");
            ledger.resolve(ids[i], orig, evidenceHash, "confirmed");
            assertEq(status(ids[i]), ACCEPTED | INCOMPLETE | RESOLVED);
        }
        vm.stopPrank();
    }

    function _sendAt(string memory devId, address cp, bytes32 ref, uint64 pe, uint256 raw) internal returns (uint256) {
        Upload memory u = _up(devId, cp, ref, raw);
        u.periodEnd = pe;
        return _send(devId, u);
    }
}

// =====================================================================================================
// The auditor's resolutions
// =====================================================================================================
contract ResolveTest is GETSFixture {
    bytes32 internal constant EVIDENCE = keccak256("evidence");

    function _flagged(uint16 flag) internal returns (uint256 id) {
        if (flag == FLAG_RANGE) return _send("DLR-D/RS-01", EVC, "LOAD-R", 11e6);
        if (flag == FLAG_LATE) {
            Upload memory u = _up("EVC/LC-01", address(0), "DAY-L", 2_000_000_000);
            u.periodEnd = uint64(vm.getBlockTimestamp() - 37 * H);
            return _send("EVC/LC-01", u);
        }
        if (flag == MISMATCH) {
            id = _send("EVC/GT-01", DEALER_D, "LOAD-M", 5e6);
            _send("DLR-D/RS-01", EVC, "LOAD-M", 4e6);
            return id;
        }
        id = _send("EVC/GT-01", DEALER_D, "LOAD-I", 5e6);
        vm.warp(vm.getBlockTimestamp() + 8 days);
        ledger.closeMatch(VEHICLE_DELIVERY, EVC, DEALER_D, "LOAD-I");
    }

    function test_Resolve_EachFlagKindCanBeResolved() public {
        uint16[4] memory flags = [FLAG_RANGE, FLAG_LATE, MISMATCH, INCOMPLETE];
        for (uint256 i = 0; i < 4; i++) {
            uint256 id = _flagged(flags[i]);
            assertTrue(status(id) & flags[i] != 0);
            vm.prank(AUDITOR);
            ledger.resolve(id, 5_000, EVIDENCE, "checked");
            assertTrue(status(id) & RESOLVED != 0);
            assertEq(ledger.resolvedValue(id), 5_000);
        }
    }

    function test_Resolve_RevertsOnUnflaggedRecord() public {
        uint256 plain = _send("EVC/LC-01", address(0), "DAY-1", 2_000_000_000);
        uint256 matched = _send("EVC/GT-01", DEALER_D, "LOAD-1", 5e6);
        _send("DLR-D/RS-01", EVC, "LOAD-1", 5e6);
        assertEq(status(matched), ACCEPTED | MATCHED);
        vm.startPrank(AUDITOR);
        vm.expectRevert(bytes("GETS: record not flagged"));
        ledger.resolve(plain, 1, EVIDENCE, "x");
        vm.expectRevert(bytes("GETS: record not flagged"));
        ledger.resolve(matched, 1, EVIDENCE, "x");
        vm.stopPrank();
    }

    function test_Resolve_OnlyAnActiveAuditor() public {
        uint256 id = _flagged(FLAG_RANGE);
        address[4] memory notAuditors = [EVC, ADMIN, OUTSIDER, DEALER_D];
        for (uint256 i = 0; i < 4; i++) {
            vm.prank(notAuditors[i]);
            vm.expectRevert(bytes("GETS: auditor only"));
            ledger.resolve(id, 1, EVIDENCE, "x");
        }
        ledger.deactivateCompany(AUDITOR);
        vm.prank(AUDITOR);
        vm.expectRevert(bytes("GETS: auditor only"));
        ledger.resolve(id, 1, EVIDENCE, "x");
    }

    function test_Resolve_RevertsOnUnknownRecord() public {
        _flagged(FLAG_RANGE);
        vm.startPrank(AUDITOR);
        vm.expectRevert(bytes("GETS: unknown record"));
        ledger.resolve(0, 1, EVIDENCE, "x");
        vm.expectRevert(bytes("GETS: unknown record"));
        ledger.resolve(2, 1, EVIDENCE, "x");
        vm.stopPrank();
    }

    function test_Resolve_KeepsTheOriginalAndAppendsEachResolution() public {
        // 15 Mar CT error: the auditor's value comes from the meter's own committed registers
        uint256 id = _send("EVC/SM-02", UTIL_U, "DAY-2023-03-15", 154_090_890_000);
        GETSLedger.Record memory before = ledger.getRecord(id);
        vm.startPrank(AUDITOR);
        vm.expectEmit(true, true, false, true, address(ledger));
        emit GETSLedger.Resolved(id, AUDITOR, 154_090_890_000, 18_875_520_000, EVIDENCE, "CT ratio corrected");
        ledger.resolve(id, 18_875_520_000, EVIDENCE, "CT ratio corrected");
        ledger.resolve(id, 18_875_530_000, keccak256("evidence v2"), "re-read");
        vm.stopPrank();
        GETSLedger.Record memory afterwards = ledger.getRecord(id);
        assertEq(afterwards.canonMilli, before.canonMilli, "original value is never changed");
        assertEq(afterwards.rawMicro, before.rawMicro);
        assertEq(afterwards.merkleRoot, before.merkleRoot);
        assertEq(afterwards.status, before.status | RESOLVED);
        assertEq(ledger.resolvedValue(id), 18_875_530_000, "resolvedValue holds the latest resolution");
    }

    function test_Resolve_EvidenceHashIsTheNotebookCommitmentOfTheEvidenceLines() public {
        uint256 id = _send("EVC/SM-02", UTIL_U, "DAY-2023-03-15", 154_090_890_000);
        bytes32[] memory ev = new bytes32[](3);
        ev[0] = leafHash("EVC-MAINT|2023-03-15T07:40Z|work order WO-23-0315-07|paint shop sub-meter EVC/SM-02 CT replaced");
        ev[1] = leafHash("EVC-MAINT|2023-03-16T06:55Z|work order WO-23-0316-02|CT ratio found set 200:5 instead of 2000:5; corrected");
        ev[2] = leafHash("AUDIT|2023-03-17T14:30Z|correction from committed registers: (08:00-00:00) + (24:00-08:00)/10 = 18,875.52 kWh");
        bytes32 h = commitment(ev);
        // value printed in output/explorer_data.json (resolutions[0].evidenceHash, record 614)
        assertEq(h, 0x07da47609cbd76e3204cd013fa20be559d756d94558a262a6661d3eec4f4f56d);
        vm.recordLogs();
        vm.prank(AUDITOR);
        ledger.resolve(id, 18_875_520_000, h, "CT ratio corrected");
        Vm.Log[] memory logs = vm.getRecordedLogs();
        (,, bytes32 anchored,) = abi.decode(logs[0].data, (uint256, uint256, bytes32, string));
        assertEq(anchored, h);
    }
}

// =====================================================================================================
// Rule snapshot: a rule change after a group opens does not apply to that group
// =====================================================================================================
contract RuleSnapshotTest is GETSFixture {
    function test_Snapshot_LooserToleranceAfterOpenIsIgnored() public {
        uint256 s = _send("T/SUP-01", EVC, "OPEN", 1_000_000_000);       // 1,000,000 milli
        ledger.setFlowRule(TEST_FLOW, 1, 1, 10_000, 10_000, 1 * DAY);     // admin loosens to 100%
        _send("T/RCV-01", MILL_A, "OPEN", 900_000_000);                   // 10% short
        assertEq(status(s) & (MATCHED | MISMATCH), MISMATCH, "old 50 bps tolerance still applies");
        // a group opened after the change uses the new rule
        uint256 s2 = _send("T/SUP-01", EVC, "NEW", 1_000_000_000);
        _send("T/RCV-01", MILL_A, "NEW", 900_000_000);
        assertEq(status(s2) & (MATCHED | MISMATCH), MATCHED);
    }

    function test_Snapshot_ExpectedCountsAfterOpenAreIgnored() public {
        bytes32 ref = "DAY-1";
        _send("UTIL/RM-01", EVC, ref, 100e6);
        ledger.setFlowRule(ELECTRICITY, 1, 1, 100, 9_800, 36 * H);       // admin asks for a single sub-meter
        _send("EVC/SM-01", UTIL_U, ref, 98_000e6 / 4);
        (GETSLedger.MatchState memory m,) = matchState(key(ELECTRICITY, UTIL_U, EVC, ref));
        assertFalse(m.settled, "the open group still waits for four sub-meters");
        assertEq(m.rule.expectedReceipt, 4);
        assertEq(m.rule.toleranceBps, 100);
        assertEq(m.rule.expectedRatioBps, 9_800);
        assertTrue(m.rule.exists);
    }

    function test_Snapshot_CloseLagAfterOpenIsIgnored() public {
        _send("MILL-A/WB-01", EVC, "BOL-1", 23_150_000);
        uint64 pe = uint64(T0 - 60);
        ledger.setFlowRule(STEEL, 1, 1, 50, 10_000, 0);                   // admin shortens the lag to zero
        vm.warp(uint256(pe) + 1 days);
        vm.expectRevert(bytes("GETS: closing lag not over"));
        ledger.closeMatch(STEEL, MILL_A, EVC, "BOL-1");
        vm.warp(uint256(pe) + 7 days + 1);
        ledger.closeMatch(STEEL, MILL_A, EVC, "BOL-1");
    }

    function test_Snapshot_RatioChangeAfterOpenIsIgnored() public {
        uint256 s = _send("R/SUP-01", EVC, "OPEN", 1_000_000_000);
        ledger.setFlowRule(TEST_RATIO, 1, 1, 100, 10_000, 1 * DAY);
        _send("R/RCV-01", UTIL_U, "OPEN", 980_000_000);
        assertEq(status(s) & (MATCHED | MISMATCH), MATCHED, "still compared with the 9,800 bps ratio");
    }
}

// =====================================================================================================
// Registry guards
// =====================================================================================================
contract RegistryTest is GETSFixture {
    address internal NEWDEV = makeAddr("new device");

    function _regNew(address device, address owner, bytes32 flow, GETSLedger.Side side, uint256 f, uint256 mn, uint256 mx) internal {
        ledger.registerDevice(device, owner, flow, side, "unit", f, mn, mx, 1 days, "label");
    }

    function test_Registry_AdminOnly() public {
        vm.startPrank(EVC);
        vm.expectRevert(bytes("GETS: admin only"));
        ledger.registerCompany(OUTSIDER, "x", GETSLedger.Role.Participant);
        vm.expectRevert(bytes("GETS: admin only"));
        ledger.deactivateCompany(MILL_A);
        vm.expectRevert(bytes("GETS: admin only"));
        ledger.registerDevice(NEWDEV, EVC, STEEL, GETSLedger.Side.Receipt, "lb", F_LB, 0, 1, 1, "x");
        vm.expectRevert(bytes("GETS: admin only"));
        ledger.deactivateDevice(dev("EVC/TS-01").addr);
        vm.expectRevert(bytes("GETS: admin only"));
        ledger.setFlowRule(STEEL, 1, 1, 10_000, 10_000, 0);
        vm.stopPrank();
        assertEq(ledger.admin(), ADMIN);
    }

    function test_Registry_CompanyGuards() public {
        vm.expectRevert(bytes("GETS: bad company"));
        ledger.registerCompany(address(0), "zero", GETSLedger.Role.Participant);
        vm.expectRevert(bytes("GETS: bad company"));
        ledger.registerCompany(OUTSIDER, "no role", GETSLedger.Role.None);
        vm.expectRevert(bytes("GETS: company exists"));
        ledger.registerCompany(EVC, "again", GETSLedger.Role.Auditor);
        ledger.deactivateCompany(MILL_B);
        vm.expectRevert(bytes("GETS: company exists"));
        ledger.registerCompany(MILL_B, "re-register", GETSLedger.Role.Participant);
    }

    function test_Registry_DuplicateDevice() public {
        vm.expectRevert(bytes("GETS: device exists"));
        _regNew(dev("EVC/TS-01").addr, EVC, STEEL, GETSLedger.Side.Receipt, F_LB, 0, 1);
        // a device cannot be moved to another owner or given a new conversion factor
        vm.expectRevert(bytes("GETS: device exists"));
        _regNew(dev("EVC/TS-01").addr, MILL_A, STEEL, GETSLedger.Side.Supply, F_KG, 0, 1);
    }

    function test_Registry_DeactivatedDeviceAddressCannotBeReused() public {
        ledger.deactivateDevice(dev("EVC/SM-02").addr);
        vm.expectRevert(bytes("GETS: device exists"));
        _regNew(dev("EVC/SM-02").addr, EVC, ELECTRICITY, GETSLedger.Side.Receipt, F_KWH, 0, 1);
    }

    function test_Registry_ZeroAddressDevice() public {
        vm.expectRevert(bytes("GETS: zero device"));
        _regNew(address(0), EVC, STEEL, GETSLedger.Side.Receipt, F_LB, 0, 1);
    }

    function test_Registry_OwnerMustBeActiveParticipant() public {
        vm.expectRevert(bytes("GETS: owner not a participant"));
        _regNew(NEWDEV, OUTSIDER, STEEL, GETSLedger.Side.Receipt, F_LB, 0, 1);
        vm.expectRevert(bytes("GETS: owner not a participant"));
        _regNew(NEWDEV, AUDITOR, STEEL, GETSLedger.Side.Receipt, F_LB, 0, 1);
        ledger.deactivateCompany(MILL_B);
        vm.expectRevert(bytes("GETS: owner not a participant"));
        _regNew(NEWDEV, MILL_B, STEEL, GETSLedger.Side.Supply, F_TONNE, 0, 1);
    }

    function test_Registry_UnitAndRange() public {
        vm.expectRevert(bytes("GETS: bad unit or range"));
        _regNew(NEWDEV, EVC, STEEL, GETSLedger.Side.Receipt, 0, 0, 1);
        vm.expectRevert(bytes("GETS: bad unit or range"));
        _regNew(NEWDEV, EVC, STEEL, GETSLedger.Side.Receipt, F_LB, 2, 1);
        _regNew(NEWDEV, EVC, STEEL, GETSLedger.Side.Receipt, F_LB, 5, 5);     // min == max is allowed
    }

    function test_Registry_FlowWithoutRule() public {
        vm.expectRevert(bytes("GETS: no matching rule for flow"));
        _regNew(NEWDEV, EVC, "ALUMINIUM", GETSLedger.Side.Supply, F_KG, 0, 1);
        vm.expectRevert(bytes("GETS: no matching rule for flow"));
        _regNew(NEWDEV, EVC, "ALUMINIUM", GETSLedger.Side.Receipt, F_KG, 0, 1);
        _regNew(NEWDEV, EVC, "ALUMINIUM", GETSLedger.Side.Consumption, F_KG, 0, 1);   // internal flows need none
    }

    function test_Registry_InvalidFlowRules() public {
        vm.expectRevert(bytes("GETS: both sides needed"));
        ledger.setFlowRule("X", 0, 1, 50, 10_000, 1);
        vm.expectRevert(bytes("GETS: both sides needed"));
        ledger.setFlowRule("X", 1, 0, 50, 10_000, 1);
        vm.expectRevert(bytes("GETS: bad tolerance or ratio"));
        ledger.setFlowRule("X", 1, 1, 10_001, 10_000, 1);
        vm.expectRevert(bytes("GETS: bad tolerance or ratio"));
        ledger.setFlowRule("X", 1, 1, 50, 0, 1);
        vm.expectEmit(true, false, false, true, address(ledger));
        emit GETSLedger.FlowRuleSet("X", 1, 1, 10_000, 1, 0);
        ledger.setFlowRule("X", 1, 1, 10_000, 1, 0);                         // the extremes that are allowed
        (uint32 es, uint32 er, uint32 tol, uint32 ratio, uint64 lag, bool exists) = ledger.flowRules("X");
        assertEq(es, 1); assertEq(er, 1); assertEq(tol, 10_000); assertEq(ratio, 1); assertEq(lag, 0);
        assertTrue(exists);
    }

    function test_Registry_StoredDeviceMatchesRegistration() public view {
        (address owner, bytes32 flow, GETSLedger.Side side, string memory unit, uint256 f, uint256 mn, uint256 mx,
            uint64 lag, bool active, string memory label) = ledger.devices(dev("UTIL/RM-01").addr);
        assertEq(owner, UTIL_U); assertEq(flow, ELECTRICITY); assertEq(uint8(side), SUPPLY); assertEq(unit, "MWh");
        assertEq(f, F_MWH); assertEq(mn, 5_000_000_000); assertEq(mx, 144_000_000_000); assertEq(lag, 36 * H);
        assertTrue(active); assertEq(label, "UTIL/RM-01");
    }
}

// =====================================================================================================
// Deactivation
// =====================================================================================================
contract DeactivationTest is GETSFixture {
    function test_DeactivateDevice_StopsUploadsKeepsRecords() public {
        Dev memory d = dev("EVC/SM-02");
        uint256 id = _send("EVC/SM-02", UTIL_U, "DAY-1", 30_000e6);
        vm.expectEmit(true, false, false, false, address(ledger));
        emit GETSLedger.DeviceDeactivated(d.addr);
        ledger.deactivateDevice(d.addr);
        Upload memory u = _up("EVC/SM-02", UTIL_U, "DAY-2", 30_000e6);
        assertEq(_rejectReason(EVC, u, _sign(d.key, _digest(ledger, u))), "UNREGISTERED_DEVICE");
        assertEq(ledger.getRecord(id).device, d.addr, "earlier records stay readable");
        (,,,,,,,, bool active,) = ledger.devices(d.addr);
        assertFalse(active);
    }

    function test_DeactivateDevice_Guards() public {
        vm.expectRevert(bytes("GETS: not active"));
        ledger.deactivateDevice(makeAddr("never registered"));
        ledger.deactivateDevice(dev("EVC/SM-02").addr);
        vm.expectRevert(bytes("GETS: not active"));
        ledger.deactivateDevice(dev("EVC/SM-02").addr);
    }

    function test_DeactivateDevice_OpenGroupCanStillBeClosed() public {
        bytes32 ref = "DAY-1";
        uint256 s = _send("UTIL/RM-01", EVC, ref, 100e6);
        _send("EVC/SM-02", UTIL_U, ref, 30_000e6);
        ledger.deactivateDevice(dev("EVC/SM-02").addr);
        vm.warp(vm.getBlockTimestamp() + 2 days);
        ledger.closeMatch(ELECTRICITY, UTIL_U, EVC, ref);
        assertEq(status(s), ACCEPTED | INCOMPLETE);
    }

    function test_DeactivateCompany_StopsItsUploadsAndRegistrations() public {
        vm.expectEmit(true, false, false, false, address(ledger));
        emit GETSLedger.CompanyDeactivated(MILL_A);
        ledger.deactivateCompany(MILL_A);
        Upload memory u = _up("MILL-A/WB-01", EVC, "BOL-1", 23_150_000);
        assertEq(_rejectReason(MILL_A, u, _sign(dev("MILL-A/WB-01").key, _digest(ledger, u))), "UNAUTHORIZED_SENDER");
        vm.expectRevert(bytes("GETS: owner not a participant"));
        ledger.registerDevice(makeAddr("d"), MILL_A, STEEL, GETSLedger.Side.Supply, "t", F_TONNE, 0, 1, 1, "x");
        (, , bool active) = ledger.companies(MILL_A);
        assertFalse(active);
    }

    function test_DeactivateCompany_Guards() public {
        vm.expectRevert(bytes("GETS: not active"));
        ledger.deactivateCompany(OUTSIDER);
        ledger.deactivateCompany(MILL_A);
        vm.expectRevert(bytes("GETS: not active"));
        ledger.deactivateCompany(MILL_A);
    }
}

// =====================================================================================================
// Commitments: verifyReading with the notebook's leaf, node and commitment rules
// =====================================================================================================
contract MerkleCommitmentTest is GETSFixture {
    function _commitRecord(bytes32 ref, uint256 n, uint32 claimedN) internal returns (uint256 id, bytes[] memory readings, bytes32[] memory leaves) {
        readings = packReadings(n);
        leaves = hashLeaves(readings);
        Upload memory u = _up("EVC/LC-01", address(0), ref, 2_000_000_000);
        u.nReadings = claimedN;
        u.merkleRoot = commitment(leaves);              // committed with the true count n
        id = _send("EVC/LC-01", u);
    }

    function _checkAllLeaves(uint256 n) internal {
        (uint256 id, bytes[] memory readings, bytes32[] memory leaves) = _commitRecord(bytes32(n), n, uint32(n));
        for (uint256 i = 0; i < n; i++) {
            bytes32[] memory proof = proofFor(leaves, i);
            assertTrue(ledger.verifyReading(id, readings[i], proof), string.concat("leaf ", vm.toString(i), " of n = ", vm.toString(n)));
            // the same proof does not verify a different reading
            assertFalse(ledger.verifyReading(id, abi.encodePacked(readings[i], " "), proof));
        }
        // a wrong n: the same commitment stored with nReadings = n + 1 (and n - 1) fails for every leaf
        (uint256 idHi,,) = _commitRecord(bytes32(n + 1000), n, uint32(n + 1));
        for (uint256 i = 0; i < n; i++) assertFalse(ledger.verifyReading(idHi, readings[i], proofFor(leaves, i)));
        (uint256 idLo,,) = _commitRecord(bytes32(n + 2000), n, uint32(n - 1));
        for (uint256 i = 0; i < n; i++) assertFalse(ledger.verifyReading(idLo, readings[i], proofFor(leaves, i)));
    }

    function test_VerifyReading_n1() public { _checkAllLeaves(1); }
    function test_VerifyReading_n2() public { _checkAllLeaves(2); }
    function test_VerifyReading_n3() public { _checkAllLeaves(3); }
    function test_VerifyReading_n5() public { _checkAllLeaves(5); }
    function test_VerifyReading_n25() public { _checkAllLeaves(25); }
    function test_VerifyReading_n96() public { _checkAllLeaves(96); }

    function test_VerifyReading_ProofLengthFollowsOddCarry() public pure {
        // n = 5: leaf 4 is carried up twice, so its proof has one element
        bytes32[] memory l5 = hashLeaves(packReadings(5));
        assertEq(proofFor(l5, 4).length, 1);
        assertEq(proofFor(l5, 0).length, 3);
        bytes32[] memory l25 = hashLeaves(packReadings(25));
        assertEq(proofFor(l25, 24).length, 2);   // 25 -> 13 -> 7 -> 4 -> 2 -> 1, carried three times
        assertEq(proofFor(l25, 0).length, 5);
        bytes32[] memory l96 = hashLeaves(packReadings(96));
        assertEq(proofFor(l96, 95).length, 6);    // 96 -> 48 -> 24 -> 12 -> 6 -> 3 -> 2(carry) -> 1
        assertEq(proofFor(l96, 0).length, 7);
    }

    function test_VerifyReading_RejectsAlteredProofs() public {
        (uint256 id, bytes[] memory readings, bytes32[] memory leaves) = _commitRecord("ALT", 25, 25);
        bytes32[] memory proof = proofFor(leaves, 7);
        bytes32[] memory shorter = new bytes32[](proof.length - 1);
        for (uint256 i = 0; i < shorter.length; i++) shorter[i] = proof[i];
        bytes32[] memory longer = new bytes32[](proof.length + 1);
        for (uint256 i = 0; i < proof.length; i++) longer[i] = proof[i];
        longer[proof.length] = leaves[0];
        bytes32[] memory flipped = proofFor(leaves, 7);
        flipped[1] = bytes32(uint256(flipped[1]) ^ 1);
        assertTrue(ledger.verifyReading(id, readings[7], proof));
        assertFalse(ledger.verifyReading(id, readings[7], shorter));
        assertFalse(ledger.verifyReading(id, readings[7], longer));
        assertFalse(ledger.verifyReading(id, readings[7], flipped));
        assertFalse(ledger.verifyReading(id, readings[8], proof));
    }

    function test_VerifyReading_InternalNodeCannotPassAsReading() public {
        // second-preimage attempt: offer the two children of a level-1 node as one 64-byte "reading"
        (uint256 id,, bytes32[] memory leaves) = _commitRecord("NODE", 4, 4);
        (bytes32 a, bytes32 b) = leaves[0] < leaves[1] ? (leaves[0], leaves[1]) : (leaves[1], leaves[0]);
        bytes32[] memory proof = new bytes32[](1);
        proof[0] = nodeHash(leaves[2], leaves[3]);
        assertFalse(ledger.verifyReading(id, abi.encodePacked(a, b), proof));
        // and the root itself cannot be presented with an empty proof
        assertFalse(ledger.verifyReading(id, abi.encodePacked(nodeHash(leaves[0], leaves[1]), proof[0]), new bytes32[](0)));
    }

    function test_VerifyReading_ReadingFromAnotherRecordFails() public {
        (uint256 id1, bytes[] memory r1, bytes32[] memory l1) = _commitRecord("R1", 5, 5);
        (uint256 id2,,) = _commitRecord("R2", 3, 3);
        assertTrue(ledger.verifyReading(id1, r1[2], proofFor(l1, 2)));
        assertFalse(ledger.verifyReading(id2, r1[2], proofFor(l1, 2)));
    }

    function test_VerifyReading_ProvesMembershipNotTheCount() public {
        // The commitment binds the count the device signed, and verifyReading checks it against the record's
        // nReadings. It does not prove that the tree has that many leaves: a 3-reading tree committed as 1,110
        // readings verifies every reading (round-1 F6's case). Only rebuilding the tree from all readings, as
        // the notebook and the explorer do, checks the count.
        bytes[] memory readings = packReadings(3);
        bytes32[] memory leaves = hashLeaves(readings);
        Upload memory u = _up("EVC/LC-01", address(0), "DAY-F6", 2_000_000_000);
        u.nReadings = 1110;
        u.merkleRoot = commitWithCount(1110, treeRoot(leaves));
        uint256 id = _send("EVC/LC-01", u);
        for (uint256 i = 0; i < 3; i++) assertTrue(ledger.verifyReading(id, readings[i], proofFor(leaves, i)));
        assertTrue(commitment(leaves) != ledger.getRecord(id).merkleRoot, "a full rebuild exposes the count");
    }

    function test_VerifyReading_UnknownRecordReverts() public {
        vm.expectRevert(bytes("GETS: unknown record"));
        ledger.verifyReading(0, "", new bytes32[](0));
        vm.expectRevert(bytes("GETS: unknown record"));
        ledger.verifyReading(1, "", new bytes32[](0));
    }

    function testFuzz_VerifyReading_AnySizeAnyIndex(uint8 nSeed, uint8 iSeed) public {
        uint256 n = uint256(nSeed) % 128 + 1;
        uint256 i = uint256(iSeed) % n;
        (uint256 id, bytes[] memory readings, bytes32[] memory leaves) = _commitRecord("FUZZ", n, uint32(n));
        assertTrue(ledger.verifyReading(id, readings[i], proofFor(leaves, i)));
    }
}

// =====================================================================================================
// Signatures: malleability and replay
// =====================================================================================================
contract SignatureTest is GETSFixture {
    uint256 internal constant SECP256K1_N = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141;

    function test_Malleability_HighSTwinIsRejected() public {
        Dev memory d = dev("EVC/SM-01");
        Upload memory u = _up("EVC/SM-01", UTIL_U, "DAY-1", 25_000e6);
        bytes32 h = ethSigned(_digest(ledger, u));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(d.key, h);
        bytes32 s2 = bytes32(SECP256K1_N - uint256(s));
        uint8 v2 = v == 27 ? 28 : 27;
        // the twin is a valid ECDSA signature by the same key...
        assertEq(ecrecover(h, v2, r, s2), d.addr);
        // ...but the contract accepts only the low-s form
        Rejection memory rj = _reject(EVC, u, abi.encodePacked(r, s2, v2));
        assertEq(rj.reason, "INVALID_SIGNATURE");
        assertEq(rj.signer, address(0));
        assertGt(_call(EVC, u, abi.encodePacked(r, s, v)), 0);
    }

    function test_Replay_OnAnotherChainIdIsRejected() public {
        Dev memory d = dev("EVC/SM-01");
        Upload memory u = _up("EVC/SM-01", UTIL_U, "DAY-1", 25_000e6);
        bytes memory sig = _sign(d.key, _digest(ledger, u));    // signed for chain 31337
        assertEq(vm.getChainId(), 31337);
        vm.chainId(1);
        Rejection memory rj = _reject(EVC, u, sig);
        assertEq(rj.reason, "INVALID_SIGNATURE");
        assertTrue(rj.signer != d.addr);
        vm.chainId(31337);
        assertGt(_call(EVC, u, sig), 0);
    }

    function test_Replay_OnAnotherLedgerIsRejected() public {
        Dev memory d = dev("EVC/SM-01");
        Upload memory u = _up("EVC/SM-01", UTIL_U, "DAY-1", 25_000e6);
        bytes memory sig = _sign(d.key, _digest(ledger, u));
        assertGt(_call(EVC, u, sig), 0);
        // a second ledger with the same companies, rules and device
        GETSLedger other = new GETSLedger();
        other.registerCompany(EVC, "EVC", GETSLedger.Role.Participant);
        other.registerCompany(UTIL_U, "U", GETSLedger.Role.Participant);
        other.setFlowRule(ELECTRICITY, 1, 4, 100, 9_800, 36 * H);
        other.registerDevice(d.addr, EVC, ELECTRICITY, GETSLedger.Side.Receipt, "kWh", F_KWH, 0, 36_000_000_000, 36 * H, "SM-01");
        vm.recordLogs();
        vm.prank(EVC);
        uint256 id = other.submit(u.device, u.counterparty, u.refId, u.periodEnd, u.rawMicro, u.nReadings, u.merkleRoot, sig);
        assertEq(id, 0);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        (address signer,, string memory reason) = abi.decode(logs[0].data, (address, bytes32, string));
        assertEq(reason, "INVALID_SIGNATURE");
        assertTrue(signer != d.addr);
        // and a signature made for the other ledger is accepted there
        assertGt(_callOn(other, u, _sign(d.key, _digest(other, u))), 0);
    }

    function test_Digest_MatchesNotebookPackedEncoding() public view {
        Upload memory u = _up("EVC/SM-01", UTIL_U, "DAY-2023-09-11", 25_000e6);
        // device_digest(): encode_packed([address, uint256, address, address, bytes32, uint64, uint256, uint32, bytes32])
        bytes32 expected = keccak256(abi.encodePacked(address(ledger), uint256(vm.getChainId()), u.device, u.counterparty, u.refId,
            u.periodEnd, u.rawMicro, u.nReadings, u.merkleRoot));
        assertEq(_digest(ledger, u), expected);
    }

    function testFuzz_Digest_BindsEveryField(uint8 which, uint256 delta) public view {
        vm.assume(delta != 0);
        Upload memory u = _up("EVC/SM-01", UTIL_U, "DAY-2023-09-11", 25_000e6);
        Upload memory x = _up("EVC/SM-01", UTIL_U, "DAY-2023-09-11", 25_000e6);
        uint256 f = which % 7;
        if (f == 0) x.device = address(uint160(x.device) ^ uint160(delta | 1));
        if (f == 1) x.counterparty = address(uint160(x.counterparty) ^ uint160(delta | 1));
        if (f == 2) x.refId = bytes32(uint256(x.refId) ^ delta);
        if (f == 3) x.periodEnd = x.periodEnd ^ uint64(delta | 1);
        if (f == 4) x.rawMicro = x.rawMicro ^ delta;
        if (f == 5) x.nReadings = x.nReadings ^ uint32(delta | 1);
        if (f == 6) x.merkleRoot = bytes32(uint256(x.merkleRoot) ^ delta);
        assertTrue(_digest(ledger, u) != _digest(ledger, x));
    }

    function _callOn(GETSLedger l, Upload memory u, bytes memory sig) internal returns (uint256) {
        vm.prank(EVC);
        return l.submit(u.device, u.counterparty, u.refId, u.periodEnd, u.rawMicro, u.nReadings, u.merkleRoot, sig);
    }
}

// =====================================================================================================
// Views
// =====================================================================================================
contract ViewTest is GETSFixture {
    function test_View_GetRecordBounds() public {
        vm.expectRevert(bytes("GETS: unknown record"));
        ledger.getRecord(0);
        vm.expectRevert(bytes("GETS: unknown record"));
        ledger.getRecord(1);
        _send("EVC/LC-01", address(0), "DAY-1", 2_000_000_000);
        assertEq(ledger.recordCount(), 1);
        ledger.getRecord(1);
    }

    function test_View_ConstantsAreTheDocumentedBits() public view {
        assertEq(ledger.ACCEPTED(), 1);
        assertEq(ledger.FLAG_RANGE(), 2);
        assertEq(ledger.FLAG_LATE(), 4);
        assertEq(ledger.MATCHED(), 8);
        assertEq(ledger.MISMATCH(), 16);
        assertEq(ledger.RESOLVED(), 32);
        assertEq(ledger.INCOMPLETE(), 64);
        assertEq(ledger.FLAG_AUDIT(), 128);
        assertEq(ledger.CLOCK_SKEW(), 3600);
    }
}
