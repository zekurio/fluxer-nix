// Run inside the test guest. Only talk to the VM's Caddy and its gateways.
import {execFileSync} from 'node:child_process';
import assert from 'node:assert/strict';
import {readFileSync, writeFileSync} from 'node:fs';

const origin = 'https://chat.example.test';
const login = {login: 'testadmin', password: 'Test%only-39-long-Password'};
let token;

async function api(path, body, method = body ? 'POST' : 'GET') {
  const headers = {'Content-Type': 'application/json'};
  if (token) headers.Authorization = token;
  const response = await fetch(origin + '/api' + path, {method, headers, body: JSON.stringify(body)});
  if (!response.ok) throw Error(method + ' ' + path + ' ' + response.status + ' ' + await response.text());
  return response.json();
}

const state = '/root/fluxer-session.json';
const mode = process.argv[2];
const gateway = 'wss://chat.example.test/gateway';
if (mode === 'resume') {
  const saved = JSON.parse(readFileSync(state));
  token = saved.token;
  const message = await api(saved.path);
  assert.equal(message.content, 'image');
  const response = await fetch(message.attachments[0].url);
  assert.ok(response.ok && (await response.bytes()).length > 0);
  process.exit(0);
}
if (mode === 'failover') {
  const ws = new WebSocket(gateway + '?v=1&encoding=json');
  ws.onmessage = ({data}) => {
    assert.equal(JSON.parse(data).op, 10);
    process.exit(0);
  };
  ws.onclose = () => process.exit(1);
  process.exitCode = 1;
  await new Promise(() => {});
}

// No interactive CAPTCHA solver in the VM. Set this only on the test
// instance, through the same privileged operator socket a host admin uses.
const relay = JSON.parse(execFileSync('fluxer-operator', {input: JSON.stringify({
  target: 'operator', path: '/admin/instance/config', method: 'PATCH',
  body: {captcha: {provider: 'none'}},
})}));
assert.equal(relay.status, 200);
assert.equal(relay.body.captcha.provider, 'none');

const signup = await api('/auth/register', {
  password: login.password, username: 'testadmin', global_name: 'Test Admin', consent: true,
  date_of_birth: '1990-01-01',
  setup_token: readFileSync('/var/lib/fluxer-secrets/FLUXER_SETUP_TOKEN', 'utf8').trim(),
});
assert.ok(signup.token);
const session = await api('/auth/login', login);
assert.ok(session.token);
assert.equal(session.user_id, signup.user_id);
token = session.token;
assert.equal((await api('/users/@me')).id, signup.user_id);
console.log('account ready');

const guild = await api('/guilds', {name: 'Test guild'});
const channels = await api('/guilds/' + guild.id + '/channels');
const channel = channels.find(c => c.type === 0);
const base = '/channels/' + channel.id;

async function connect(endpoint, token) {
  const ws = new WebSocket(endpoint + '?v=1&encoding=json');
  const events = [];
  ws.onmessage = ({data}) => {
    const {op, t, d} = JSON.parse(data);
    console.log('frame', op, t);
    if (op === 10) ws.send(JSON.stringify({op: 2, d: {
      token, properties: {os: 'Linux', browser: 'Firefox', device: 'Desktop'},
    }}));
    events.push({t, d});
  };
  ws.onclose = ({code, reason}) => console.log('closed', code, reason);
  async function event(type, match = () => true) {
    for (let i = 0; i < 150; i++) {
      const frame = events.find(e => e.t === type && match(e.d));
      if (frame) return frame.d;
      await new Promise(resolve => setTimeout(resolve, 100));
    }
    throw Error('missing ' + type);
  }
  assert.equal((await event('READY')).user.id, signup.user_id);
  return {ws, event};
}

// Connect directly to each node in the cluster so the load balancer
// cannot put both sessions on the same gateway.
const clients = mode === 'cluster'
  ? [await connect('ws://10.77.0.1:8081/', signup.token), await connect('ws://10.77.0.2:8081/', token)]
  : [await connect(gateway, token)];
const message = await api(base + '/messages', {content: 'hello from NixOS'});
for (const {event} of clients) {
  const received = await event('MESSAGE_CREATE', d => d.id === message.id);
  assert.equal(received.content, message.content);
}

if (mode !== 'cluster') {
  const {event, ws} = clients[0];
  const voice = channels.find(c => c.type === 2) ?? await api("/guilds/" + guild.id + "/channels", {name: "lounge", type: 2});
  ws.send(JSON.stringify({op: 4, d: {guild_id: guild.id, channel_id: voice.id, self_mute: true, self_deaf: false, self_video: false}}));
  const join = await event("VOICE_SERVER_UPDATE");
  assert.equal(join.endpoint, origin + '/livekit');
  assert.ok(join.token);
  const signal = new WebSocket(join.endpoint.replace('https:', 'wss:') + '/rtc?protocol=15&access_token=' + encodeURIComponent(join.token));
  await new Promise((resolve, reject) => {
    signal.onmessage = ({data}) => {
      assert.ok(data.size > 0);
      resolve();
    };
    signal.onerror = () => reject(Error('LiveKit rejected the gateway token'));
  });
  signal.close();
}
for (const {ws} of clients) ws.close();


const sub = await api('/users/@me/push/subscribe', {
  endpoint: 'https://push.example.com/test', keys: {auth: 'test-key', p256dh: 'test-p256dh'},
});
const subscriptions = '/users/@me/push/subscriptions';
assert.ok((await api(subscriptions)).subscriptions.some(s => s.subscription_id === sub.subscription_id));
await api(subscriptions + '/' + sub.subscription_id, undefined, 'DELETE');
console.log('subscription removed');

const image = await (await fetch(origin + '/avatars/0.png')).bytes();
const file = {id: '0', filename: 'avatar.png', content_type: 'image/png', file_size: image.length};
const plan = (await api(base + '/attachments', {attachments: [file]})).attachments[0];
assert.ok(plan.upload_url.startsWith(origin + '/media/'));
const put = await fetch(plan.upload_url, {method: 'PUT', headers: {'Content-Type': file.content_type}, body: image});
if (!put.ok) throw Error('upload ' + put.status + ' ' + await put.text());
const sent = await api(base + '/messages', {
  content: 'image', attachments: [{...file, upload_filename: plan.upload_filename}],
});
const attachment = sent.attachments[0];
assert.ok(attachment.width > 0);
assert.ok(attachment.url.startsWith(origin + '/media/'));
const download = await fetch(attachment.url);
assert.ok(download.ok);
assert.equal(download.headers.get('content-type'), 'image/png');
assert.ok((await download.bytes()).length > 0);
writeFileSync(state, JSON.stringify({token, path: base + '/messages/' + sent.id}), {mode: 0o600});
