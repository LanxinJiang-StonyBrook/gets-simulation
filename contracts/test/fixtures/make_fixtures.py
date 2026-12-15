"""Build the Foundry test fixtures from the notebook's chain export.

    python test/fixtures/make_fixtures.py [path/to/GETS_ledger_data.json]

Writes (never overwrites without --force):
  test/fixtures/merkle_vectors.json  commitments and proofs computed with the notebook's leaf/node/commitment
                                     rules for real records with n = 3, 4, 5, 12, 25, 96 and for n = 1, 2
  test/fixtures/chain_replay.json    every transaction of the notebook run (calldata, sender, block time,
                                     outcome) and the final state of every record, for ChainReplay.t.sol

The Merkle functions below are copied from the notebook (section 4). The script checks them against every
on-chain commitment in the export before writing anything.
"""
import json
import sys
from datetime import datetime, timedelta
from pathlib import Path

from eth_abi import encode
from eth_utils import keccak

HERE = Path(__file__).resolve().parent
DEFAULT_DATA = HERE.parents[2] / "output" / "GETS_ledger_data.json"
ABI_PATH = HERE.parents[1] / "out" / "GETSLedger.sol" / "GETSLedger.json"


# ---------------------------------------------------------------- notebook section 4, verbatim
def leaf_hash(s):
    return keccak(b"\x00" + s.encode())

def node_hash(a, b):
    return keccak(b"\x01" + min(a, b) + max(a, b))

def merkle_levels(leaves):
    levels = [[leaf_hash(s) for s in leaves]]
    while len(levels[-1]) > 1:
        cur, nxt = levels[-1], []
        for i in range(0, len(cur), 2):
            nxt.append(node_hash(cur[i], cur[i + 1]) if i + 1 < len(cur) else cur[i])
        levels.append(nxt)
    return levels

def commitment(leaves):
    """What goes on-chain: binds the tree root and the number of readings."""
    return keccak(b"\x02" + len(leaves).to_bytes(4, "big") + merkle_levels(leaves)[-1][0])

def merkle_proof(leaves, i):
    proof = []
    for level in merkle_levels(leaves)[:-1]:
        sib = i ^ 1
        if sib < len(level):
            proof.append(level[sib])
        i //= 2
    return proof


# ---------------------------------------------------------------- the export's compact leaf format
def expand_leaves(dev, c):
    if c["k"] == "raw":
        return c["v"]
    base = datetime.fromisoformat(c["d"])
    if c["k"] == "util":
        return [f"UTIL/RM-01|{(base + timedelta(minutes=15 * i)).strftime('%Y-%m-%dT%H:%MZ')}|interval_kWh={v}"
                for i, v in enumerate(c["v"])]
    return [f"{dev}|{(base + timedelta(hours=i)).strftime('%Y-%m-%dT%H:%MZ')}|register_kWh={v}" for i, v in enumerate(c["v"])]


def b32(text):
    raw = text.encode()
    assert len(raw) <= 32, text
    return raw.ljust(32, b"\0")


def hx(b):
    return "0x" + bytes(b).hex()


def calldata(abi, fn, args):
    item = next(x for x in abi if x.get("type") == "function" and x["name"] == fn)
    types = [i["type"] for i in item["inputs"]]
    sel = keccak(text=f"{fn}({','.join(types)})")[:4]
    vals = []
    for inp in item["inputs"]:
        v = args[inp["name"]]
        if inp["type"] == "bytes32":
            v = bytes.fromhex(v[2:]) if isinstance(v, str) and v.startswith("0x") and len(v) == 66 else b32(v)
        elif inp["type"] == "bytes":
            v = bytes.fromhex(v[2:])
        elif inp["type"].endswith("[]"):
            v = [int(x) for x in v]
        elif inp["type"].startswith("uint"):
            v = int(v)
        vals.append(v)
    return sel + encode(types, vals)


def main():
    force = "--force" in sys.argv
    paths = [a for a in sys.argv[1:] if not a.startswith("--")]
    data_path = Path(paths[0]) if paths else DEFAULT_DATA
    d = json.loads(data_path.read_text())
    abi = json.loads(ABI_PATH.read_text())["abi"]

    # 1. the copied Merkle rules reproduce every on-chain commitment
    leaves_of = {}
    for r in d["records"]:
        lv = expand_leaves(r["dev"], r["leaves"])
        assert len(lv) == r["n"], ("count", r["id"])
        assert hx(commitment(lv)) == r["root"], ("commitment", r["id"])
        leaves_of[r["id"]] = lv
    print(f"commitments reproduced for all {len(d['records'])} records")

    # 2. Merkle vectors
    cases = []
    for n in (3, 4, 5, 12, 25, 96):
        r = next(x for x in d["records"] if x["n"] == n)
        lv = leaves_of[r["id"]]
        cases.append(dict(source=f"record {r['id']} ({r['dev']} {r['ref']})", recordId=r["id"], n=n, leaves=lv,
                          commitment=r["root"], proofs=[[hx(p) for p in merkle_proof(lv, i)] for i in range(n)]))
    base = leaves_of[cases[3]["recordId"]]          # a 12-reading pallet shipment
    for n in (1, 2):
        lv = base[:n]
        cases.append(dict(source=f"first {n} reading(s) of record {cases[3]['recordId']} (synthetic)", recordId=0, n=n,
                          leaves=lv, commitment=hx(commitment(lv)), proofs=[[hx(p) for p in merkle_proof(lv, i)] for i in range(n)]))
    cases.sort(key=lambda c: c["n"])
    merkle = {"note": "computed with the notebook's leaf_hash/node_hash/commitment/merkle_proof", "cases": cases}

    # 3. chain replay
    txs = [t for t in d["txs"] if t["fn"] != "deploy"]
    rep = dict(contract=d["meta"]["contract"], chainId=d["meta"]["chainId"],
               deployer=next(t["frm"] for t in d["txs"] if t["fn"] == "deploy"),
               t=[], frm=[], data=[], expectId=[], expectReason=[], expectSigner=[])
    for t in txs:
        rep["t"].append(t["t"])
        rep["frm"].append(t["frm"])
        rep["data"].append(hx(calldata(abi, t["fn"], t["args"])))
        acc = [e for e in t["events"] if e["name"] == "RecordAccepted"]
        rej = [e for e in t["events"] if e["name"] == "SubmissionRejected"]
        rep["expectId"].append(acc[0]["args"]["id"] if acc else 0)
        rep["expectReason"].append(rej[0]["args"]["reason"] if rej else "")
        rep["expectSigner"].append(rej[0]["args"]["signer"] if rej else "0x" + "00" * 20)
    recs = sorted(d["records"], key=lambda r: r["id"])
    assert [r["id"] for r in recs] == list(range(1, len(recs) + 1))
    resolved = {x["id"]: x["accepted"] for x in d["resolutions"]}   # latest resolution wins
    rep.update(recStatus=[r["status"] for r in recs], recCanon=[int(r["canon"]) for r in recs],
               recRaw=[int(r["raw"]) for r in recs], recRoot=[r["root"] for r in recs], recN=[r["n"] for r in recs],
               recResolved=[int(resolved.get(r["id"], 0)) for r in recs])
    addr = {x["id"]: x["addr"] for x in d["devices"]}
    miss = d.get("missing", [])
    rep.update(missDev=[addr[m["dev"]] for m in miss], missPe=[m["pe"] for m in miss],
               missState=[2 if m.get("resolved_tx") else 1 for m in miss])
    rep.update(expectAccepted=sum(1 for t in txs for e in t["events"] if e["name"] == "RecordAccepted"),
               expectRejected=sum(1 for x in rep["expectReason"] if x))
    print(f"{len(txs)} transactions, {len(recs)} records, {rep['expectRejected']} rejections, {len(miss)} missing periods")

    for name, obj in (("merkle_vectors.json", merkle), ("chain_replay.json", rep)):
        out = HERE / name
        if out.exists() and not force:
            print(f"{out.name} exists; leaving it (use --force to rebuild)")
            continue
        out.write_text(json.dumps(obj, indent=1 if name.startswith("merkle") else None))
        print("wrote", out)


if __name__ == "__main__":
    main()
