// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @title GETSLedger
/// @notice Ledger for the GHG Emission Tracking System (GETS) demonstration.
///         Registered companies submit activity data (material and energy flows, vehicle deliveries)
///         measured by registered IoT devices. Each submission carries the device's signature and a
///         commitment to the raw readings kept off-chain (Merkle root bound to the reading count).
///         The contract applies five rules:
///           1. Source verification: the sender must be a registered company, the device must be
///              registered and owned by the sender, and the data must carry that device's signature.
///           2. Range check: the normalized value must fall inside the device's plausible range;
///              otherwise the record is stored with a warning.
///           3. Timeliness: a record submitted later than the device's allowed lag is stored with a
///              warning; a period ending more than CLOCK_SKEW after the block time is rejected.
///           4. Cross-party matching: supplier-side and buyer-side records for the same shipment or day,
///              between the same two companies, are compared within a tolerance.
///           5. Completeness: a match group still missing records after the flow's closing lag, and a
///              scheduled upload that never arrives, can be flagged by anyone.
///         Rejected attempts store no record but are logged as events, so the attempt stays on-chain.
///         An auditor can also flag a record from analytics outside these rules. The auditor resolves
///         flagged records by appending an accepted value and a hash of the evidence; the original
///         record is never changed.
contract GETSLedger {
    // ---------------------------------------------------------------- types
    enum Role { None, Participant, Auditor }
    enum Side { Supply, Receipt, Consumption }

    // record status bit flags
    uint16 public constant ACCEPTED   = 1;
    uint16 public constant FLAG_RANGE = 2;
    uint16 public constant FLAG_LATE  = 4;
    uint16 public constant MATCHED    = 8;
    uint16 public constant MISMATCH   = 16;
    uint16 public constant RESOLVED   = 32;
    uint16 public constant INCOMPLETE = 64;
    uint16 public constant FLAG_AUDIT = 128;

    uint64 public constant CLOCK_SKEW = 3600;   // seconds a period end may lie ahead of block time

    struct Company {
        string name;
        Role role;
        bool active;
    }

    struct Device {
        address owner;          // company account allowed to submit this device's data
        bytes32 flow;           // e.g. "STEEL", "BATTERY_MODULE", "BATTERY_PACK", "ELECTRICITY"
        Side side;
        string unit;            // native unit of the submitted value, e.g. "short_ton"
        uint256 toCanonicalE5;  // canonical units (g, Wh or vehicles) per native unit, x 1e5
        uint256 minCanonMilli;  // plausible range per submission, canonical units x 1e3
        uint256 maxCanonMilli;
        uint64 maxLag;          // seconds allowed between period end and submission
        bool active;
        string label;
    }

    struct Record {
        address device;
        address counterparty;   // the other company in the transaction (none for internal flows)
        bytes32 flow;
        Side side;
        bytes32 refId;          // shipment (bill of lading) id or day id
        uint64 periodEnd;       // end of the measurement period (unix time)
        uint64 submittedAt;     // block time of the submission
        uint256 rawMicro;       // value in the device's native unit, x 1e6
        uint256 canonMilli;     // value in canonical units, x 1e3
        uint32 nReadings;       // number of raw readings behind the value
        bytes32 merkleRoot;     // keccak(0x02 || nReadings || root of the raw readings)
        uint16 status;
    }

    struct FlowRule {
        uint32 expectedSupply;   // supplier-side records needed before matching
        uint32 expectedReceipt;  // buyer-side records needed before matching
        uint32 toleranceBps;     // allowed difference, basis points of the larger side
        uint32 expectedRatioBps; // expected buyer/supplier ratio (10,000 = equal)
        uint64 closeLag;         // seconds after the last period end before an open group can be closed
        bool exists;
    }

    struct MatchState {
        uint256 supplyMilli;
        uint256 receiptMilli;
        uint32 supplyCount;
        uint32 receiptCount;
        uint64 lastPeriodEnd;
        FlowRule rule;           // snapshot taken when the group opens; later rule changes do not apply
        bool opened;
        bool settled;
    }

    /// Expected uploads of one device: period k ends at start + (k + 1) * period, for k < count.
    /// If mask is empty every period is expected; otherwise bit k of the mask says so (a calendar).
    struct Schedule {
        uint64 start;
        uint64 period;
        uint32 count;
        uint256[] mask;
        bool exists;
    }

    // ---------------------------------------------------------------- storage
    address public admin;
    mapping(address => Company) public companies;
    mapping(address => Device) public devices;
    mapping(bytes32 => FlowRule) public flowRules;
    mapping(bytes32 => MatchState) internal matches;        // key = matchKey(flow, supplier, buyer, refId)
    mapping(bytes32 => uint256[]) internal matchRecordIds;
    mapping(bytes32 => bool) public submitted;              // key = keccak(device, counterparty, refId)
    mapping(uint256 => uint256) public resolvedValue;       // record id => accepted canonMilli (latest)
    mapping(address => Schedule) internal schedules;
    mapping(address => mapping(uint64 => bool)) public reported;   // device => period end => record accepted
    mapping(address => mapping(uint64 => uint8)) public missing;   // device => period end => 1 flagged, 2 resolved
    Record[] internal records;                              // record id = index + 1

    // ---------------------------------------------------------------- events
    event CompanyRegistered(address indexed account, string name, Role role);
    event CompanyDeactivated(address indexed account);
    event DeviceRegistered(address indexed device, address indexed owner, bytes32 flow, Side side, string unit, string label);
    event DeviceDeactivated(address indexed device);
    event FlowRuleSet(bytes32 indexed flow, uint32 expectedSupply, uint32 expectedReceipt, uint32 toleranceBps, uint32 expectedRatioBps, uint64 closeLag);
    event ScheduleSet(address indexed device, uint64 start, uint64 period, uint32 count, uint32 expectedPeriods);
    event RecordAccepted(uint256 indexed id, address indexed device, bytes32 indexed flow, bytes32 refId, address counterparty, uint256 canonMilli, bytes32 merkleRoot);
    event SubmissionRejected(address indexed sender, address indexed device, address signer, bytes32 refId, string reason);
    event RangeWarning(uint256 indexed id, address indexed device, uint256 canonMilli, uint256 minCanonMilli, uint256 maxCanonMilli);
    event LateWarning(uint256 indexed id, address indexed device, uint64 periodEnd, uint64 submittedAt);
    event Matched(bytes32 indexed key, bytes32 indexed flow, bytes32 refId, uint256 supplyMilli, uint256 receiptMilli, uint256 diffBps);
    event Mismatch(bytes32 indexed key, bytes32 indexed flow, bytes32 refId, uint256 supplyMilli, uint256 receiptMilli, uint256 diffBps);
    event Incomplete(bytes32 indexed key, bytes32 indexed flow, bytes32 refId, uint32 supplyCount, uint32 receiptCount);
    event PeriodMissing(address indexed device, uint32 period, uint64 periodEnd);
    event AuditFlagged(uint256 indexed id, address indexed auditor, bytes32 evidenceHash, string note);
    event Resolved(uint256 indexed id, address indexed auditor, uint256 originalMilli, uint256 acceptedMilli, bytes32 evidenceHash, string note);
    event MissingResolved(address indexed device, uint32 period, address indexed auditor, bytes32 evidenceHash, string note);

    modifier onlyAdmin() {
        require(msg.sender == admin, "GETS: admin only");
        _;
    }

    modifier onlyAuditor() {
        require(companies[msg.sender].role == Role.Auditor && companies[msg.sender].active, "GETS: auditor only");
        _;
    }

    constructor() {
        admin = msg.sender;
    }

    // ---------------------------------------------------------------- administration
    function registerCompany(address account, string calldata name, Role role) external onlyAdmin {
        require(account != address(0) && role != Role.None, "GETS: bad company");
        require(companies[account].role == Role.None, "GETS: company exists");
        companies[account] = Company(name, role, true);
        emit CompanyRegistered(account, name, role);
    }

    function deactivateCompany(address account) external onlyAdmin {
        require(companies[account].active, "GETS: not active");
        companies[account].active = false;
        emit CompanyDeactivated(account);
    }

    function registerDevice(
        address device,
        address owner,
        bytes32 flow,
        Side side,
        string calldata unit,
        uint256 toCanonicalE5,
        uint256 minCanonMilli,
        uint256 maxCanonMilli,
        uint64 maxLag,
        string calldata label
    ) external onlyAdmin {
        require(device != address(0), "GETS: zero device");
        require(devices[device].owner == address(0), "GETS: device exists");
        require(companies[owner].role == Role.Participant && companies[owner].active, "GETS: owner not a participant");
        require(toCanonicalE5 > 0 && minCanonMilli <= maxCanonMilli, "GETS: bad unit or range");
        require(side == Side.Consumption || flowRules[flow].exists, "GETS: no matching rule for flow");
        devices[device] = Device(owner, flow, side, unit, toCanonicalE5, minCanonMilli, maxCanonMilli, maxLag, true, label);
        emit DeviceRegistered(device, owner, flow, side, unit, label);
    }

    function deactivateDevice(address device) external onlyAdmin {
        require(devices[device].active, "GETS: not active");
        devices[device].active = false;
        emit DeviceDeactivated(device);
    }

    function setFlowRule(bytes32 flow, uint32 expectedSupply, uint32 expectedReceipt, uint32 toleranceBps,
                         uint32 expectedRatioBps, uint64 closeLag) external onlyAdmin {
        require(expectedSupply > 0 && expectedReceipt > 0, "GETS: both sides needed");
        require(toleranceBps <= 10000 && expectedRatioBps > 0, "GETS: bad tolerance or ratio");
        flowRules[flow] = FlowRule(expectedSupply, expectedReceipt, toleranceBps, expectedRatioBps, closeLag, true);
        emit FlowRuleSet(flow, expectedSupply, expectedReceipt, toleranceBps, expectedRatioBps, closeLag);
    }

    /// @notice Register when a device must report (e.g. every day for a meter, every production day for a
    ///         pack line). Can be set once per device.
    function setSchedule(address device, uint64 start, uint64 period, uint32 count, uint256[] calldata mask) external onlyAdmin {
        require(devices[device].owner != address(0), "GETS: unknown device");
        require(!schedules[device].exists, "GETS: schedule exists");
        require(period > 0 && count > 0, "GETS: bad schedule");
        require(mask.length == 0 || mask.length * 256 >= count, "GETS: mask too short");
        Schedule storage s = schedules[device];
        s.start = start;
        s.period = period;
        s.count = count;
        s.mask = mask;
        s.exists = true;
        uint32 expected;
        for (uint32 k = 0; k < count; k++) {
            if (_expected(s, k)) expected++;
        }
        emit ScheduleSet(device, start, period, count, expected);
    }

    // ---------------------------------------------------------------- submission
    /// @notice Submit one period (or one shipment) of activity data measured by `device`.
    /// @param counterparty The other company in the transaction; address(0) for internal flows.
    /// @param sig The device's signature over digest(device, counterparty, refId, periodEnd, rawMicro, nReadings, merkleRoot).
    /// @return id The record id, or 0 when the submission is rejected.
    function submit(
        address device,
        address counterparty,
        bytes32 refId,
        uint64 periodEnd,
        uint256 rawMicro,
        uint32 nReadings,
        bytes32 merkleRoot,
        bytes calldata sig
    ) external returns (uint256 id) {
        address signer = _recover(digest(device, counterparty, refId, periodEnd, rawMicro, nReadings, merkleRoot), sig);
        // Rule 1: source verification
        if (companies[msg.sender].role != Role.Participant || !companies[msg.sender].active) {
            emit SubmissionRejected(msg.sender, device, signer, refId, "UNAUTHORIZED_SENDER");
            return 0;
        }
        Device storage d = devices[device];
        if (!d.active) {
            emit SubmissionRejected(msg.sender, device, signer, refId, "UNREGISTERED_DEVICE");
            return 0;
        }
        if (signer != device) {
            emit SubmissionRejected(msg.sender, device, signer, refId, "INVALID_SIGNATURE");
            return 0;
        }
        if (d.owner != msg.sender) {
            emit SubmissionRejected(msg.sender, device, signer, refId, "NOT_DEVICE_OWNER");
            return 0;
        }
        // Rule 3 (first half): a period that has not ended cannot be reported
        if (uint256(periodEnd) > block.timestamp + CLOCK_SKEW) {
            emit SubmissionRejected(msg.sender, device, signer, refId, "FUTURE_PERIOD");
            return 0;
        }
        bytes32 subKey = keccak256(abi.encodePacked(device, counterparty, refId));
        if (submitted[subKey]) {
            emit SubmissionRejected(msg.sender, device, signer, refId, "DUPLICATE");
            return 0;
        }
        bytes32 key;
        if (d.side == Side.Consumption) {
            if (counterparty != address(0)) {
                emit SubmissionRejected(msg.sender, device, signer, refId, "BAD_COUNTERPARTY");
                return 0;
            }
        } else {
            if (counterparty == msg.sender || companies[counterparty].role != Role.Participant) {
                emit SubmissionRejected(msg.sender, device, signer, refId, "BAD_COUNTERPARTY");
                return 0;
            }
            key = d.side == Side.Supply
                ? matchKey(d.flow, msg.sender, counterparty, refId)
                : matchKey(d.flow, counterparty, msg.sender, refId);
            if (matches[key].settled) {
                emit SubmissionRejected(msg.sender, device, signer, refId, "MATCH_SETTLED");
                return 0;
            }
        }
        submitted[subKey] = true;
        reported[device][periodEnd] = true;

        // normalize the native value to canonical units, 3 decimals
        uint256 canonMilli = (rawMicro * d.toCanonicalE5) / 1e8;

        records.push(Record({
            device: device,
            counterparty: counterparty,
            flow: d.flow,
            side: d.side,
            refId: refId,
            periodEnd: periodEnd,
            submittedAt: uint64(block.timestamp),
            rawMicro: rawMicro,
            canonMilli: canonMilli,
            nReadings: nReadings,
            merkleRoot: merkleRoot,
            status: ACCEPTED
        }));
        id = records.length;
        Record storage r = records[id - 1];
        emit RecordAccepted(id, device, d.flow, refId, counterparty, canonMilli, merkleRoot);

        // Rule 2: range check
        if (canonMilli < d.minCanonMilli || canonMilli > d.maxCanonMilli) {
            r.status |= FLAG_RANGE;
            emit RangeWarning(id, device, canonMilli, d.minCanonMilli, d.maxCanonMilli);
        }
        // Rule 3 (second half): timeliness
        if (block.timestamp > uint256(periodEnd) + d.maxLag) {
            r.status |= FLAG_LATE;
            emit LateWarning(id, device, periodEnd, uint64(block.timestamp));
        }
        // Rule 4: cross-party matching
        if (d.side != Side.Consumption) {
            _match(key, d.flow, refId, d.side, canonMilli, periodEnd, id);
        }
    }

    function _match(bytes32 key, bytes32 flow, bytes32 refId, Side side, uint256 canonMilli, uint64 periodEnd, uint256 id) internal {
        MatchState storage m = matches[key];
        if (!m.opened) {
            m.opened = true;
            m.rule = flowRules[flow];
        }
        matchRecordIds[key].push(id);
        if (side == Side.Supply) {
            m.supplyMilli += canonMilli;
            m.supplyCount += 1;
        } else {
            m.receiptMilli += canonMilli;
            m.receiptCount += 1;
        }
        if (periodEnd > m.lastPeriodEnd) m.lastPeriodEnd = periodEnd;
        if (m.supplyCount < m.rule.expectedSupply || m.receiptCount < m.rule.expectedReceipt) {
            return;
        }
        m.settled = true;
        // compare receipt with supply x expected ratio, both scaled by 1e4, without rounding
        uint256 expected = m.supplyMilli * m.rule.expectedRatioBps;
        uint256 got = m.receiptMilli * 10000;
        uint256 hi = expected > got ? expected : got;
        uint256 diff = expected > got ? expected - got : got - expected;
        uint256 diffBps = hi == 0 ? 0 : (diff * 10000 + hi - 1) / hi;      // rounded up, for display
        bool ok = diff * 10000 <= uint256(m.rule.toleranceBps) * hi;        // exact comparison
        uint16 flag = ok ? MATCHED : MISMATCH;
        uint256[] storage ids = matchRecordIds[key];
        for (uint256 i = 0; i < ids.length; i++) {
            records[ids[i] - 1].status |= flag;
        }
        if (ok) {
            emit Matched(key, flow, refId, m.supplyMilli, m.receiptMilli, diffBps);
        } else {
            emit Mismatch(key, flow, refId, m.supplyMilli, m.receiptMilli, diffBps);
        }
    }

    /// @notice Rule 5: close a match group that is still missing records after the closing lag.
    ///         Anyone may call it; every record in the group is flagged INCOMPLETE.
    function closeMatch(bytes32 flow, address supplier, address buyer, bytes32 refId) external {
        bytes32 key = matchKey(flow, supplier, buyer, refId);
        MatchState storage m = matches[key];
        require(m.opened && !m.settled, "GETS: group not open");
        require(block.timestamp > uint256(m.lastPeriodEnd) + m.rule.closeLag, "GETS: closing lag not over");
        m.settled = true;
        uint256[] storage ids = matchRecordIds[key];
        for (uint256 i = 0; i < ids.length; i++) {
            records[ids[i] - 1].status |= INCOMPLETE;
        }
        emit Incomplete(key, flow, refId, m.supplyCount, m.receiptCount);
    }

    /// @notice Rule 5: flag a scheduled period for which the device reported nothing within its lag.
    ///         Anyone may call it. A late upload afterwards is still accepted, with a late warning.
    function closePeriod(address device, uint32 k) external {
        Schedule storage s = schedules[device];
        require(s.exists && k < s.count && _expected(s, k), "GETS: period not scheduled");
        uint64 pe = s.start + (uint64(k) + 1) * s.period;
        require(!reported[device][pe], "GETS: period reported");
        require(missing[device][pe] == 0, "GETS: already flagged");
        require(block.timestamp > uint256(pe) + devices[device].maxLag, "GETS: lag not over");
        missing[device][pe] = 1;
        emit PeriodMissing(device, k, pe);
    }

    // ---------------------------------------------------------------- audit
    /// @notice An auditor flags a record from evidence outside the five rules (e.g. a mass balance).
    function auditFlag(uint256 id, bytes32 evidenceHash, string calldata note) external onlyAuditor {
        require(id > 0 && id <= records.length, "GETS: unknown record");
        require(evidenceHash != bytes32(0), "GETS: no evidence");
        records[id - 1].status |= FLAG_AUDIT;
        emit AuditFlagged(id, msg.sender, evidenceHash, note);
    }

    /// @notice An auditor records the value accepted after investigating a flagged record, with a hash of
    ///         the evidence (re-weigh ticket, calibration certificate, maintenance log) kept off-chain.
    ///         The original record is not changed; each resolution is a separate event.
    function resolve(uint256 id, uint256 acceptedMilli, bytes32 evidenceHash, string calldata note) external onlyAuditor {
        require(id > 0 && id <= records.length, "GETS: unknown record");
        require(evidenceHash != bytes32(0), "GETS: no evidence");
        Record storage r = records[id - 1];
        require(r.status & (FLAG_RANGE | FLAG_LATE | MISMATCH | INCOMPLETE | FLAG_AUDIT) != 0, "GETS: record not flagged");
        r.status |= RESOLVED;
        resolvedValue[id] = acceptedMilli;
        emit Resolved(id, msg.sender, r.canonMilli, acceptedMilli, evidenceHash, note);
    }

    /// @notice An auditor closes a missing period with the evidence of what happened.
    function resolveMissing(address device, uint32 k, bytes32 evidenceHash, string calldata note) external onlyAuditor {
        Schedule storage s = schedules[device];
        require(s.exists && k < s.count, "GETS: period not scheduled");
        uint64 pe = s.start + (uint64(k) + 1) * s.period;
        require(missing[device][pe] == 1, "GETS: period not flagged");
        require(evidenceHash != bytes32(0), "GETS: no evidence");
        missing[device][pe] = 2;
        emit MissingResolved(device, k, msg.sender, evidenceHash, note);
    }

    // ---------------------------------------------------------------- views
    function recordCount() external view returns (uint256) {
        return records.length;
    }

    function getRecord(uint256 id) external view returns (Record memory) {
        require(id > 0 && id <= records.length, "GETS: unknown record");
        return records[id - 1];
    }

    function getMatch(bytes32 key) external view returns (MatchState memory, uint256[] memory) {
        return (matches[key], matchRecordIds[key]);
    }

    function getSchedule(address device) external view returns (Schedule memory) {
        return schedules[device];
    }

    function matchKey(bytes32 flow, address supplier, address buyer, bytes32 refId) public pure returns (bytes32) {
        return keccak256(abi.encodePacked(flow, supplier, buyer, refId));
    }

    /// @notice Digest a device signs for one submission. Binding the contract address and chain id
    ///         prevents a signed reading from being replayed on another ledger.
    function digest(
        address device,
        address counterparty,
        bytes32 refId,
        uint64 periodEnd,
        uint256 rawMicro,
        uint32 nReadings,
        bytes32 merkleRoot
    ) public view returns (bytes32) {
        return keccak256(abi.encodePacked(address(this), block.chainid, device, counterparty, refId, periodEnd,
                                          rawMicro, nReadings, merkleRoot));
    }

    /// @notice Verify that one raw reading (kept off-chain) belongs to an on-chain record.
    ///         Leaves are keccak256(0x00 || reading); nodes are keccak256(0x01 || min(a,b) || max(a,b));
    ///         an odd node is carried up unchanged. The stored commitment is
    ///         keccak256(0x02 || uint32 nReadings || tree root): the count the device signed is part of the
    ///         commitment, so a proof checked against a different count fails. Whether the tree really has
    ///         that many leaves is checked off-chain, by rebuilding the tree from all readings.
    function verifyReading(uint256 id, bytes calldata reading, bytes32[] calldata proof) external view returns (bool) {
        require(id > 0 && id <= records.length, "GETS: unknown record");
        bytes32 h = keccak256(abi.encodePacked(bytes1(0x00), reading));
        for (uint256 i = 0; i < proof.length; i++) {
            bytes32 p = proof[i];
            h = h < p
                ? keccak256(abi.encodePacked(bytes1(0x01), h, p))
                : keccak256(abi.encodePacked(bytes1(0x01), p, h));
        }
        Record storage r = records[id - 1];
        return keccak256(abi.encodePacked(bytes1(0x02), r.nReadings, h)) == r.merkleRoot;
    }

    // ---------------------------------------------------------------- internal
    function _expected(Schedule storage s, uint32 k) internal view returns (bool) {
        if (s.mask.length == 0) return true;
        return (s.mask[k / 256] >> (k % 256)) & 1 == 1;
    }

    function _recover(bytes32 hash, bytes calldata sig) internal pure returns (address) {
        if (sig.length != 65) return address(0);
        bytes32 r;
        bytes32 s;
        uint8 v;
        assembly {
            r := calldataload(sig.offset)
            s := calldataload(add(sig.offset, 32))
            v := byte(0, calldataload(add(sig.offset, 64)))
        }
        if (v < 27) v += 27;
        if (v != 27 && v != 28) return address(0);
        // reject malleable signatures (upper-half s)
        if (uint256(s) > 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0) return address(0);
        bytes32 ethHash = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", hash));
        return ecrecover(ethHash, v, r, s);
    }
}
