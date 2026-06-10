/**
 * Baby Monitor - WebRTC Signaling Server
 * 
 * Run with: node server.js
 * Requires: npm install ws
 * 
 * Both phones connect to this server using the same room code.
 * The server relays WebRTC offer/answer/ICE candidates between them.
 */

const WebSocket = require('ws');
const port = process.env.PORT || 8080;
const wss = new WebSocket.Server({ port });

// rooms: { roomCode: { monitor: ws, viewer: ws } }
const rooms = {};

console.log(`🍼 Baby Monitor Signaling Server running on port ${port}`);

wss.on('connection', (ws) => {
  let currentRoom = null;
  let currentRole = null;

  ws.on('message', (data) => {
    let msg;
    try {
      msg = JSON.parse(data);
    } catch (e) {
      console.error('Invalid JSON:', data);
      return;
    }

    const { type, room, role, payload } = msg;

    if (type === 'join') {
      currentRoom = room;
      currentRole = role; // 'monitor' or 'viewer'

      if (!rooms[room]) {
        rooms[room] = {};
      }

      rooms[room][role] = ws;
      console.log(`[${room}] ${role} joined (total: ${Object.keys(rooms[room]).length})`);

      // Notify if both are connected
      if (rooms[room].monitor && rooms[room].viewer) {
        console.log(`[${room}] Both peers connected — signaling ready`);
        sendTo(rooms[room].monitor, { type: 'ready', role: 'monitor' });
        sendTo(rooms[room].viewer, { type: 'ready', role: 'viewer' });
      } else {
        sendTo(ws, { type: 'waiting' });
      }
      return;
    }

    // Relay offer/answer/candidate to the other peer
    if (!currentRoom || !rooms[currentRoom]) return;

    const peer = currentRole === 'monitor'
      ? rooms[currentRoom].viewer
      : rooms[currentRoom].monitor;

    if (peer && peer.readyState === WebSocket.OPEN) {
      sendTo(peer, { type, payload });
    }
  });

  ws.on('close', () => {
    if (currentRoom && rooms[currentRoom]) {
      delete rooms[currentRoom][currentRole];
      console.log(`[${currentRoom}] ${currentRole} disconnected`);

      // Notify remaining peer
      const remainingRole = currentRole === 'monitor' ? 'viewer' : 'monitor';
      const remaining = rooms[currentRoom][remainingRole];
      if (remaining && remaining.readyState === WebSocket.OPEN) {
        sendTo(remaining, { type: 'peer_disconnected' });
      }

      if (Object.keys(rooms[currentRoom]).length === 0) {
        delete rooms[currentRoom];
      }
    }
  });

  ws.on('error', (err) => {
    console.error('WebSocket error:', err.message);
  });
});

function sendTo(ws, msg) {
  if (ws && ws.readyState === WebSocket.OPEN) {
    ws.send(JSON.stringify(msg));
  }
}
