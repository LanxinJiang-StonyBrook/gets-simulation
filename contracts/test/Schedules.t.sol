// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {GETSLedger} from "gets/GETSLedger.sol";
import {GETSFixture} from "./GETSFixture.sol";

/// @notice Rule 5, second half: upload schedules and missing periods (setSchedule, closePeriod, resolveMissing).
///         The pack line gets a calendar over five days starting at T0 with days 0, 1 and 3 expected (mask
///         11 = binary 1011), as the notebook does with the 2023 production calendar.
contract ScheduleTest is GETSFixture {
    bytes32 internal constant EVIDENCE = keccak256("evidence");
    address internal lc;

    function setUp() public override {
        super.setUp();
        lc = dev("EVC/LC-01").addr;
    }

    function _mask(uint256 bits) internal pure returns (uint256[] memory m) {
        m = new uint256[](1);
        m[0] = bits;
    }

    function _schedule() internal {
        ledger.setSchedule(lc, T0, DAY, 5, _mask(11));
    }

    function _pe(uint32 k) internal pure returns (uint64) {
        return T0 + (uint64(k) + 1) * DAY;
    }

    /// Pack-line upload for scheduled period k, sent at `when`.
    function _report(uint32 k, uint64 when) internal returns (uint256) {
        vm.warp(when);
        Upload memory u = _up("EVC/LC-01", address(0), bytes32(uint256(k + 1)), 2_491_900_000);
        u.periodEnd = _pe(k);
        return _send("EVC/LC-01", u);
    }

    // -------------------------------------------------------------- setSchedule
    function test_Schedule_StoresAndEmitsTheExpectedCount() public {
        vm.expectEmit(true, false, false, true, address(ledger));
        emit GETSLedger.ScheduleSet(lc, T0, DAY, 5, 3);
        _schedule();
        GETSLedger.Schedule memory s = ledger.getSchedule(lc);
        assertTrue(s.exists);
        assertEq(s.start, T0);
        assertEq(s.period, DAY);
        assertEq(s.count, 5);
        assertEq(s.mask.length, 1);
        assertEq(s.mask[0], 11);           // bits 0, 1 and 3
    }

    function test_Schedule_AdminOnly() public {
        vm.prank(EVC);
        vm.expectRevert(bytes("GETS: admin only"));
        ledger.setSchedule(lc, T0, DAY, 5, _mask(11));
    }

    function test_Schedule_OncePerDevice() public {
        _schedule();
        vm.expectRevert(bytes("GETS: schedule exists"));
        ledger.setSchedule(lc, T0, DAY, 3, new uint256[](0));
    }

    function test_Schedule_Guards() public {
        vm.expectRevert(bytes("GETS: unknown device"));
        ledger.setSchedule(makeAddr("nobody"), T0, DAY, 5, new uint256[](0));
        vm.expectRevert(bytes("GETS: bad schedule"));
        ledger.setSchedule(lc, T0, 0, 5, new uint256[](0));
        vm.expectRevert(bytes("GETS: bad schedule"));
        ledger.setSchedule(lc, T0, DAY, 0, new uint256[](0));
        vm.expectRevert(bytes("GETS: mask too short"));
        ledger.setSchedule(lc, T0, DAY, 257, _mask(1));
    }

    function test_Schedule_TwoWordMaskCoversAYear() public {
        uint256[] memory m = new uint256[](2);
        m[0] = 1;              // day 0
        m[1] = 1 << 108;       // day 364 = 256 + 108
        vm.expectEmit(true, false, false, true, address(ledger));
        emit GETSLedger.ScheduleSet(lc, T0, DAY, 365, 2);
        ledger.setSchedule(lc, T0, DAY, 365, m);
        vm.warp(_pe(364) + 36 * H + 1);
        ledger.closePeriod(lc, 364);
        assertEq(ledger.missing(lc, _pe(364)), 1);
        vm.expectRevert(bytes("GETS: period not scheduled"));
        ledger.closePeriod(lc, 363);
    }

    // -------------------------------------------------------------- closePeriod
    function test_ClosePeriod_TimingIsStrictlyAfterLag() public {
        _schedule();
        vm.warp(_pe(0) + 36 * H);
        vm.expectRevert(bytes("GETS: lag not over"));
        ledger.closePeriod(lc, 0);
        vm.warp(_pe(0) + 36 * H + 1);
        vm.expectEmit(true, false, false, true, address(ledger));
        emit GETSLedger.PeriodMissing(lc, 0, _pe(0));
        ledger.closePeriod(lc, 0);
        assertEq(ledger.missing(lc, _pe(0)), 1);
    }

    function test_ClosePeriod_AnyoneMayCall() public {
        _schedule();
        vm.warp(_pe(1) + 37 * H);
        vm.prank(OUTSIDER);
        ledger.closePeriod(lc, 1);
        assertEq(ledger.missing(lc, _pe(1)), 1);
    }

    function test_ClosePeriod_OnlyExpectedPeriodsOfScheduledDevices() public {
        _schedule();
        vm.warp(_pe(4) + 37 * H);
        vm.expectRevert(bytes("GETS: period not scheduled"));
        ledger.closePeriod(lc, 2);                       // a non-production day in the mask
        vm.expectRevert(bytes("GETS: period not scheduled"));
        ledger.closePeriod(lc, 5);                       // beyond the count
        vm.expectRevert(bytes("GETS: period not scheduled"));
        ledger.closePeriod(dev("EVC/SM-01").addr, 0);    // device without a schedule
    }

    function test_ClosePeriod_NotAfterAReport() public {
        _schedule();
        _report(0, _pe(0) + 1 * H);
        assertTrue(ledger.reported(lc, _pe(0)));
        vm.warp(_pe(0) + 37 * H);
        vm.expectRevert(bytes("GETS: period reported"));
        ledger.closePeriod(lc, 0);
    }

    function test_ClosePeriod_NotTwice() public {
        _schedule();
        vm.warp(_pe(0) + 37 * H);
        ledger.closePeriod(lc, 0);
        vm.expectRevert(bytes("GETS: already flagged"));
        ledger.closePeriod(lc, 0);
    }

    function test_ClosePeriod_EmptyMaskMeansEveryPeriod() public {
        address sm = dev("EVC/SM-01").addr;
        vm.expectEmit(true, false, false, true, address(ledger));
        emit GETSLedger.ScheduleSet(sm, T0, DAY, 3, 3);
        ledger.setSchedule(sm, T0, DAY, 3, new uint256[](0));
        vm.warp(T0 + 3 * DAY + 37 * H);
        for (uint32 k = 0; k < 3; k++) ledger.closePeriod(sm, k);
        assertEq(ledger.missing(sm, T0 + 2 * DAY), 1);
    }

    function test_ClosePeriod_LateUploadAfterwardsIsAcceptedWithLateFlag() public {
        // the 8 Nov case in the demonstration: flagged missing, then the device buffer is resent
        _schedule();
        vm.warp(_pe(1) + 37 * H);
        ledger.closePeriod(lc, 1);
        uint256 id = _report(1, _pe(1) + 4 * DAY);
        assertStatus(id, ACCEPTED | FLAG_LATE);
        assertTrue(ledger.reported(lc, _pe(1)));
        assertEq(ledger.missing(lc, _pe(1)), 1, "the missing flag stays on record");
    }

    function test_ClosePeriod_UploadForAnotherPeriodDoesNotCount() public {
        _schedule();
        _report(0, _pe(0) + 1 * H);              // day 0 reported, day 1 not
        vm.warp(_pe(1) + 37 * H);
        ledger.closePeriod(lc, 1);
        assertEq(ledger.missing(lc, _pe(0)), 0);
        assertEq(ledger.missing(lc, _pe(1)), 1);
    }

    // -------------------------------------------------------------- resolveMissing
    function test_ResolveMissing_ClosesTheFlaggedPeriod() public {
        _schedule();
        vm.warp(_pe(0) + 37 * H);
        ledger.closePeriod(lc, 0);
        vm.expectEmit(true, true, false, true, address(ledger));
        emit GETSLedger.MissingResolved(lc, 0, AUDITOR, EVIDENCE, "gateway outage");
        vm.prank(AUDITOR);
        ledger.resolveMissing(lc, 0, EVIDENCE, "gateway outage");
        assertEq(ledger.missing(lc, _pe(0)), 2);
        vm.prank(AUDITOR);
        vm.expectRevert(bytes("GETS: period not flagged"));
        ledger.resolveMissing(lc, 0, EVIDENCE, "again");
    }

    function test_ResolveMissing_Guards() public {
        _schedule();
        vm.warp(_pe(3) + 37 * H);
        ledger.closePeriod(lc, 0);
        vm.prank(EVC);
        vm.expectRevert(bytes("GETS: auditor only"));
        ledger.resolveMissing(lc, 0, EVIDENCE, "x");
        vm.startPrank(AUDITOR);
        vm.expectRevert(bytes("GETS: no evidence"));
        ledger.resolveMissing(lc, 0, bytes32(0), "x");
        vm.expectRevert(bytes("GETS: period not flagged"));
        ledger.resolveMissing(lc, 1, EVIDENCE, "never flagged");
        vm.expectRevert(bytes("GETS: period not scheduled"));
        ledger.resolveMissing(lc, 9, EVIDENCE, "beyond the count");
        vm.stopPrank();
    }
}

/// @notice Auditor flags: a record no contract rule flagged can be opened for correction from analytics.
contract AuditFlagTest is GETSFixture {
    bytes32 internal constant EVIDENCE = keccak256("module-to-pack balance");

    function test_AuditFlag_MakesAnUnflaggedRecordResolvable() public {
        uint256 id = _send("EVC/LC-01", address(0), "DAY-2023-09-12", 2_416_900_000);
        assertStatus(id, ACCEPTED);
        vm.prank(AUDITOR);
        vm.expectRevert(bytes("GETS: record not flagged"));
        ledger.resolve(id, 2_491_650_000, EVIDENCE, "too early");

        vm.expectEmit(true, true, false, true, address(ledger));
        emit GETSLedger.AuditFlagged(id, AUDITOR, EVIDENCE, "load cell read 3% low");
        vm.prank(AUDITOR);
        ledger.auditFlag(id, EVIDENCE, "load cell read 3% low");
        assertStatus(id, ACCEPTED | FLAG_AUDIT);

        vm.prank(AUDITOR);
        ledger.resolve(id, 2_491_650_000, EVIDENCE, "reported mass divided by 0.97");
        assertStatus(id, ACCEPTED | FLAG_AUDIT | RESOLVED);
        assertEq(ledger.resolvedValue(id), 2_491_650_000);
        assertEq(ledger.getRecord(id).canonMilli, 2_416_900_000, "the original value is kept");
    }

    function test_AuditFlag_Guards() public {
        uint256 id = _send("EVC/LC-01", address(0), "DAY-1", 2_000_000_000);
        vm.prank(EVC);
        vm.expectRevert(bytes("GETS: auditor only"));
        ledger.auditFlag(id, EVIDENCE, "x");
        vm.expectRevert(bytes("GETS: auditor only"));       // the admin is not an auditor
        ledger.auditFlag(id, EVIDENCE, "x");
        vm.startPrank(AUDITOR);
        vm.expectRevert(bytes("GETS: no evidence"));
        ledger.auditFlag(id, bytes32(0), "x");
        vm.expectRevert(bytes("GETS: unknown record"));
        ledger.auditFlag(0, EVIDENCE, "x");
        vm.expectRevert(bytes("GETS: unknown record"));
        ledger.auditFlag(id + 1, EVIDENCE, "x");
        vm.stopPrank();
    }

    function test_AuditFlag_KeepsOtherFlags() public {
        uint256 s = _send("EVC/GT-01", DEALER_D, "LOAD-1", 5e6);
        _send("DLR-D/RS-01", EVC, "LOAD-1", 5e6);
        vm.prank(AUDITOR);
        ledger.auditFlag(s, EVIDENCE, "VIN list differs from the dealer's invoice");
        assertStatus(s, ACCEPTED | MATCHED | FLAG_AUDIT);
    }

    function test_AuditFlag_LoadCellScenario_CorrectionByDivision() public {
        // three days at 97% of the true mass, flagged and corrected as the notebook does (canon / 0.97)
        uint256[3] memory reported = [uint256(2_416_900_000), 2_415_800_000, 3_021_800_000];
        for (uint256 i = 0; i < 3; i++) {
            uint256 id = _send("EVC/LC-01", address(0), bytes32(i + 1), reported[i]);
            vm.startPrank(AUDITOR);
            ledger.auditFlag(id, EVIDENCE, "load cell read 3% low");
            uint256 accepted = (reported[i] * 100 + 48) / 97;          // round(canon / 0.97)
            ledger.resolve(id, accepted, EVIDENCE, "divided by 0.97");
            vm.stopPrank();
            assertEq(ledger.resolvedValue(id), accepted);
        }
    }
}
