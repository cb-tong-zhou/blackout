const WebSocket = require('ws');
const http = require('http');

const PORT = process.env.PORT || 10000;

const server = http.createServer();
const wss = new WebSocket.Server({ server });

const rooms = new Map();

function broadcast(roomId, data, excludeWs = null) {
  const room = rooms.get(roomId);
  if (!room) return;
  const msg = JSON.stringify(data);
  room.players.forEach(ws => {
    if (ws !== excludeWs && ws.readyState === WebSocket.OPEN) {
      ws.send(msg);
    }
  });
}

function send(ws, data) {
  if (ws.readyState === WebSocket.OPEN) ws.send(JSON.stringify(data));
}

function handValue(cards) {
  let total = 0, aces = 0;
  for (const c of cards) {
    const v = c === 'A' ? 11 : (c === 'J' || c === 'Q' || c === 'K' ? 10 : Number(c));
    total += v;
    if (c === 'A') aces++;
  }
  while (total > 21 && aces > 0) { total -= 10; aces--; }
  return { total, bust: total > 21 };
}

function newDeck() {
  const ranks = ['A','2','3','4','5','6','7','8','9','10','J','Q','K'];
  const suits = ['♠','♥','♦','♣'];
  const deck = [];
  for (const s of suits) for (const r of ranks) deck.push({ rank: r, suit: s });
  return deck.sort(() => Math.random() - 0.5);
}

wss.on('connection', (ws) => {
  let myRoom = null;
  let myIndex = null;

  ws.on('message', (raw) => {
    let msg;
    try { msg = JSON.parse(raw); } catch { return; }

    switch (msg.type) {
      case 'create': {
        const roomId = Math.random().toString(36).slice(2, 6).toUpperCase();
        rooms.set(roomId, {
          players: [ws],
          state: 'waiting',
          deck: newDeck(),
          bets: {},
          hands: {},
          dealer: [],
          phase: 'betting'
        });
        myRoom = roomId; myIndex = 0;
        send(ws, { type: 'joined', roomId, playerIndex: 0, players: 1 });
        break;
      }

      case 'join': {
        const room = rooms.get(msg.roomId);
        if (!room) { send(ws, { type: 'error', msg: '房间不存在' }); return; }
        if (room.players.length >= 6) { send(ws, { type: 'error', msg: '房间已满' }); return; }
        myRoom = msg.roomId; myIndex = room.players.length;
        room.players.push(ws);
        send(ws, { type: 'joined', roomId: msg.roomId, playerIndex: myIndex, players: room.players.length });
        broadcast(msg.roomId, { type: 'playerJoined', count: room.players.length }, ws);
        break;
      }

      case 'bet': {
        const room = rooms.get(myRoom);
        if (!room) return;
        room.bets[myIndex] = msg.amount;
        broadcast(myRoom, { type: 'betUpdated', player: myIndex, amount: msg.amount });
        break;
      }

      case 'deal': {
        const room = rooms.get(myRoom);
        if (!room || room.phase !== 'betting') return;
        const deck = room.deck;
        room.hands = {};
        room.dealer = [deck.pop(), deck.pop()];
        for (let i = 0; i < room.players.length; i++) {
          room.hands[i] = [deck.pop(), deck.pop()];
        }
        room.phase = 'player';
        broadcast(myRoom, { type: 'dealt', dealerUp: room.dealer[0], hands: room.hands, phase: 'player' });
        break;
      }

      case 'hit': {
        const room = rooms.get(myRoom);
        if (!room || room.phase !== 'player') return;
        room.hands[myIndex].push(room.deck.pop());
        const v = handValue(room.hands[myIndex]);
        if (v.bust || v.total === 21) room.phase = 'dealer';
        broadcast(myRoom, { type: 'hit', player: myIndex, card: room.hands[myIndex].slice(-1)[0], hands: room.hands, phase: room.phase });
        break;
      }

      case 'stand': {
        const room = rooms.get(myRoom);
        if (!room) return;
        room.phase = 'dealer';
        while (handValue(room.dealer).total < 17) {
          room.dealer.push(room.deck.pop());
        }
        broadcast(myRoom, { type: 'stand', player: myIndex, phase: 'dealer', dealer: room.dealer, hands: room.hands });
        break;
      }
    }
  });

  ws.on('close', () => {
    if (myRoom) {
      const room = rooms.get(myRoom);
      if (room) {
        room.players = room.players.filter(w => w !== ws);
        broadcast(myRoom, { type: 'playerLeft', player: myIndex, count: room.players.length });
        if (room.players.length === 0) rooms.delete(myRoom);
      }
    }
  });
});

server.listen(PORT, () => console.log(`Blackout server on ${PORT}`));
