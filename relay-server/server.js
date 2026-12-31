// KidsTVGuard Zero-Dependency WebSocket Relay Server
// Run with: node server.js (uses built-in http + crypto only)
const http = require('http');
const crypto = require('crypto');

const PORT = process.env.PORT || 8080;
const rooms = new Map(); // roomCode -> { tv: Socket|null, phones: Set<Socket> }

function getRoom(code) {
  if (!rooms.has(code)) {
    rooms.set(code, { tv: null, phones: new Set() });
  }
  return rooms.get(code);
}

function encodeWsFrame(opcode, payloadBuf) {
  const len = payloadBuf.length;
  let header;
  if (len < 126) {
    header = Buffer.alloc(2);
    header[0] = 0x80 | opcode;
    header[1] = len;
  } else if (len < 65536) {
    header = Buffer.alloc(4);
    header[0] = 0x80 | opcode;
    header[1] = 126;
    header.writeUInt16BE(len, 2);
  } else {
    header = Buffer.alloc(10);
    header[0] = 0x80 | opcode;
    header[1] = 127;
    header.writeBigUInt64BE(BigInt(len), 2);
  }
  return Buffer.concat([header, payloadBuf]);
}

function sendWs(socket, opcode, data) {
  if (!socket || socket.destroyed) return;
  const buf = Buffer.isBuffer(data) ? data : Buffer.from(data, 'utf8');
  try {
    socket.write(encodeWsFrame(opcode, buf));
  } catch (_) {}
}

function attachWsReader(socket, onFrame, onClose) {
  let buf = Buffer.alloc(0);
  socket.on('data', (chunk) => {
    buf = Buffer.concat([buf, chunk]);
    while (buf.length >= 2) {
      const b0 = buf[0];
      const b1 = buf[1];
      const opcode = b0 & 0x0f;
      const masked = (b1 & 0x80) !== 0;
      let payloadLen = b1 & 0x7f;
      let offset = 2;
      if (payloadLen === 126) {
        if (buf.length < 4) return;
        payloadLen = buf.readUInt16BE(2);
        offset = 4;
      } else if (payloadLen === 127) {
        if (buf.length < 10) return;
        payloadLen = Number(buf.readBigUInt64BE(2));
        offset = 10;
      }
      const maskLen = masked ? 4 : 0;
      if (buf.length < offset + maskLen + payloadLen) return;
      let payload = buf.subarray(offset + maskLen, offset + maskLen + payloadLen);
      if (masked) {
        const mask = buf.subarray(offset, offset + 4);
        const unmasked = Buffer.allocUnsafe(payloadLen);
        for (let i = 0; i < payloadLen; i++) {
          unmasked[i] = payload[i] ^ mask[i % 4];
        }
        payload = unmasked;
      }
      buf = buf.subarray(offset + maskLen + payloadLen);
      if (opcode === 0x8) {
        socket.end();
        return;
      }
      if (opcode === 0x9) {
        sendWs(socket, 0xA, payload);
        continue;
      }
      if (opcode === 0x1 || opcode === 0x2) {
        onFrame(opcode, payload);
      }
    }
  });
  socket.on('close', onClose);
  socket.on('error', onClose);
}

const server = http.createServer((req, res) => {
  res.writeHead(200, { 'Content-Type': 'text/plain' });
  res.end('KidsTVGuard Relay Server Running\n');
});

server.on('upgrade', (req, socket) => {
  const url = new URL(req.url, `http://${req.headers.host}`);
  const key = req.headers['sec-websocket-key'];
  if (!key) {
    socket.destroy();
    return;
  }
  const accept = crypto
    .createHash('sha1')
    .update(key + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11')
    .digest('base64');

  socket.setNoDelay(true);
  socket.write(
    'HTTP/1.1 101 Switching Protocols\r\n' +
      'Upgrade: websocket\r\n' +
      'Connection: Upgrade\r\n' +
      `Sec-WebSocket-Accept: ${accept}\r\n\r\n`
  );

  const role = url.searchParams.get('role') || 'phone';
  const roomCode = (url.searchParams.get('room') || 'default').trim();
  const room = getRoom(roomCode);

  if (role === 'tv') {
    room.tv = socket;
    attachWsReader(
      socket,
      (opcode, payload) => {
        for (const phone of room.phones) {
          sendWs(phone, opcode, payload);
        }
      },
      () => {
        if (room.tv === socket) room.tv = null;
      }
    );
  } else {
    room.phones.add(socket);
    attachWsReader(
      socket,
      (opcode, payload) => {
        if (room.tv) sendWs(room.tv, opcode, payload);
      },
      () => {
        room.phones.delete(socket);
      }
    );
  }
});

server.listen(PORT, () => {
  console.log(`KidsTVGuard Relay listening on port ${PORT}`);
});
