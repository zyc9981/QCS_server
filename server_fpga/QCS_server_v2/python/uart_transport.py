"""Persistent framed CP2103 UART transport for the QCS_node_v1 image."""
import json
import os
import operator
from pathlib import Path
import threading
import time

# Si5341 N1 numerator register addresses. The node's clock_core contains a
# node-specific baseline and must not be used to initialize the server clock.
NUM = tuple(range(0x30D, 0x313))

SOF = b'\xA5\x5A'
VERSION = 1
OP_APPLY_N1 = 0x01
OP_READ_REG = 0x02
OP_PING = 0x03
OP_SET_RAW_PATTERN = 0x04
OP_SET_ABSOLUTE_PHASE = 0x06
OP_PHASE_SEQUENCE = 0x07
OP_SET_TX_DRIVER = 0x0E
MAX_PAYLOAD = 6
STATUS_NAMES = {
    1: 'bad frame CRC', 2: 'invalid opcode or payload',
    3: 'completion timeout; hardware outcome may be uncertain',
    4: 'Si5341 I2C transaction failed or was NACKed',
    5: 'command ID reused with different contents',
    6: 'stale command ID rejected',
    7: 'GTY command is unavailable or busy',
    8: 'GTY phase command failed',
}


class UartProtocolError(IOError):
    pass


def crc16(data):
    crc = 0xFFFF
    for byte in bytearray(data):
        crc ^= byte << 8
        for _ in range(8):
            crc = ((crc << 1) ^ 0x1021) & 0xFFFF if crc & 0x8000 else (crc << 1) & 0xFFFF
    return crc


def encode_packet(opcode, command_id, payload=b''):
    payload = bytes(payload)
    if not 0 <= int(opcode) <= 0xFF:
        raise ValueError('opcode must fit in one byte')
    if not 0 <= int(command_id) <= 0xFFFFFFFF:
        raise ValueError('command ID must fit in 32 bits')
    if len(payload) > MAX_PAYLOAD:
        raise ValueError('payload exceeds six bytes')
    body = bytes((VERSION, int(opcode))) + int(command_id).to_bytes(4, 'big')
    body += bytes((len(payload),)) + payload
    return SOF + body + crc16(body).to_bytes(2, 'big')


def decode_packet(packet):
    packet = bytes(packet)
    if len(packet) < 11 or packet[:2] != SOF:
        raise UartProtocolError('bad UART frame header/length')
    if packet[2] != VERSION:
        raise UartProtocolError('unsupported UART protocol version')
    length = packet[8]
    if length > MAX_PAYLOAD or len(packet) != 11 + length:
        raise UartProtocolError('bad UART frame payload length')
    body = packet[2:-2]
    if crc16(body) != int.from_bytes(packet[-2:], 'big'):
        raise UartProtocolError('UART frame CRC mismatch')
    return {'opcode': packet[3], 'command_id': int.from_bytes(packet[4:8], 'big'),
            'payload': packet[9:-2]}


def read_packet(serial_port, timeout):
    """Read one complete response frame with a wall-clock deadline."""
    deadline = time.monotonic() + float(timeout)
    matched = 0
    while time.monotonic() < deadline:
        byte = serial_port.read(1)
        if not byte:
            continue
        if matched == 0:
            matched = 1 if byte == SOF[:1] else 0
        elif byte == SOF[1:]:
            header = serial_port.read(7)
            if len(header) != 7:
                raise TimeoutError('incomplete UART response header')
            length = header[6]
            if header[0] != VERSION or length > MAX_PAYLOAD:
                matched = 0
                continue
            tail = serial_port.read(length + 2)
            if len(tail) != length + 2:
                raise TimeoutError('incomplete UART response payload')
            return decode_packet(SOF + header + tail)
        else:
            matched = 1 if byte == SOF[:1] else 0
    raise TimeoutError('timed out waiting for UART clock response')


class UartTransport:
    """One-outstanding-command transport. A timeout is uncertain and is never retried."""
    def __init__(self, port, baudrate=921600, timeout=0.5, write_timeout=0.5,
                 log_path=None, serial_instance=None):
        self.port = str(port)
        self.baudrate = int(baudrate)
        if self.baudrate <= 0 or float(timeout) <= 0 or float(write_timeout) <= 0:
            raise ValueError('baudrate and serial timeouts must be positive')
        self.timeout = float(timeout)
        self.lock = threading.Lock()
        self.request_id = 0
        # Pattern commands use a separate high-bit ID range so restarting the
        # node service cannot reuse the FPGA's last volatile pattern ID merely
        # because no N1 clock update has yet been sent.
        self.pattern_request_id = 0x80000000 | (int(time.time()) & 0x7FFFFFFF)
        self.tx_driver_request_id = 0x40000000 | (int(time.time()) & 0x3FFFFFFF)
        self.failed = None
        self.last_result = None
        self.log_path = (Path(log_path) if log_path else
                         Path(__file__).resolve().parents[1] / 'logs' /
                         ('uart_commands_%d.jsonl' % time.time_ns()))
        if serial_instance is None:
            try:
                import serial
            except ImportError as exc:
                raise RuntimeError('UART clock mode requires pyserial; install with: pip install pyserial') from exc
            serial_instance = serial.Serial(port=self.port, baudrate=self.baudrate,
                bytesize=serial.EIGHTBITS, parity=serial.PARITY_NONE, stopbits=serial.STOPBITS_ONE,
                timeout=min(0.02, self.timeout), write_timeout=float(write_timeout),
                xonxoff=False, rtscts=False, dsrdtr=False)
        self.serial = serial_instance
        # Query the FPGA's volatile duplicate-suppression sequence before updates.
        response = self._exchange(OP_PING, 0, b'', allow_uninitialized=True)
        payload = response['payload']
        if len(payload) != 6 or payload[0] != 0:
            self.close()
            raise UartProtocolError('invalid UART PING response')
        have_last = payload[1]
        last_id = int.from_bytes(payload[2:6], 'big')
        self.request_id = ((last_id + 1) & 0xFFFFFFFF) if have_last else 1

    def _record(self, entry):
        if self.log_path is None:
            return
        entry = dict(entry, unix_time=time.time(), monotonic_ns=time.monotonic_ns(),
                     port=self.port, baudrate=self.baudrate)
        self.log_path.parent.mkdir(parents=True, exist_ok=True)
        with self.log_path.open('a', encoding='utf-8') as stream:
            stream.write(json.dumps(entry, allow_nan=False) + '\n')

    def _exchange(self, opcode, command_id, payload, allow_uninitialized=False):
        if self.failed:
            raise RuntimeError('UART clock session is disabled after uncertain command: ' + self.failed)
        frame = encode_packet(opcode, command_id, payload)
        started = time.perf_counter_ns()
        sent = False
        try:
            self.serial.reset_input_buffer()
            count = self.serial.write(frame)
            if count != len(frame):
                sent = count > 0
                raise IOError('short UART write (%d/%d bytes)' % (count, len(frame)))
            sent = True
            self.serial.flush()
            response = read_packet(self.serial, self.timeout)
            if response['command_id'] != command_id or response['opcode'] != (opcode | 0x80):
                raise UartProtocolError('UART response command ID/opcode mismatch')
            if not response['payload']:
                raise UartProtocolError('UART response is missing status')
            code = response['payload'][0]
            if code:
                raise UartProtocolError('FPGA status %d: %s' %
                    (code, STATUS_NAMES.get(code, 'unspecified protocol error')))
            self.last_result = {'opcode':opcode, 'command_id':command_id,
                'status':'success', 'elapsed_seconds':(time.perf_counter_ns()-started)*1e-9,
                'write_completed':opcode in (OP_APPLY_N1, OP_SET_RAW_PATTERN,
                                             OP_SET_ABSOLUTE_PHASE, OP_SET_TX_DRIVER),
                'readback_verified':opcode == OP_SET_ABSOLUTE_PHASE}
            self._record(self.last_result)
            return response
        except Exception as exc:
            elapsed = (time.perf_counter_ns()-started)*1e-9
            if sent and not allow_uninitialized:
                # No automatic retransmission: a lost ACK can follow a completed
                # hardware update, so the caller must not guess the outcome.
                self.failed = str(exc)
            self.last_result = {'opcode':opcode, 'command_id':command_id,
                'status':'uncertain' if sent else 'not_sent', 'error':str(exc),
                'elapsed_seconds':elapsed, 'write_completed':False,
                'readback_verified':False}
            self._record(self.last_result)
            raise

    def _next_id(self):
        value = self.request_id
        self.request_id = (value + 1) & 0xFFFFFFFF
        if self.request_id == 0:
            self.request_id = 1
        return value

    def _next_pattern_id(self):
        value = self.pattern_request_id
        self.pattern_request_id = 0x80000000 | ((value + 1) & 0x7FFFFFFF)
        return value

    def _next_tx_driver_id(self):
        value = self.tx_driver_request_id
        self.tx_driver_request_id = 0x40000000 | ((value + 1) & 0x3FFFFFFF)
        return value

    def set_tx_driver(self, diffctrl, maincursor):
        """Set GTY TXDIFFCTRL and TXMAINCURSOR for the raw TX lane.

        The test11 image accepts TXDIFFCTRL 0..31 and the conservative
        UltraScale+ main-cursor codes 52, 56, ..., 80. Defaults are 24/80.
        ACK means the values crossed into TXUSRCLK2 and reached the GT Wizard
        input ports; it is not an electrical swing measurement.
        """
        diffctrl = operator.index(diffctrl)
        maincursor = operator.index(maincursor)
        if not 0 <= diffctrl <= 31:
            raise ValueError('TXDIFFCTRL must be in 0..31')
        if not 52 <= maincursor <= 80 or maincursor % 4:
            raise ValueError('TXMAINCURSOR must be 52, 56, ..., 80')
        payload = bytes((diffctrl, maincursor))
        with self.lock:
            command_id = self._next_tx_driver_id()
            self._exchange(OP_SET_TX_DRIVER, command_id, payload)
        return {'command_id': command_id,
                'elapsed_seconds': self.last_result['elapsed_seconds'],
                'txdiffctrl': diffctrl, 'txmaincursor': maincursor,
                'applied_to_gtwizard_inputs': True,
                'electrical_swing_verified': False}

    def read(self, address, page_select=True):
        if not 0 <= int(address) <= 0x0BFF:
            raise ValueError('U24 register address outside supported range')
        payload = bytes((0x02, 0x75, (int(address) >> 8) & 0xFF,
                         int(address) & 0xFF, int(bool(page_select))))
        with self.lock:
            response = self._exchange(OP_READ_REG, self._next_id(), payload)
        if len(response['payload']) != 2:
            raise UartProtocolError('invalid register-read response')
        return response['payload'][1]

    def write_n1_and_update(self, data):
        data = bytes(data)
        if len(data) != 6:
            raise ValueError('N1 update requires exactly six numerator bytes')
        with self.lock:
            command_id = self._next_id()
            response = self._exchange(OP_APPLY_N1, command_id, data)
        return {'command_id':command_id, 'elapsed_seconds':self.last_result['elapsed_seconds'],
                'write_completed':True, 'readback_verified':False,
                'completion_means':'both I2C transactions acknowledged by FPGA; no frequency readback'}

    def set_raw_pattern(self, n_low, n_high):
        """Set consecutive zero/one run lengths; ACK follows TX-domain update."""
        n_low, n_high = int(n_low), int(n_high)
        if not 1 <= n_low <= 0xFFFF or not 1 <= n_high <= 0xFFFF:
            raise ValueError('N_LOW and N_HIGH must each be in 1..65535')
        payload = n_low.to_bytes(2, 'big') + n_high.to_bytes(2, 'big')
        with self.lock:
            command_id = self._next_pattern_id()
            self._exchange(OP_SET_RAW_PATTERN, command_id, payload)
        return {'command_id':command_id,
                'elapsed_seconds':self.last_result['elapsed_seconds'],
                'applied':True, 'n_low':n_low, 'n_high':n_high,
                'completion_means':'pattern loaded at a TX parallel-word boundary'}

    def set_phase_code(self, code):
        """Set an absolute GTY TX PI code using the test04 UART protocol."""
        code = operator.index(code)
        if not 0 <= code <= 127:
            raise ValueError('PI code must be in 0..127')
        with self.lock:
            response = self._exchange(OP_PHASE_SEQUENCE, 0, b'')
            payload = response['payload']
            if len(payload) != 6 or payload[1] not in (0, 1):
                raise UartProtocolError('invalid UART phase sequence response')
            last_id = int.from_bytes(payload[2:6], 'big')
            command_id = ((last_id + 1) & 0xFFFFFFFF) if payload[1] else 1
            response = self._exchange(OP_SET_ABSOLUTE_PHASE, command_id, bytes([code]))
            if response['payload'] != b'\x00':
                self.failed = 'invalid absolute phase response; hardware outcome uncertain'
                raise UartProtocolError(self.failed)
            elapsed = self.last_result['elapsed_seconds']
        return {'code':code, 'command_id':command_id, 'elapsed_seconds':elapsed,
                'register_verified':True}

    def write_burst(self, address, data):
        if int(address) != NUM[0] or len(bytes(data)) != 6:
            raise ValueError('UART transport only supports the six-byte N1 update')
        return self.write_n1_and_update(data)

    def write(self, address, value):
        raise IOError('UART transport intentionally exposes read-only status plus atomic N1 update')

    def close(self):
        if getattr(self, 'serial', None) is not None:
            self.serial.close()
            self.serial = None
