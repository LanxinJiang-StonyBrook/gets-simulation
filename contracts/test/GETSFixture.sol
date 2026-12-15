// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test, Vm} from "forge-std/Test.sol";
import {GETSLedger} from "gets/GETSLedger.sol";

/// @notice Shared set-up for the GETSLedger tests.
///         Companies, matching rules and devices follow the demonstration notebook (section 1): the same
///         device ids, units, conversion factors, plausible ranges, allowed lags and flow rules. Device keys
///         use the notebook's derivation, keccak256("GETS-demo-device:" + id), so device addresses equal the
///         ones in output/explorer_data.json. A few extra devices (marked EXTRA) exist only to exercise rules
///         the demonstration never reaches, and the TEST_* flows use a 1:1 unit so canonical values can be
///         set exactly.
abstract contract GETSFixture is Test {
    GETSLedger internal ledger;

    // ------------------------------------------------------------------ status flags (mirrors the contract)
    uint16 internal constant ACCEPTED = 1;
    uint16 internal constant FLAG_RANGE = 2;
    uint16 internal constant FLAG_LATE = 4;
    uint16 internal constant MATCHED = 8;
    uint16 internal constant MISMATCH = 16;
    uint16 internal constant RESOLVED = 32;
    uint16 internal constant INCOMPLETE = 64;
    uint16 internal constant FLAG_AUDIT = 128;

    uint8 internal constant SUPPLY = 0;
    uint8 internal constant RECEIPT = 1;
    uint8 internal constant CONSUMPTION = 2;

    uint64 internal constant H = 3600;
    uint64 internal constant DAY = 86400;
    uint64 internal constant CLOCK_SKEW = 3600;

    // ------------------------------------------------------------------ flows
    bytes32 internal constant STEEL = "STEEL";
    bytes32 internal constant BATTERY_MODULE = "BATTERY_MODULE";
    bytes32 internal constant BATTERY_PACK = "BATTERY_PACK";
    bytes32 internal constant ELECTRICITY = "ELECTRICITY";
    bytes32 internal constant VEHICLE_DELIVERY = "VEHICLE_DELIVERY";
    bytes32 internal constant TEST_FLOW = "TEST_FLOW";      // 1:1 matching, tolerance 50 bps
    bytes32 internal constant TEST_RATIO = "TEST_RATIO";    // 1 supplier : 1 buyer, ratio 9,800, tolerance 100 bps

    // ------------------------------------------------------------------ conversion factors (canonical units x 1e5)
    uint256 internal constant F_SHORT_TON = 90_718_474_000;
    uint256 internal constant F_TONNE = 100_000_000_000;
    uint256 internal constant F_LB = 45_359_237;
    uint256 internal constant F_KG = 100_000_000;
    uint256 internal constant F_MWH = 100_000_000_000;
    uint256 internal constant F_KWH = 100_000_000;
    uint256 internal constant F_VEHICLE = 100_000;
    uint256 internal constant F_UNIT = 100_000;   // TEST flows: canonMilli = rawMicro / 1000

    // ------------------------------------------------------------------ companies
    address internal ADMIN;
    address internal EVC = makeAddr("EVC");
    address internal MILL_A = makeAddr("MILL_A");
    address internal MILL_B = makeAddr("MILL_B");
    address internal CELL_C = makeAddr("CELL_C");
    address internal UTIL_U = makeAddr("UTIL_U");
    address internal DEALER_D = makeAddr("DEALER_D");
    address internal AUDITOR = makeAddr("AUDITOR");
    address internal OUTSIDER = makeAddr("OUTSIDER");

    // ------------------------------------------------------------------ devices
    struct Dev {
        uint256 key;
        address addr;
        address owner;
        bytes32 flow;
        uint8 side;
    }

    mapping(bytes32 => Dev) internal devs;   // keccak(device id) => device

    uint64 internal constant T0 = 1_694_476_800;   // 2023-09-12 00:00:00 UTC

    function setUp() public virtual {
        vm.warp(T0);
        ADMIN = address(this);
        ledger = new GETSLedger();

        ledger.registerCompany(EVC, "EV Company (EVC)", GETSLedger.Role.Participant);
        ledger.registerCompany(MILL_A, "Steel Mill A", GETSLedger.Role.Participant);
        ledger.registerCompany(MILL_B, "Steel Mill B", GETSLedger.Role.Participant);
        ledger.registerCompany(CELL_C, "Cell Supplier C", GETSLedger.Role.Participant);
        ledger.registerCompany(UTIL_U, "Utility U", GETSLedger.Role.Participant);
        ledger.registerCompany(DEALER_D, "Dealer Group D", GETSLedger.Role.Participant);
        ledger.registerCompany(AUDITOR, "Assurance Provider", GETSLedger.Role.Auditor);

        // FLOW_RULES in the notebook: supplier records, buyer records, tolerance bps, ratio bps, closing lag
        ledger.setFlowRule(STEEL, 1, 1, 50, 10_000, 7 * DAY);
        ledger.setFlowRule(BATTERY_MODULE, 1, 1, 50, 10_000, 7 * DAY);
        ledger.setFlowRule(ELECTRICITY, 1, 4, 100, 9_800, 36 * H);
        ledger.setFlowRule(VEHICLE_DELIVERY, 1, 1, 0, 10_000, 7 * DAY);
        ledger.setFlowRule(TEST_FLOW, 1, 1, 50, 10_000, 1 * DAY);
        ledger.setFlowRule(TEST_RATIO, 1, 1, 100, 9_800, 1 * DAY);

        // DEVICE_SPECS in the notebook (ranges in canonical units x 1e3)
        _reg("MILL-A/WB-01", MILL_A, STEEL, SUPPLY, "short_ton", F_SHORT_TON, 2_000_000_000, 22_679_619_000, 24 * H);
        _reg("MILL-B/WB-01", MILL_B, STEEL, SUPPLY, "tonne", F_TONNE, 2_000_000_000, 22_679_619_000, 24 * H);
        _reg("EVC/TS-01", EVC, STEEL, RECEIPT, "lb", F_LB, 2_000_000_000, 22_679_619_000, 24 * H);
        _reg("CELLC/PS-01", CELL_C, BATTERY_MODULE, SUPPLY, "kg", F_KG, 2_500_000_000, 3_200_000_000, 24 * H);
        _reg("EVC/FS-01", EVC, BATTERY_MODULE, RECEIPT, "lb", F_LB, 2_500_000_000, 3_200_000_000, 24 * H);
        _reg("EVC/LC-01", EVC, BATTERY_PACK, CONSUMPTION, "kg", F_KG, 0, 6_000_000_000, 36 * H);
        _reg("UTIL/RM-01", UTIL_U, ELECTRICITY, SUPPLY, "MWh", F_MWH, 5_000_000_000, 144_000_000_000, 36 * H);
        _reg("EVC/SM-01", EVC, ELECTRICITY, RECEIPT, "kWh", F_KWH, 0, 28_800_000_000, 36 * H);
        _reg("EVC/SM-02", EVC, ELECTRICITY, RECEIPT, "kWh", F_KWH, 0, 36_000_000_000, 36 * H);
        _reg("EVC/SM-03", EVC, ELECTRICITY, RECEIPT, "kWh", F_KWH, 0, 24_000_000_000, 36 * H);
        _reg("EVC/SM-04", EVC, ELECTRICITY, RECEIPT, "kWh", F_KWH, 0, 33_600_000_000, 36 * H);
        _reg("EVC/GT-01", EVC, VEHICLE_DELIVERY, SUPPLY, "vehicle", F_VEHICLE, 1_000, 10_000, 24 * H);
        _reg("DLR-D/RS-01", DEALER_D, VEHICLE_DELIVERY, RECEIPT, "vehicle", F_VEHICLE, 1_000, 10_000, 24 * H);
        // EVC/SM-02B (the paint-shop replacement meter) is known but registered only inside a test
        _key("EVC/SM-02B", EVC, ELECTRICITY, RECEIPT);

        // EXTRA devices, not in the demonstration
        _reg("MILL-A/WB-02", MILL_A, STEEL, SUPPLY, "short_ton", F_SHORT_TON, 2_000_000_000, 22_679_619_000, 24 * H);
        _reg("EVC/TS-02", EVC, STEEL, RECEIPT, "lb", F_LB, 2_000_000_000, 22_679_619_000, 24 * H);
        _reg("T/SUP-01", MILL_A, TEST_FLOW, SUPPLY, "unit", F_UNIT, 0, type(uint128).max, 1 * DAY);
        _reg("T/SUP-02", MILL_A, TEST_FLOW, SUPPLY, "unit", F_UNIT, 0, type(uint128).max, 1 * DAY);
        _reg("T/RCV-01", EVC, TEST_FLOW, RECEIPT, "unit", F_UNIT, 0, type(uint128).max, 1 * DAY);
        _reg("R/SUP-01", UTIL_U, TEST_RATIO, SUPPLY, "unit", F_UNIT, 0, type(uint128).max, 1 * DAY);
        _reg("R/RCV-01", EVC, TEST_RATIO, RECEIPT, "unit", F_UNIT, 0, type(uint128).max, 1 * DAY);
        _reg("C/INT-01", EVC, BATTERY_PACK, CONSUMPTION, "unit", F_UNIT, 0, type(uint128).max, 1 * DAY);
    }

    // ------------------------------------------------------------------ device helpers
    function _id(string memory devId) internal pure returns (bytes32) {
        return keccak256(bytes(devId));
    }

    function _key(string memory devId, address owner, bytes32 flow, uint8 side) internal returns (Dev memory d) {
        uint256 pk = uint256(keccak256(bytes(string.concat("GETS-demo-device:", devId))));
        d = Dev(pk, vm.addr(pk), owner, flow, side);
        devs[_id(devId)] = d;
        vm.label(d.addr, devId);
    }

    function _reg(
        string memory devId,
        address owner,
        bytes32 flow,
        uint8 side,
        string memory unit,
        uint256 factor,
        uint256 minMilli,
        uint256 maxMilli,
        uint64 maxLag
    ) internal returns (Dev memory d) {
        d = _key(devId, owner, flow, side);
        ledger.registerDevice(d.addr, owner, flow, GETSLedger.Side(side), unit, factor, minMilli, maxMilli, maxLag, devId);
    }

    function dev(string memory devId) internal view returns (Dev memory d) {
        d = devs[_id(devId)];
        require(d.addr != address(0), "fixture: unknown device id");
    }

    // ------------------------------------------------------------------ uploads
    struct Upload {
        address device;
        address counterparty;
        bytes32 refId;
        uint64 periodEnd;
        uint256 rawMicro;
        uint32 nReadings;
        bytes32 merkleRoot;
    }

    /// One upload with a single committed reading, period ending one minute before now.
    function _up(string memory devId, address cp, bytes32 ref, uint256 rawMicro) internal view returns (Upload memory u) {
        bytes memory reading = abi.encodePacked(devId, "|", ref, "|", vm.toString(rawMicro));
        bytes32[] memory leaves = new bytes32[](1);
        leaves[0] = leafHash(reading);
        u = Upload(dev(devId).addr, cp, ref, uint64(vm.getBlockTimestamp() - 60), rawMicro, 1, commitment(leaves));
    }

    /// Memory structs are references; copy before changing a field.
    function _copy(Upload memory u) internal pure returns (Upload memory) {
        return Upload(u.device, u.counterparty, u.refId, u.periodEnd, u.rawMicro, u.nReadings, u.merkleRoot);
    }

    /// The contract's duplicate key: keccak(device, counterparty, refId).
    function subKey(Upload memory u) internal pure virtual returns (bytes32) {
        return keccak256(abi.encodePacked(u.device, u.counterparty, u.refId));
    }

    function _digest(GETSLedger l, Upload memory u) internal view returns (bytes32) {
        return l.digest(u.device, u.counterparty, u.refId, u.periodEnd, u.rawMicro, u.nReadings, u.merkleRoot);
    }

    function _sign(uint256 pk, bytes32 digest_) internal pure returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, ethSigned(digest_));
        return abi.encodePacked(r, s, v);
    }

    function ethSigned(bytes32 h) internal pure returns (bytes32) {
        return keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", h));
    }

    function _call(address sender, Upload memory u, bytes memory sig) internal returns (uint256 id) {
        vm.prank(sender);
        id = ledger.submit(u.device, u.counterparty, u.refId, u.periodEnd, u.rawMicro, u.nReadings, u.merkleRoot, sig);
    }

    /// Submit as the device's owner, signed with the device's own key; must be accepted.
    function _send(string memory devId, Upload memory u) internal returns (uint256 id) {
        Dev memory d = dev(devId);
        id = _call(d.owner, u, _sign(d.key, _digest(ledger, u)));
        assertGt(id, 0, string.concat("upload rejected: ", devId));
    }

    function _send(string memory devId, address cp, bytes32 ref, uint256 rawMicro) internal returns (uint256) {
        return _send(devId, _up(devId, cp, ref, rawMicro));
    }

    struct Rejection {
        bool found;
        address sender;
        address device;
        address signer;
        bytes32 refId;
        string reason;
    }

    bytes32 internal constant REJECTED_TOPIC = keccak256("SubmissionRejected(address,address,address,bytes32,string)");

    /// Submit and require a rejection: returns the decoded SubmissionRejected event and checks that nothing
    /// was stored and the (device, refId) pair was not consumed.
    function _reject(address sender, Upload memory u, bytes memory sig) internal returns (Rejection memory rj) {
        uint256 before = ledger.recordCount();
        bool consumedBefore = ledger.submitted(subKey(u));
        vm.recordLogs();
        uint256 id = _call(sender, u, sig);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(id, 0, "expected a rejection (id 0)");
        assertEq(ledger.recordCount(), before, "a rejected upload must not store a record");
        assertEq(ledger.submitted(subKey(u)), consumedBefore,
            "a rejected upload must not consume the (device, counterparty, refId) slot");
        uint256 nRej;
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].emitter == address(ledger) && logs[i].topics[0] == REJECTED_TOPIC) {
                nRej++;
                rj.found = true;
                rj.sender = address(uint160(uint256(logs[i].topics[1])));
                rj.device = address(uint160(uint256(logs[i].topics[2])));
                (rj.signer, rj.refId, rj.reason) = abi.decode(logs[i].data, (address, bytes32, string));
            }
        }
        assertEq(nRej, 1, "exactly one SubmissionRejected event");
        assertEq(logs.length, 1, "a rejection emits nothing else");
        assertEq(rj.sender, sender);
        assertEq(rj.device, u.device);
        assertEq(rj.refId, u.refId);
    }

    function _rejectReason(address sender, Upload memory u, bytes memory sig) internal returns (string memory) {
        return _reject(sender, u, sig).reason;
    }

    // ------------------------------------------------------------------ records and matches
    function status(uint256 id) internal view returns (uint16) {
        return ledger.getRecord(id).status;
    }

    function key(bytes32 flow, address supplier, address buyer, bytes32 ref) internal pure returns (bytes32) {
        return keccak256(abi.encodePacked(flow, supplier, buyer, ref));
    }

    function matchState(bytes32 k) internal view returns (GETSLedger.MatchState memory m, uint256[] memory ids) {
        (m, ids) = ledger.getMatch(k);
    }

    function assertStatus(uint256 id, uint16 expected) internal view {
        assertEq(uint256(status(id)), uint256(expected), string.concat("status of record ", vm.toString(id)));
    }

    // ------------------------------------------------------------------ Merkle rules (as in the notebook, section 4)
    // leaf = keccak(0x00 || reading); node = keccak(0x01 || min(a,b) || max(a,b)); an odd node is carried up;
    // commitment = keccak(0x02 || uint32 n || root).
    function leafHash(bytes memory reading) internal pure returns (bytes32) {
        return keccak256(abi.encodePacked(bytes1(0x00), reading));
    }

    function nodeHash(bytes32 a, bytes32 b) internal pure returns (bytes32) {
        return a < b ? keccak256(abi.encodePacked(bytes1(0x01), a, b)) : keccak256(abi.encodePacked(bytes1(0x01), b, a));
    }

    function nextLevel(bytes32[] memory cur) internal pure returns (bytes32[] memory nxt) {
        nxt = new bytes32[]((cur.length + 1) / 2);
        for (uint256 i = 0; i < cur.length; i += 2) {
            nxt[i / 2] = i + 1 < cur.length ? nodeHash(cur[i], cur[i + 1]) : cur[i];
        }
    }

    function treeRoot(bytes32[] memory leaves) internal pure returns (bytes32) {
        require(leaves.length > 0, "empty tree");
        bytes32[] memory cur = leaves;
        while (cur.length > 1) cur = nextLevel(cur);
        return cur[0];
    }

    function commitWithCount(uint32 n, bytes32 root) internal pure returns (bytes32) {
        return keccak256(abi.encodePacked(bytes1(0x02), n, root));
    }

    function commitment(bytes32[] memory leaves) internal pure returns (bytes32) {
        return commitWithCount(uint32(leaves.length), treeRoot(leaves));
    }

    function proofFor(bytes32[] memory leaves, uint256 index) internal pure returns (bytes32[] memory proof) {
        bytes32[] memory buf = new bytes32[](64);
        uint256 len;
        bytes32[] memory cur = leaves;
        uint256 i = index;
        while (cur.length > 1) {
            uint256 sib = i ^ 1;
            if (sib < cur.length) buf[len++] = cur[sib];
            i /= 2;
            cur = nextLevel(cur);
        }
        proof = new bytes32[](len);
        for (uint256 k = 0; k < len; k++) proof[k] = buf[k];
    }

    /// Reading lines in the notebook's text format (pack-line load cell), one per index.
    function packReadings(uint256 n) internal pure returns (bytes[] memory r) {
        r = new bytes[](n);
        for (uint256 i = 0; i < n; i++) {
            r[i] = abi.encodePacked(
                "EVC/LC-01|2023-09-12T", i < 10 ? "0" : "", vm.toString(i % 24), ":00:00Z|PK23-", vm.toString(10000 + i),
                "|mass_kg=623.", vm.toString(i % 10)
            );
        }
    }

    function hashLeaves(bytes[] memory readings) internal pure returns (bytes32[] memory h) {
        h = new bytes32[](readings.length);
        for (uint256 i = 0; i < readings.length; i++) h[i] = leafHash(readings[i]);
    }
}
