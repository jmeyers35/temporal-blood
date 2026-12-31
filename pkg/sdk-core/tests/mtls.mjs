import { randomBytes } from 'node:crypto'
import { deflateSync, gzipSync, gunzipSync, zstdCompressSync } from 'node:zlib'
import assert from 'node:assert/strict'
import { createSecureServer, connect, constants, performServerHandshake } from 'node:http2'
import { appendFileSync, readFileSync, writeFileSync } from 'node:fs'
import { createServer } from 'node:http'
import { Duplex, PassThrough } from 'node:stream'
import { createServer as createTlsServer } from 'node:tls'
import { createConnection } from 'node:net'

const [directory, port] = process.argv.slice(2)
const read = name => readFileSync(`${directory}/${name}`)
const credentials = {
  cert: read('server.pem'),
  key: read('server.key'),
  ca: read('root.pem'),
  requestCert: true,
  rejectUnauthorized: true,
}
const server = createSecureServer(credentials)
server.on('connection', () => appendFileSync(`${directory}/connections`, 'connected\n'))
const upstream = connect(`http://127.0.0.1:${port}`)
const attempts = new WeakMap()
server.on('stream', (stream, headers) => {
  const socket = stream.session.socket
  if (!socket.authorized || socket.servername !== 'temporal.test' || headers[':scheme'] !== 'https' ||
      headers['temporal-namespace'] !== 'default' || !headers['grpc-timeout']) {
    throw Error('unexpected mTLS request')
  }
  assert.equal(headers['proxy-authorization'], undefined)
  const service = '/temporal.api.workflowservice.v1.WorkflowService/'
  assert.ok(headers[':path'].startsWith(service))
  const identity = socket.getPeerCertificate().subject.CN
  if (identity === 'blood-harness') {
    assert.equal(headers.authorization, undefined)
    return forward(stream, headers)
  }
  assert.equal(identity, 'blood-client')
  if (headers.authorization !== 'Bearer test-token') {
    stream.respond({ ':status': 200, 'content-type': 'application/grpc', 'grpc-status': '16' }, { endStream: true })
    return
  }
  const method = headers[':path'].slice(service.length)
  if (method !== 'CountWorkflowExecutions') {
    assert.equal(headers['x-blood-client'], 'example')
    appendFileSync(`${directory}/worker-rpcs`, `${method}\n`)
    return forward(stream, headers)
  }
  if (headers['x-test-disconnect']) {
    assert.equal(stream.id, 1)
    writeFileSync(`${directory}/disconnected`, '')
    stream.session.destroy()
    return
  }
  if (headers['x-test-stall'] && stream.id === 1) {
    if (headers['x-test-stall'] === 'upload') {
      let received = 0
      stream.on('data', chunk => {
        received += chunk.length
        assert.ok(received <= 16384, `received ${received} bytes after the upload deadline`)
      })
    }
    stream.resume()
    return
  }
  if (headers['x-test-compression']) return checkCompression(stream, headers)
  const attempt = (attempts.get(stream.session) ?? 0) + 1
  attempts.set(stream.session, attempt)
  assert.equal(headers['x-blood-client'], attempt <= 2 ? 'scoped' : 'example')
  if (headers['x-test-profile']) assert.equal(headers[':authority'], 'temporal.test')
  if (attempt === 1) {
    if (headers['x-test-reset']) {
      stream.on('error', err => assert.equal(err.code, 'ERR_HTTP2_STREAM_ERROR'))
      stream.close(constants.NGHTTP2_REFUSED_STREAM)
      return
    }
    stream.respond({ ':status': 200, 'content-type': 'application/grpc', 'grpc-status': '14' }, { endStream: true })
    return
  }
  if (attempt === 3 && headers['x-test-reset']) writeFileSync(`${directory}/retried`, '')
  forward(stream, headers)
})

function forward(stream, headers) {
  const call = upstream.request({
    ':path': headers[':path'],
    ':method': 'POST',
    'content-type': 'application/grpc',
    'grpc-timeout': headers['grpc-timeout'],
    te: "trailers", "grpc-encoding": headers["grpc-encoding"] ?? "identity",
  })
  stream.on('close', () => call.close())
  call.on('response', head => stream.respond(head, { waitForTrailers: true }))
  call.on('trailers', trailers => stream.once('wantTrailers', () => stream.sendTrailers(trailers)))
  call.pipe(stream)
  stream.pipe(call)
}

const early = createTlsServer({ ...credentials, ALPNProtocols: ['h2'] }, socket => {
  const output = new PassThrough()
  const session = performServerHandshake(Duplex.from({ readable: socket, writable: output }))
  output.pipe(socket)
  session.on('stream', (stream, headers) => {
    if (stream.id !== 1) return checkCompression(stream, headers)
    // Write the response and reset in one TLS record so the client reads both together.
    output.unpipe(socket)
    stream.respond({ ':status': 200, 'content-type': 'application/grpc', 'grpc-status': '7' }, { endStream: true })
    stream.close(constants.NGHTTP2_NO_ERROR, () => {
      socket.write(output.read())
      output.pipe(socket)
    })
  })
})
early.listen(0, '127.0.0.1')

const tls = createSecureServer({ cert: read('server.pem'), key: read('server.key') })
tls.on('stream', (stream, headers) => {
  if (headers[':path'] !== '/temporal.api.workflowservice.v1.WorkflowService/CountWorkflowExecutions') {
    throw Error('unexpected TLS request')
  }
  if (headers['x-test-profile']) {
    assert.equal(stream.session.socket.servername, 'localhost')
    assert.equal(headers[':authority'], 'localhost')
  } else if (headers[':authority'] !== `localhost:${tls.address().port}`) {
    assert.equal(stream.session.socket.servername, 'temporal.test')
    assert.equal(headers[':authority'], 'temporal.test:7233')
    assert.equal(headers.authorization, 'Bearer origin-token')
    assert.equal(headers['proxy-authorization'], undefined)
  }
  if (headers['x-test-plugin']) return checkPlugin(stream, headers)
  checkCompression(stream, headers)
})
tls.listen(0, '127.0.0.1', () => {
  server.listen(0, '127.0.0.1', () => {
    proxy.listen(0, '127.0.0.1', () => {
      rejected.listen(proxy.address().port, '::1', () => {
        writeFileSync(`${directory}/port`, `${server.address().port} ${tls.address().port} ${proxy.address().port} ${early.address().port}\n`)
      })
    })
  })
})


function frame(body, compressed) {
  const header = Buffer.alloc(5)
  header[0] = Number(compressed)
  header.writeUInt32BE(body.length, 1)
  return Buffer.concat([header, body])
}

async function checkCompression(stream, headers) {
  const mode = headers['x-test-compression']
  const gzip = mode === 'gzip' || mode === 'unsupported' || mode === 'boundary'
  assert.equal(headers['grpc-accept-encoding'], gzip ? 'identity,gzip,deflate,zstd' : undefined)
  assert.equal(headers['grpc-encoding'] ?? 'identity', gzip ? 'gzip' : 'identity')
  const chunks = []
  for await (const chunk of stream) chunks.push(chunk)
  const request = Buffer.concat(chunks)
  assert.equal(request[0], Number(gzip))
  assert.equal(request.readUInt32BE(1), request.length - 5)
  const body = gzip ? gunzipSync(request.subarray(5)) : request.subarray(5)
  assert.ok(body.includes(Buffer.from('default')))
  if (mode === 'boundary') {
    const first = stream.id === 1
    if (!first) assert.equal(stream.id, 3)
    stream.respond({
      ':status': 200, 'content-type': 'application/grpc',
      'grpc-encoding': first ? 'deflate' : 'zstd',
    }, { waitForTrailers: true })
    stream.once('wantTrailers', () => stream.sendTrailers({ 'grpc-status': '0' }))
    if (!first) return stream.end(frame(zstdCompressSync(Buffer.from([8, 43])), true))
    const payload = randomBytes(4 * 1024 * 1024)
    // Protobuf field 15 holds 4,194,297 random bytes, followed by count = 42.
    payload.set([0x7a, 0xf9, 0xff, 0xff, 0x01])
    payload.set([8, 42], payload.length - 2)
    const compressed = deflateSync(payload)
    assert.ok(compressed.length > payload.length)
    return stream.end(frame(compressed, true))
  }
  const call = upstream.request({
    ':path': headers[':path'], ':method': 'POST', 'content-type': 'application/grpc', te: 'trailers',
  })
  call.on('trailers', trailers => stream.once('wantTrailers', () => stream.sendTrailers(trailers)))
  call.end(frame(body, false))
  const reply = []
  for await (const chunk of call) reply.push(chunk)
  const message = Buffer.concat(reply)
  assert.equal(message[0], 0)
  assert.equal(message.readUInt32BE(1), message.length - 5)
  const encoding = { unsupported: 'br', unsolicited: 'gzip' }[mode] ?? mode
  stream.respond({
    ':status': 200, 'content-type': 'application/grpc',
    'grpc-encoding': encoding,
  }, { waitForTrailers: true })
  stream.end(encoding !== 'identity' ? frame(gzipSync(message.subarray(5)), true) : message)
}

const proxy = createServer()
const unix = createServer()
unix.listen(`${directory}/proxy.sock`)
unix.on('connect', tunnel)
proxy.on('connect', tunnel)
const rejected = createServer()
rejected.on('connect', (request, client) => {
  if (request.url === `127.0.0.1:${server.address().port}`) return refuse(client)
  assert.equal(request.url, '127.0.0.1:7234')
  writeFileSync(`${directory}/rejected`, '')
  client.end('HTTP/1.1 502 Bad Gateway\r\n\r\n')
})
function refuse(client) {
  appendFileSync(`${directory}/exhausted`, 'rejected\n')
  client.end('HTTP/1.1 502 Bad Gateway\r\n\r\n')
}
function tunnel(request, client, head) {
  const target = request.url
  assert.equal(request.headers.host, target)
  assert.equal(request.headers.authorization, undefined)
  assert.equal(head.length, 0)
  if (target === `127.0.0.1:${server.address().port}`) return refuse(client)
  if (target === 'stall.test:7233') {
    client.write('HTTP/1.1 200')
    return
  }
  const mutual = target === '127.0.0.1:7234'
  if (mutual) {
    assert.equal(request.headers['proxy-authorization'], undefined)
  } else {
    assert.ok(['temporal.test:7233', 'wrong.test:7233'].includes(target))
    if (request.headers['proxy-authorization'] !== 'Basic dXNlcjpwYXNz') {
      client.write('HTTP/1.1 407 Proxy Authentication Required\r\nContent-Length: 6\r\n\r\ndenied')
      return
    }
  }
  const origin = createConnection((mutual ? server : tls).address().port, '127.0.0.1', () => {
    client.write('HTTP/1.1 200 Connection established\r\n')
    setTimeout(() => {
      client.write('\r\n')
      client.pipe(origin).pipe(client)
    }, 5)
  })
  client.on('error', () => origin.destroy())
  origin.on('error', () => client.destroy())
}

let intercepted = 0
function checkPlugin(stream, headers) {
  const index = ++intercepted
  assert.equal(headers['x-initialized'], index <= 3 ? 'once' : undefined)
  assert.equal(headers['x-first'], index <= 2 ? 'yes' : undefined)
  assert.equal(headers['x-plugin'], index <= 2 ? 'second' : index === 3 ? 'only' : undefined)
  if (index === 1) {
    stream.respond({ ':status': 200, 'content-type': 'application/grpc', 'grpc-status': '14' }, { endStream: true })
    return
  }
  checkCompression(stream, headers)
}
