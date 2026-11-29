#!/usr/bin/env python3
"""A scripted Electrum server that lies, for HostileServerTests.

It speaks enough of protocol 1.6 for the app to connect, passes the chain check with the
real checkpoint header, and then does what the chosen scenario says. No node behind it and
nothing leaves localhost. Only public chain data and the public BIP84 test wallet are involved.

Usage: hostile-server.py [port]. TLS on `port`, and on port + 1 a plain HTTP control channel:
    GET /scenario/<name>/<wallet receive script, hex>   selects a scenario, returns its name
    GET /seen                                           the methods asked for so far
"""
import hashlib
import http.server
import json
import os
import socket
import socketserver
import ssl
import struct
import subprocess
import sys
import tempfile
import threading
import time

# Knots' checkpoint block 961640, the one header the app verifies.
CHECKPOINT = bytes.fromhex(
    "000000a0657e02138733654183a2c7320d85ca9d743fe139c4bb01000000000000000000c137a8515a0f6b3a"
    "af6049cc7611787c022ad523d51094be0a0363d0dc0bc7684dca936a4f8d001a5671798c84daeb494dca936a"
    "00000000b1ccf00d0300000000000000000000001e0300000000000000000000000000000000000068ac0e00"
    "0000000000000000000000000000000000000000000000000000000000000000")
CHECKPOINT_HEIGHT = 961640
GENESIS = "000000000019d6689c085ae165831e934ff763ae46a2a6c172b3f1b60a8ce26f"
# BDK starts from the genesis block and needs it to connect a new wallet to the server's chain.
GENESIS_HEADER = bytes.fromhex(
    "0100000000000000000000000000000000000000000000000000000000000000000000003ba3edfd7a7b12b2"
    "7ac72c3e67768f617fc81bc3888a51323a9fb8aa4b1e5e4a29ab5f49ffff001d1dac2b7c")
COIN_HEIGHT = 979000


def sha256d(data):
    return hashlib.sha256(hashlib.sha256(data).digest()).digest()


def compact(n):
    assert n < 0xfd
    return bytes([n])


def transaction(prevout, outputs, vout=0):
    """A legacy serialization: one input, `outputs` as (sats, script). Sats may exceed
    21 million XBT: the format has room for any 64 bit value, which is the point."""
    tx = struct.pack("<i", 2) + compact(1)
    tx += prevout[::-1] + struct.pack("<I", vout) + compact(0) + struct.pack("<I", 0xfffffffd)
    tx += compact(len(outputs))
    for sats, script in outputs:
        tx += struct.pack("<Q", sats) + compact(len(script)) + script
    return tx + struct.pack("<I", 0)


def txid_bytes(tx):
    return sha256d(tx)[::-1]


class State:
    """What the server says. A scenario changes the honest defaults below."""

    def __init__(self, script):
        self.script = script
        self.scripthash = hashlib.sha256(script).digest()[::-1].hex()
        self.tip = 980_000
        self.protocol = "1.6"
        self.tip_header = None      # raw hex for headers.subscribe, or None for the honest one
        self.relayfee = 0.00001
        self.estimate = 0.00002
        self.txs = {}               # txid hex -> raw tx
        self.history = []           # {"height", "tx_hash"}
        self.merkle_roots = {}      # height -> txid bytes (internal order)
        self.overrides = {}         # method -> callable(params) -> JSON value
        self.raw_lines = {}         # method -> bytes sent instead of an answer
        self.closing = set()        # methods that drop the connection
        self.silent = set()         # methods that are never answered
        self.parent = transaction(b"\x11" * 32, [(5_000_000, b"\x51")])
        self.add(self.parent)

    def add(self, tx):
        txid = txid_bytes(tx).hex()
        self.txs[txid] = tx
        return txid

    def pay(self, sats_list, height=COIN_HEIGHT, vout=0):
        """A transaction paying the wallet, as an entry in its history. Height 0 = mempool."""
        outputs = [(sats, self.script) for sats in sats_list]
        tx = transaction(txid_bytes(self.parent), outputs, vout)
        txid = self.add(tx)
        self.history.append({"height": height, "tx_hash": txid})
        if height > 0:
            self.merkle_roots[height] = txid_bytes(tx)[::-1]
        return txid

    def header(self, height):
        if height == CHECKPOINT_HEIGHT:
            return CHECKPOINT
        if height == 0:
            return GENESIS_HEADER
        raw = bytearray(CHECKPOINT)
        # Every height gets its own hash through the nonce; nothing checks proof of work.
        raw[76:80] = struct.pack("<I", height & 0xffffffff)
        root = self.merkle_roots.get(height)
        if root:
            raw[36:68] = root
        return bytes(raw)


# Each scenario changes a new State. The names are HostileServerTests' scenario names.
def honest(s):
    s.pay([100_000])


def absurd_fee(s):
    s.pay([100_000])
    s.estimate = 1e300
    s.relayfee = 1e300


def fee_at_the_limit(s):
    s.pay([100_000])
    s.estimate = 184467440737.0  # just below 2^64 sat/kB
    s.relayfee = 184467440737.0


def nonsense_fee(s):
    s.pay([100_000])
    s.overrides["blockchain.estimatefee"] = lambda p: "cheap"
    s.overrides["blockchain.relayfee"] = lambda p: None


def negative_fee(s):
    s.pay([100_000])
    s.estimate = -1
    s.relayfee = -1


def tip_beyond_32_bits(s):
    s.pay([100_000])
    s.tip = 1 << 40


def tip_at_32_bits(s):
    s.pay([100_000])
    s.tip = 0xffffffff


def tip_below_the_wallet(s):
    s.pay([100_000])
    s.tip = 10


def tip_changes_after_the_check(s):
    s.pay([100_000])
    tips = iter([980_000])
    s.overrides["blockchain.headers.subscribe"] = lambda p: {
        "height": next(tips, 0xffffffff), "hex": s.header(980_000).hex()}


def more_than_all_xbt(s):
    s.pay([2_100_000_000_000_001])


def value_above_int64(s):
    s.pay([(1 << 63) + 5])


def outputs_overflow_one_tx(s):
    s.pay([1 << 63, 1 << 63])


def coins_overflow_the_balance(s):
    s.pay([(1 << 63) + 1], height=979_000)
    s.pay([(1 << 63) + 1], height=979_001)


def maximum_value_unconfirmed(s):
    s.pay([0xffffffffffffffff], height=0)


def many_coins_of_all_xbt(s):
    for i in range(8_800):
        parent = transaction(i.to_bytes(32, "big"), [(5_000_000, b"\x51")])
        s.add(parent)
        s.history.append({"height": 0, "tx_hash": s.add(transaction(
            txid_bytes(parent), [(2_100_000_000_000_000, s.script)]))})


def wrong_transaction_for_the_txid(s):
    txid = s.pay([100_000])
    other = transaction(b"\x22" * 32, [(777, s.script)])
    s.overrides["blockchain.transaction.get"] = lambda p: other.hex() if p[0] == txid else s.txs[p[0]].hex()


def prevout_does_not_exist(s):
    s.pay([100_000], vout=7)


def undecodable_transaction(s):
    s.pay([100_000])
    s.overrides["blockchain.transaction.get"] = lambda p: "00"


def height_beyond_the_tip(s):
    s.pay([100_000], height=2_000_000)


def largest_height(s):
    s.pay([100_000], height=0x7fffffff)


def negative_height(s):
    s.pay([100_000], height=-5)


def bad_merkle_proof(s):
    txid = s.pay([100_000])
    s.overrides["blockchain.transaction.get_merkle"] = lambda p: {
        "block_height": COIN_HEIGHT, "merkle": ["ab" * 32] * 40, "pos": 1 << 40}


def eighty_byte_tip(s):
    s.pay([100_000])
    s.tip_header = CHECKPOINT[:80].hex()


def garbage_tip(s):
    s.pay([100_000])
    s.tip_header = "zz"


def not_json(s):
    s.pay([100_000])
    s.raw_lines["blockchain.scripthash.get_history"] = b"\x00\xffnot json at all\n"


def wrong_shapes(s):
    s.pay([100_000])
    s.overrides["blockchain.scripthash.get_history"] = lambda p: {"height": "many"}
    s.overrides["blockchain.block.headers"] = lambda p: [1, 2, 3]


def a_gigantic_line(s):
    s.pay([100_000])
    s.raw_lines["blockchain.relayfee"] = b'{"id":0,"result":"' + b"a" * (1 << 24) + b'"}\n'


def drops_during_the_scan(s):
    s.pay([100_000])
    s.closing.add("blockchain.scripthash.get_history")


def never_answers(s):
    s.pay([100_000])
    s.silent.add("blockchain.scripthash.get_history")


def too_many_headers(s):
    s.pay([100_000])
    s.overrides["blockchain.block.headers"] = lambda p: {
        "count": 5000, "max": 2016, "headers": [s.header(p[0] + i).hex() for i in range(5000)]}


def concatenated_headers(s, start, count):
    return "".join(s.header(start + i).hex() for i in range(count))


def concatenated_at_1_4(s):
    """As electrs: protocol 1.4, the headers in one hex string."""
    s.pay([100_000])
    s.protocol = "1.4"
    s.overrides["blockchain.block.headers"] = lambda p: {
        "count": p[1], "max": 2016, "hex": concatenated_headers(s, p[0], p[1])}


def concatenated_at_1_8(s):
    """As electrs-pruned: protocol 1.8, and still one hex string."""
    s.pay([100_000])
    s.protocol = "1.8"
    s.overrides["blockchain.block.headers"] = lambda p: {
        "count": p[1], "max": 2016, "hex": concatenated_headers(s, p[0], p[1])}


def headers_cut_short(s):
    concatenated_at_1_4(s)
    s.overrides["blockchain.block.headers"] = lambda p: {
        "count": p[1], "max": 2016, "hex": concatenated_headers(s, p[0], p[1])[:-20]}


def headers_with_bytes_left(s):
    concatenated_at_1_4(s)
    s.overrides["blockchain.block.headers"] = lambda p: {
        "count": p[1], "max": 2016, "hex": concatenated_headers(s, p[0], p[1]) + "00"}


def header_count_too_high(s):
    concatenated_at_1_4(s)
    s.overrides["blockchain.block.headers"] = lambda p: {
        "count": 5000, "max": 2016, "hex": concatenated_headers(s, p[0], p[1])}


def header_list_empty(s):
    s.pay([100_000])
    s.overrides["blockchain.block.headers"] = lambda p: {"count": p[1], "max": 2016, "headers": []}


SCENARIOS = {f.__name__: f for f in [
    honest, absurd_fee, fee_at_the_limit, nonsense_fee, negative_fee, tip_beyond_32_bits,
    tip_at_32_bits, tip_below_the_wallet, tip_changes_after_the_check, more_than_all_xbt,
    value_above_int64, outputs_overflow_one_tx, coins_overflow_the_balance,
    maximum_value_unconfirmed, many_coins_of_all_xbt,
    wrong_transaction_for_the_txid, prevout_does_not_exist, undecodable_transaction,
    height_beyond_the_tip, largest_height, negative_height, bad_merkle_proof, eighty_byte_tip,
    garbage_tip, not_json, wrong_shapes, a_gigantic_line, drops_during_the_scan, never_answers,
    too_many_headers, concatenated_at_1_4, concatenated_at_1_8, headers_cut_short,
    headers_with_bytes_left, header_count_too_high, header_list_empty,
]}

current = None
seen = []
lock = threading.Lock()


def answer(state, method, params):
    if method in state.overrides:
        return state.overrides[method](params)
    match method:
        case "server.version":
            return ["hostile 0", state.protocol]
        case "server.features":
            return {"server_version": "hostile 0", "genesis_hash": GENESIS, "protocol_min": "1.4",
                    "protocol_max": state.protocol, "hash_function": "sha256", "pruning": None, "hosts": {}}
        case "server.ping":
            return None
        case "blockchain.headers.subscribe":
            return {"height": state.tip, "hex": state.tip_header or state.header(state.tip).hex()}
        case "blockchain.block.header":
            return state.header(params[0]).hex()
        case "blockchain.block.headers":
            start, count = params[0], min(params[1], 2016)
            return {"count": count, "max": 2016,
                    "headers": [state.header(start + i).hex() for i in range(count)]}
        case "blockchain.relayfee":
            return state.relayfee
        case "blockchain.estimatefee":
            return state.estimate
        case "blockchain.scripthash.get_history":
            return state.history if params[0] == state.scripthash else []
        case "blockchain.transaction.get":
            if params[0] not in state.txs:
                raise LookupError("No such mempool or blockchain transaction")
            return state.txs[params[0]].hex()
        case "blockchain.transaction.get_merkle":
            return {"block_height": params[1], "merkle": [], "pos": 0}
    raise LookupError(f"unknown method {method}")


def serve(connection):
    reader = connection.makefile("rb")
    try:
        for line in reader:
            request = json.loads(line)
            for one in request if isinstance(request, list) else [request]:
                method, params, rid = one["method"], one.get("params") or [], one["id"]
                with lock:
                    seen.append(method)
                    state = current
                if state is None or method in state.silent:
                    continue
                if method in state.closing:
                    return
                if method in state.raw_lines:
                    connection.sendall(state.raw_lines[method])
                    continue
                try:
                    reply = {"id": rid, "jsonrpc": "2.0", "result": answer(state, method, params)}
                except LookupError as error:
                    reply = {"id": rid, "jsonrpc": "2.0", "error": {"code": 1, "message": str(error)}}
                connection.sendall(json.dumps(reply).encode() + b"\n")
    except (OSError, ValueError):
        pass
    finally:
        try:
            connection.close()
        except OSError:
            pass


class Control(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        global current, seen
        parts = self.path.strip("/").split("/")
        if parts[0] == "scenario" and len(parts) == 3 and parts[1] in SCENARIOS:
            state = State(bytes.fromhex(parts[2]))
            SCENARIOS[parts[1]](state)
            with lock:
                current, seen = state, []
            body = parts[1].encode()
        elif parts[0] == "seen":
            with lock:
                body = json.dumps(seen).encode()
        else:
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


class ControlServer(http.server.ThreadingHTTPServer):
    """HTTPServer.server_bind looks up a name for 127.0.0.1 (socket.getfqdn), which can hang
    for minutes on some Macs before the port listens. The name is never used, so skip it."""

    def server_bind(self):
        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = self.server_address[:2]


def tls_context(directory):
    cert, key = os.path.join(directory, "cert.pem"), os.path.join(directory, "key.pem")
    subprocess.run(["openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256",
                    "-nodes", "-keyout", key, "-out", cert, "-days", "2", "-subj", "/CN=hostile",
                    "-addext", "subjectAltName=IP:127.0.0.1"],
                   check=True, capture_output=True)
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(cert, key)
    return context


def main():
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 50311
    with tempfile.TemporaryDirectory() as directory:
        context = tls_context(directory)
    threading.Thread(target=ControlServer(("127.0.0.1", port + 1), Control).serve_forever,
                     daemon=True).start()
    listener = socket.create_server(("127.0.0.1", port), reuse_port=True)
    print(f"hostile server on 127.0.0.1:{port}, control on {port + 1}", flush=True)
    while True:
        raw, _ = listener.accept()
        try:
            connection = context.wrap_socket(raw, server_side=True)
        except (ssl.SSLError, OSError):
            raw.close()
            continue
        threading.Thread(target=serve, args=(connection,), daemon=True).start()


if __name__ == "__main__":
    main()
